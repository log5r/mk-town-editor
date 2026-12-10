import AppKit
import SwiftUI

/// All tabs showing this filtered index return the same objects to AppKit. A folder's
/// children are prepared on first access and reused until the displayed index changes.
@MainActor
final class WorkspaceOutlineTree {
    final class Item: NSObject {
        let node: WorkspaceNode
        fileprivate var children: [Item]?

        fileprivate init(_ node: WorkspaceNode) { self.node = node }
    }

    let nodes: [WorkspaceNode]
    private lazy var roots = makeItems(nodes)
    private(set) var itemsByPath: [String: Item] = [:]

    init(_ nodes: [WorkspaceNode]) { self.nodes = nodes }

    func children(of parent: Item?) -> [Item] {
        guard let parent else { return roots }
        if let children = parent.children { return children }
        let children = makeItems(parent.node.children ?? [])
        parent.children = children
        return children
    }

    private func makeItems(_ nodes: [WorkspaceNode]) -> [Item] {
        nodes.map { node in
            let item = Item(node)
            itemsByPath[node.id.path] = item
            return item
        }
    }
}

struct WorkspaceFileOutline: NSViewRepresentable {
    let tree: WorkspaceOutlineTree
    @ObservedObject var expansion: WorkspaceTreeExpansion
    @Binding var selection: URL?
    let pinnedPaths: Set<String>
    let isPinned: (WorkspaceNode) -> Bool
    let togglePin: (WorkspaceNode) -> Void
    let open: (WorkspaceNode) -> Void
    let fileAction: (WorkspaceFileAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = WorkspaceOutlineView()
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.allowsEmptySelection = true
        outline.allowsColumnReordering = false
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? WorkspaceOutlineView else { return }
        context.coordinator.update(self, in: outline)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private typealias Item = WorkspaceOutlineTree.Item
        private var sidebar: WorkspaceFileOutline
        private var loadedTree: WorkspaceOutlineTree?
        private var expandedInOutline: Set<String> = []
        private var collapsingFolder: Item?
        private var updating = false

        init(_ sidebar: WorkspaceFileOutline) { self.sidebar = sidebar }

        func update(_ next: WorkspaceFileOutline, in outline: WorkspaceOutlineView) {
            let pinsChanged = sidebar.pinnedPaths != next.pinnedPaths
            sidebar = next
            outline.openNode = next.open
            outline.fileAction = next.fileAction
            outline.isPinned = next.isPinned
            outline.togglePin = next.togglePin

            // Reloading or restoring a tab's state can send selection and disclosure
            // notifications. Only user actions should write back to the shared model.
            updating = true
            defer { updating = false }
            let replacingTree = loadedTree !== next.tree
            let selectedURL = next.selection?.standardizedFileURL
            let oldSelection = (outline.item(atRow: outline.selectedRow) as? Item)?.node.id
            let anchor = replacingTree ? scrollAnchor(in: outline) : nil
            if replacingTree {
                loadedTree = next.tree
                expandedInOutline.removeAll()
                outline.reloadData()
            } else if pinsChanged {
                // Pinning the first item in a folder need not change its sort order.
                // Update the visible cells even when the tree itself stays the same.
                let rows = outline.rows(in: outline.visibleRect)
                if rows.length > 0 {
                    outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                                       columnIndexes: [0])
                }
            }

            let paths = next.expansion.expandedPaths
            for path in expandedInOutline.subtracting(paths) {
                if let item = next.tree.itemsByPath[path] { outline.collapseItem(item) }
            }
            // Parents come first so AppKit requests their children before we look them up.
            for path in paths.subtracting(expandedInOutline).sorted() {
                if let item = next.tree.itemsByPath[path], item.node.isDirectory, outline.row(forItem: item) >= 0 {
                    outline.expandItem(item)
                }
            }
            let item = selectedURL.flatMap { next.tree.itemsByPath[$0.path] }
            let row = item.map { outline.row(forItem: $0) } ?? -1
            if row != outline.selectedRow {
                if row >= 0 {
                    outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    outline.scrollRowToVisible(row)
                } else {
                    outline.deselectAll(nil)
                }
            }
            // Reloading temporarily collapses the tree and can clamp the scroll position.
            // Keep the same top row when a file changes while the user is browsing.
            if let anchor, row < 0 || selectedURL == oldSelection, let topItem = next.tree.itemsByPath[anchor.path] {
                let topRow = outline.row(forItem: topItem)
                if topRow >= 0 {
                    outline.scroll(NSPoint(x: outline.visibleRect.minX, y: outline.rect(ofRow: topRow).minY + anchor.offset))
                }
            }
        }

        private func scrollAnchor(in outline: NSOutlineView) -> (path: String, offset: CGFloat)? {
            let visible = outline.visibleRect
            let rows = outline.rows(in: visible)
            guard rows.length > 0, let item = outline.item(atRow: rows.location) as? Item else { return nil }
            return (item.node.id.path, visible.minY - outline.rect(ofRow: rows.location).minY)
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let item = item as? Item else { return sidebar.tree.nodes.count }
            return item.node.children?.count ?? 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            sidebar.tree.children(of: item as? Item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.node.isDirectory == true
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            return (outlineView as? WorkspaceOutlineView)?.cell(for: item.node)
        }

        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?,
                         item: Any) -> String? {
            (item as? Item)?.node.name
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard let item = notification.userInfo?["NSObject"] as? Item else { return }
            expandedInOutline.insert(item.node.id.path)
            if !updating { sidebar.expansion.setExpanded(true, for: item.node.url) }
        }

        func outlineViewItemWillCollapse(_ notification: Notification) {
            if collapsingFolder == nil { collapsingFolder = notification.userInfo?["NSObject"] as? Item }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard let item = notification.userInfo?["NSObject"] as? Item else { return }
            expandedInOutline.remove(item.node.id.path)
            // AppKit also reports the expanded descendants that disappear during a
            // normal collapse. Remember them for the next time their parent opens.
            guard item === collapsingFolder else { return }
            collapsingFolder = nil
            guard !updating else { return }
            let outline = notification.object as? WorkspaceOutlineView
            let recursive = outline?.collapsesDescendants ?? (NSApp.currentEvent?.modifierFlags.contains(.option) == true)
            if recursive {
                sidebar.expansion.collapseSubtree(at: item.node.url)
            } else {
                sidebar.expansion.setExpanded(false, for: item.node.url)
            }
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let outline = notification.object as? NSOutlineView else { return }
            let item = outline.item(atRow: outline.selectedRow) as? Item
            sidebar.selection = item?.node.id
        }
    }
}
