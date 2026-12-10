import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class WorkspaceOutlineViewTests: XCTestCase {
    private let folder = WorkspaceNode(url: URL(fileURLWithPath: "/book/Notes", isDirectory: true),
                                       name: "Notes", children: [])
    private let attachment = WorkspaceNode(url: URL(fileURLWithPath: "/book/map.pdf"),
                                           name: "map.pdf", children: nil)

    private func host(open: @escaping (WorkspaceNode) -> Void = { _ in },
                      togglePin: @escaping (WorkspaceNode) -> Void = { _ in },
                      fileAction: @escaping (WorkspaceFileAction) -> Void = { _ in }) throws -> WorkspaceOutlineView {
        _ = NSApplication.shared
        let tree = WorkspaceFileOutline(tree: WorkspaceOutlineTree([folder, attachment]),
                                        expansion: WorkspaceTreeExpansion(), selection: .constant(nil),
                                        pinnedPaths: [], isPinned: { _ in false }, togglePin: togglePin,
                                        open: open, fileAction: fileAction)
        let controller = NSHostingController(rootView: tree.frame(width: 280, height: 400))
        let window = NSWindow(contentViewController: controller)
        window.makeKeyAndOrderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        controller.view.layoutSubtreeIfNeeded()
        func outline(in view: NSView) -> WorkspaceOutlineView? {
            if let outline = view as? WorkspaceOutlineView { return outline }
            return view.subviews.lazy.compactMap { outline(in: $0) }.first
        }
        let outlineView = try XCTUnwrap(outline(in: controller.view))
        XCTAssertEqual(outlineView.numberOfRows, 2)
        return outlineView
    }

    private func mouseEvent(_ type: NSEvent.EventType, row: Int, clicks: Int = 1,
                            in view: WorkspaceOutlineView) throws -> NSEvent {
        let rect = view.rect(ofRow: row)
        let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: try XCTUnwrap(view.window).windowNumber,
            context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    func testClickingAnAttachmentTwiceOpensOnceAndAccessibilityCanOpenIt() throws {
        var opened: [URL] = []
        let outline = try host(open: { opened.append($0.url) })
        for count in [1, 2] {
            outline.openClickedFile(at: 1, event: try mouseEvent(.leftMouseUp, row: 1, clicks: count, in: outline))
        }
        XCTAssertEqual(opened, [attachment.url])
        // AppKit's AXRow and AXCell proxies implement the attribute-based accessibility API.
        let rows = try XCTUnwrap(outline.accessibilityAttributeValue(.rows) as? [NSObject])
        func accessibilityCell(at index: Int) throws -> NSObject {
            let row = try XCTUnwrap(rows.dropFirst(index).first)
            let children = try XCTUnwrap(row.accessibilityAttributeValue(.children) as? [NSObject])
            return try XCTUnwrap(children.first)
        }
        XCTAssertFalse(try accessibilityCell(at: 0).accessibilityActionNames().contains(.press))
        let cell = try accessibilityCell(at: 1)
        XCTAssertEqual(cell.accessibilityAttributeValue(.description) as? String, attachment.name)
        XCTAssertTrue(cell.accessibilityActionNames().contains(.press))
        cell.accessibilityPerformAction(.press)
        XCTAssertEqual(opened, [attachment.url, attachment.url])
    }

    func testContextMenuTargetsClickedItemWithoutOpeningIt() throws {
        var opened: [URL] = [], pinned: [URL] = [], actions: [String] = []
        let outline = try host(open: { opened.append($0.url) }, togglePin: { pinned.append($0.url) },
                               fileAction: { actions.append($0.id) })
        outline.selectRowIndexes([1], byExtendingSelection: false)
        let menu = try XCTUnwrap(outline.menu(for: mouseEvent(.rightMouseDown, row: 0, in: outline)))
        func perform(_ title: String) throws {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            menu.performActionForItem(at: menu.index(of: item))
        }
        try perform(String(localized: "ピン留め"))
        try perform(String(localized: "新規Markdown書類…"))
        try perform(String(localized: "名前を変更…"))
        XCTAssertEqual(pinned, [folder.url])
        XCTAssertEqual(actions, [WorkspaceFileAction.createDocument(folder.url).id, WorkspaceFileAction.rename(folder.url).id])
        let fileMenu = try XCTUnwrap(outline.menu(for: mouseEvent(.rightMouseDown, row: 1, in: outline)))
        XCTAssertNil(fileMenu.item(withTitle: String(localized: "新規フォルダ…")))
        XCTAssertTrue(opened.isEmpty)
    }
}
