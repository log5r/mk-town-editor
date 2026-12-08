import AppKit
import SwiftUI

/// ファイル一覧で開いているフォルダ。フォルダのウインドウでは書類ごとのタブがそれぞれサイドバーを
/// 持つため、展開状態をビューに置くと、別の書類を開くたびに一覧が畳まれる。ストアごとに1つ持ち、
/// 同じフォルダの全タブで共有する。
@MainActor
final class WorkspaceTreeExpansion: ObservableObject {
    @Published private(set) var expandedPaths: Set<String> = []

    func isExpanded(_ url: URL) -> Bool { expandedPaths.contains(Self.key(url)) }

    func setExpanded(_ expanded: Bool, for url: URL) {
        let key = Self.key(url)
        guard expandedPaths.contains(key) != expanded else { return }
        if expanded { expandedPaths.insert(key) } else { expandedPaths.remove(key) }
    }

    /// 書類を含むフォルダをすべて開き、一覧で書類の行が見えるようにする。ルートの外の書類は無視する。
    func expandAncestors(of document: URL, under root: URL) {
        let rootComponents = root.standardizedFileURL.pathComponents
        let components = WorkspaceFolderLibrary.normalized(document).pathComponents
        guard components.count > rootComponents.count + 1,
              components.starts(with: rootComponents) else { return }
        var directory = root.standardizedFileURL
        var keys = expandedPaths
        for component in components[rootComponents.count..<(components.count - 1)] {
            directory.appendPathComponent(component)
            keys.insert(Self.key(directory))
        }
        if keys != expandedPaths { expandedPaths = keys }
    }

    func removeAll() {
        if !expandedPaths.isEmpty { expandedPaths = [] }
    }

    /// Folder URLs from a scan may carry a trailing slash; the path compares them reliably.
    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }
}

/// フォルダのファイル一覧。書類ウインドウのサイドバーと、書類のないフォルダのウインドウで使う。
/// シートは表示する側が持ち、ここでは `Actions` で要求だけを伝える。`nil` の操作はボタンを出さない。
struct WorkspaceFileSidebar: View {
    struct Actions {
        var openNode: (WorkspaceNode) -> Void
        var fileAction: (WorkspaceFileAction) -> Void
        var quickOpen: (() -> Void)?
        var dailyNote: (() -> Void)?
        var tasks: (() -> Void)?
        var folderSettings: (() -> Void)?
        var tags: (() -> Void)?
        var attachmentAudit: (() -> Void)?
    }

    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @Environment(\.workspaceWindowCoordinator) private var coordinator
    @Environment(\.workspaceFolderSession) private var session
    let currentDocumentURL: URL?
    @Binding var selection: URL?
    let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            if workspaceStore.rootURL == nil {
                noFolderView
            } else if let failure = workspaceStore.rootUnavailableError {
                rootUnavailableView(failure)
            } else {
                fileList
            }
        }
        .onChange(of: ExpansionTarget(document: currentDocumentURL, root: workspaceStore.rootURL),
                  initial: true) { _, target in
            guard let document = target.document, let root = target.root else { return }
            workspaceStore.treeExpansion.expandAncestors(of: document, under: root)
        }
    }

    private struct ExpansionTarget: Equatable {
        let document: URL?
        let root: URL?
    }

    private var isWorkspaceReadable: Bool {
        workspaceStore.rootURL != nil && !workspaceStore.isRootUnavailable
    }

    private var header: some View {
        HStack {
            Text(workspaceStore.rootURL?.lastPathComponent ?? String(localized: "フォルダ未選択"))
                .font(.headline)
                .lineLimit(1)
            Spacer()
            Button("フォルダを開く…", systemImage: "folder.badge.plus") { coordinator?.chooseFolder() }
                .labelStyle(.iconOnly)
                .disabled(coordinator == nil)
                .help("フォルダを新しいウインドウで開く")
            if let quickOpen = actions.quickOpen {
                Button("ファイル名で開く…", systemImage: "magnifyingglass", action: quickOpen)
                    .labelStyle(.iconOnly)
                    .disabled(!isWorkspaceReadable)
                    .help("ファイル名で書類を探す")
            }
            if let dailyNote = actions.dailyNote {
                Button("日付ノートを開く…", systemImage: "calendar", action: dailyNote)
                    .labelStyle(.iconOnly)
                    .disabled(!isWorkspaceReadable)
                    .help("日付ノートを開く")
            }
            if let tasks = actions.tasks {
                Button("未完了のタスクを表示…", systemImage: "checklist", action: tasks)
                    .labelStyle(.iconOnly)
                    .disabled(!isWorkspaceReadable)
                    .help("未完了のタスクを表示")
            }
            if let root = workspaceStore.rootURL {
                if let folderSettings = actions.folderSettings {
                    Button("フォルダの編集設定", systemImage: "gearshape", action: folderSettings)
                        .labelStyle(.iconOnly)
                        .help("このフォルダの字下げ・添付先・Markdown構文")
                }
                Menu {
                    Button("新規Markdown書類…") { actions.fileAction(.createDocument(root)) }
                    Button("新規フォルダ…") { actions.fileAction(.createFolder(root)) }
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(workspaceStore.isRootUnavailable)
                .help("ワークスペースに作成")
                filterMenu
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("並び順", selection: Binding(
                get: { workspaceStore.viewSettings.sortOrder },
                set: { workspaceStore.setSortOrder($0) }
            )) {
                ForEach(WorkspaceViewSettings.SortOrder.allCases, id: \.self) { value in
                    Text(value.title).tag(value)
                }
            }
            Picker("表示", selection: Binding(
                get: { workspaceStore.viewSettings.filter },
                set: { workspaceStore.setFileFilter($0) }
            )) {
                ForEach(WorkspaceViewSettings.FileFilter.allCases, id: \.self) { value in
                    Text(value.title).tag(value)
                }
            }
            Divider()
            Button("すべての拡張子") { workspaceStore.setExtensionFilter(nil) }
            ForEach(workspaceStore.availableExtensions, id: \.self) { ext in
                Button {
                    workspaceStore.setExtensionFilter(ext)
                } label: {
                    if workspaceStore.viewSettings.fileExtension == ext {
                        Label(".\(ext)", systemImage: "checkmark")
                    } else {
                        Text(".\(ext)")
                    }
                }
            }
            if actions.tags != nil || actions.attachmentAudit != nil {
                Divider()
            }
            if let tags = actions.tags {
                Button("タグ一覧…", action: tags)
            }
            if let attachmentAudit = actions.attachmentAudit {
                Button("添付ファイルを確認…", action: attachmentAudit)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .disabled(workspaceStore.isRootUnavailable)
        .help("並び順とフィルター")
    }

    /// フォルダに属さないウインドウ。以前の版で開いていたフォルダは最近使ったフォルダに引き継いでいる。
    private var noFolderView: some View {
        ContentUnavailableView {
            Label("フォルダを開く", systemImage: "folder")
        } description: {
            Text("Markdown書類と添付を一覧できます")
        } actions: {
            Button("フォルダを開く…") { coordinator?.chooseFolder() }
                .disabled(coordinator == nil)
            if let coordinator {
                WorkspaceRecentFolderButtons(library: coordinator.library, coordinator: coordinator)
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// ルートを読めないときに空の一覧を出さず、理由と対処を示す。
    private func rootUnavailableView(_ failure: WorkspaceRootUnavailableError) -> some View {
        ContentUnavailableView {
            Label("フォルダにアクセスできません", systemImage: "folder.badge.questionmark")
        } description: {
            VStack(spacing: 6) {
                Text(failure.localizedDescription)
                Text(verbatim: failure.rootURL.path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        } actions: {
            Button("フォルダを選び直す…") {
                if let session { coordinator?.reselectFolder(for: session) } else { coordinator?.chooseFolder() }
            }
            .disabled(coordinator == nil)
            Button("再試行") { workspaceStore.refresh(force: true) }
        }
        .frame(maxHeight: .infinity)
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { selection ?? currentDocumentURL?.standardizedFileURL },
                                    set: { selection = $0 })) {
                WorkspaceTreeRows(nodes: workspaceStore.visibleNodes,
                                  expansion: workspaceStore.treeExpansion,
                                  isPinned: isPinned, open: actions.openNode)
            }
            .contextMenu(forSelectionType: URL.self) { urls in
                if let url = urls.first, let node = workspaceNode(at: url) {
                    fileContextActions(for: node)
                }
            } primaryAction: { urls in
                guard ListKeyboardSelection.isKeyboardActivation else { return }
                if let url = urls.first, let node = workspaceNode(at: url), !node.isDirectory {
                    actions.openNode(node)
                }
            }
            .listStyle(.sidebar)
            if workspaceStore.isTruncated {
                Text("項目が多いため一部のみ表示しています")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            if workspaceStore.skippedDirectoryCount > 0 {
                Text("読み込めなかったフォルダ: \(workspaceStore.skippedDirectoryCount)件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
    }

    private func workspaceNode(at url: URL) -> WorkspaceNode? {
        WorkspaceNode.first(at: url, in: workspaceStore.visibleNodes)
    }

    @ViewBuilder
    private func fileContextActions(for node: WorkspaceNode) -> some View {
        Button(isPinned(node) ? "ピン留めを外す" : "ピン留め") {
            workspaceStore.togglePin(node.url)
        }
        Divider()
        if node.isDirectory {
            Button("新規Markdown書類…") { actions.fileAction(.createDocument(node.url)) }
            Button("新規フォルダ…") { actions.fileAction(.createFolder(node.url)) }
            Divider()
        }
        Button("名前を変更…") { actions.fileAction(.rename(node.url)) }
        Button("移動…") { actions.fileAction(.move(node.url)) }
        Button("ゴミ箱へ移動…", role: .destructive) { actions.fileAction(.trash(node.url)) }
    }

    private func isPinned(_ node: WorkspaceNode) -> Bool {
        guard let root = workspaceStore.rootURL else { return false }
        return workspaceStore.viewSettings.isPinned(node.url, root: root)
    }
}

/// The folder tree with explicit disclosure state, so every tab of a folder shows the same
/// folders open. Only this view observes the expansion, not the whole document window.
struct WorkspaceTreeRows: View {
    let nodes: [WorkspaceNode]
    @ObservedObject var expansion: WorkspaceTreeExpansion
    let isPinned: (WorkspaceNode) -> Bool
    let open: (WorkspaceNode) -> Void

    var body: some View {
        let runs = siblingRuns
        ForEach(runs.indices, id: \.self) { index in
            let run = runs[index]
            if run.first?.isDirectory == true {
                ForEach(run) { node in
                    DisclosureGroup(isExpanded: Binding(get: { expansion.isExpanded(node.url) },
                                                        set: { expansion.setExpanded($0, for: node.url) })) {
                        WorkspaceTreeRows(nodes: node.children ?? [], expansion: expansion,
                                          isPinned: isPinned, open: open)
                    } label: {
                        WorkspaceTreeLabel(node: node, isPinned: isPinned)
                            .tag(node.id)
                    }
                }
            } else {
                ForEach(run) { node in
                    WorkspaceTreeLabel(node: node, isPinned: isPinned)
                        .activatesOnClick { open(node) }
                }
            }
        }
    }

    // A file always contributes one row. Let List enumerate those IDs without building
    // every row to find out whether it also contains a disclosure group.
    private var siblingRuns: [ArraySlice<WorkspaceNode>] {
        var runs: [ArraySlice<WorkspaceNode>] = []
        var remaining = nodes[...]
        while let first = remaining.first {
            let end = remaining.firstIndex { $0.isDirectory != first.isDirectory } ?? remaining.endIndex
            runs.append(remaining[..<end])
            remaining = remaining[end...]
        }
        return runs
    }
}

/// List can identify offscreen rows without evaluating their icons or pin state.
private struct WorkspaceTreeLabel: View {
    let node: WorkspaceNode
    let isPinned: (WorkspaceNode) -> Bool

    var body: some View {
        HStack {
            Label(node.name, systemImage: icon)
            if isPinned(node) { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
        }
    }

    private var icon: String {
        if node.isDirectory { return "folder" }
        return node.isEditableDocument ? "doc.text" : "paperclip"
    }
}

/// 最近使ったフォルダのうち新しい3件。フォルダに属さないウインドウから開き直せるようにする。
struct WorkspaceRecentFolderButtons: View {
    static let maximumCount = 3
    @ObservedObject var library: WorkspaceFolderLibrary
    let coordinator: WorkspaceWindowCoordinator

    struct Item {
        let entry: WorkspaceFolderLibrary.Entry
        let title: String
    }

    /// The newest folders, titled so that folders with the same name can be told apart.
    static func items(in library: WorkspaceFolderLibrary) -> [Item] {
        let entries = Array(library.entries.prefix(maximumCount))
        let titles = WorkspaceWindowCoordinator.menuTitles(forPaths: entries.map(\.path))
        return zip(entries, titles).map(Item.init)
    }

    var body: some View {
        let items = Self.items(in: library)
        if !items.isEmpty {
            VStack(spacing: 4) {
                Text("最近使ったフォルダ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(items, id: \.entry.id) { item in
                    Button {
                        coordinator.openRecent(item.entry)
                    } label: {
                        Label(item.title, systemImage: "folder")
                    }
                    .buttonStyle(.link)
                    .help(item.entry.path)
                }
            }
            .padding(.top, 8)
        }
    }
}
