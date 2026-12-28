import AppKit
import Combine
import Foundation
import CoreServices

struct WorkspaceNode: Identifiable, Sendable, Equatable {
    /// Selection and row lookup use the same URL, standardized once during indexing.
    let id: URL
    let url: URL
    let name: String
    let children: [WorkspaceNode]?
    let modifiedAt: Date?

    init(url: URL, name: String, children: [WorkspaceNode]?, modifiedAt: Date? = nil) {
        id = url.standardizedFileURL
        self.url = url
        self.name = name
        self.children = children
        self.modifiedAt = modifiedAt
    }

    var isDirectory: Bool { children != nil }
    var isEditableDocument: Bool { WorkspaceFileIndex.isDocumentFilename(url.lastPathComponent) }
}

struct WorkspaceScanResult: Sendable {
    let nodes: [WorkspaceNode]
    let isTruncated: Bool
    /// 列挙できなかったサブフォルダ。これらは空のフォルダとして一覧に残る。
    let skippedDirectoryURLs: Set<URL>
    var skippedDirectories: Int { skippedDirectoryURLs.count }
}

/// ワークスペースのルート自体を列挙できなかったときのエラー。
/// 空の一覧と区別するため、サブフォルダの失敗とは分けて `scan` から投げる。
struct WorkspaceRootUnavailableError: LocalizedError, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case missing
        case permissionDenied
        case notDirectory
        case other(String)
    }

    let rootURL: URL
    let reason: Reason

    init(rootURL: URL, reason: Reason) {
        self.rootURL = rootURL
        self.reason = reason
    }

    init(rootURL: URL, underlying error: Error) {
        let error = error as NSError
        let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError)
            .flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
        let reason: Reason
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoSuchFile.rawValue
            || error.code == CocoaError.fileNoSuchFile.rawValue {
            reason = .missing
        } else if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoPermission.rawValue {
            reason = .permissionDenied
        } else if posix == Int(ENOTDIR) {
            reason = .notDirectory
        } else {
            reason = .other(error.localizedDescription)
        }
        self.init(rootURL: rootURL, reason: reason)
    }

    var errorDescription: String? {
        switch reason {
        case .missing:
            String(localized: "フォルダが見つかりません。削除または移動されたか、フォルダのあるディスクが取り外された可能性があります。")
        case .permissionDenied:
            String(localized: "このフォルダを読み込む権限がありません。フォルダを選び直してアクセスを許可してください。")
        case .notDirectory:
            String(localized: "この場所はフォルダではありません。")
        case let .other(message):
            message
        }
    }
}

enum WorkspaceFileIndex {
    static func isDocumentFilename(_ filename: String) -> Bool {
        ["md", "markdown", "txt"].contains((filename as NSString).pathExtension.lowercased())
    }

    private static let supportedExtensions: Set<String> = [
        "md", "markdown", "txt", "png", "jpg", "jpeg", "gif", "webp",
        "heic", "tif", "tiff", "bmp", "pdf"
    ]
    static let maximumEntries = 50_000
    private static let maximumDepth = 16

    /// ルートを列挙できないときは `WorkspaceRootUnavailableError` を投げる。
    /// 読めないサブフォルダは空として扱い、`skippedDirectories` に数える。
    static func scan(root: URL, maximumEntries: Int = maximumEntries)
        throws(WorkspaceRootUnavailableError) -> WorkspaceScanResult {
        var visited = 0
        var truncated = false
        var skipped = Set<URL>()
        let manager = FileManager.default

        func contents(of directory: URL) throws -> [URL] {
            try manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey,
                                                             .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        }

        func descend(_ directory: URL, depth: Int) -> [WorkspaceNode] {
            guard depth < maximumDepth else { truncated = true; return [] }
            guard let urls = try? contents(of: directory) else { skipped.insert(directory); return [] }
            return nodes(for: urls, depth: depth)
        }

        func nodes(for urls: [URL], depth: Int) -> [WorkspaceNode] {
            var nodes: [WorkspaceNode] = []
            for url in urls {
                guard visited < maximumEntries else { truncated = true; break }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey,
                                                               .contentModificationDateKey])
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    visited += 1
                    nodes.append(WorkspaceNode(url: url, name: url.lastPathComponent,
                                               children: descend(url, depth: depth + 1),
                                               modifiedAt: values?.contentModificationDate))
                } else if supportedExtensions.contains(url.pathExtension.lowercased()) {
                    visited += 1
                    nodes.append(WorkspaceNode(url: url, name: url.lastPathComponent, children: nil,
                                               modifiedAt: values?.contentModificationDate))
                }
            }
            nodes.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return nodes
        }

        let rootContents: [URL]
        do { rootContents = try contents(of: root) }
        catch { throw WorkspaceRootUnavailableError(rootURL: root, underlying: error) }
        return WorkspaceScanResult(nodes: nodes(for: rootContents, depth: 0), isTruncated: truncated,
                                   skippedDirectoryURLs: skipped)
    }
}

extension WorkspaceDocumentIndex {
    /// A standalone document grants lookup in its own directory. Follow only the directories
    /// named in an explicit relative link, while keeping lookup inside that directory tree.
    init(siblingsOf documentURL: URL, target: String = "") throws {
        let directory = documentURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        let target = target.trimmingCharacters(in: .whitespaces)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let manager = FileManager.default
        func contents(of folder: URL) throws -> [URL] {
            try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                            options: [.skipsHiddenFiles])
        }
        var directories = [directory]
        if target.contains("/") {
            if Self.isValidTarget(target), !target.hasSuffix("/") {
                let requested = directory.appendingPathComponent(target).standardizedFileURL
                    .deletingLastPathComponent().pathComponents
                let base = directory.pathComponents
                if requested.starts(with: base) {
                    for component in requested.dropFirst(base.count) {
                        let name = Self.folded(component)
                        directories = try directories.flatMap { folder in
                            try contents(of: folder).filter { child in
                                guard Self.folded(child.lastPathComponent) == name else { return false }
                                let values = try child.resourceValues(forKeys: keys)
                                return values.isDirectory == true && values.isSymbolicLink != true
                            }
                        }
                    }
                } else {
                    directories = []
                }
            } else {
                directories = []
            }
        }
        let documents = try directories.flatMap { folder in
            try contents(of: folder).filter { child in
                guard WorkspaceFileIndex.isDocumentFilename(child.lastPathComponent) else { return false }
                let values = try child.resourceValues(forKeys: keys)
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
        }
        self.init(documents: documents, root: directory)
    }
}

/// Balances `startAccessingSecurityScopedResource()`. Access ends when the last reference goes
/// away, so a store deallocated without `close()` does not leak the scope.
private final class WorkspaceSecurityScope {
    private let url: URL

    init?(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return nil }
        self.url = url
    }

    deinit { url.stopAccessingSecurityScopedResource() }
}

/// One recursive event stream per workspace. Poll only if event monitoring cannot start.
final class WorkspaceDirectoryMonitor: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private var fallbackTimer: DispatchSourceTimer?
    private let fileName: String?
    private let changed: @MainActor @Sendable () -> Void

    init(root: URL, fileName: String? = nil, fallbackInterval: TimeInterval = 3,
         createStream: (URL, inout FSEventStreamContext) -> FSEventStreamRef? = WorkspaceDirectoryMonitor.createStream,
         startStream: (FSEventStreamRef) -> Bool = FSEventStreamStart,
         changed: @escaping @MainActor @Sendable () -> Void) {
        self.fileName = fileName
        self.changed = changed
        var context = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = createStream(root, &context)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            if startStream(stream) { return }
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = max(0.01, fallbackInterval)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { Task { @MainActor in changed() } }
        fallbackTimer = timer
        timer.resume()
    }

    static func createStream(_ root: URL, _ context: inout FSEventStreamContext) -> FSEventStreamRef? {
        FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<WorkspaceDirectoryMonitor>.fromOpaque(info).takeUnretainedValue()
            // FileEvents supplies an array of C paths. A dropped batch requires a full check.
            if let fileName = monitor.fileName {
                let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
                guard (0..<count).contains(where: {
                    flags[$0] & rescan != 0 ||
                        (String(cString: names[$0]) as NSString).lastPathComponent.caseInsensitiveCompare(fileName) == .orderedSame
                }) else { return }
            }
            let changed = monitor.changed
            Task { @MainActor in changed() }
        }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
    }

    func stop() {
        fallbackTimer?.cancel()
        fallbackTimer = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var rootURL: URL?
    @Published private(set) var nodes: [WorkspaceNode] = [] {
        didSet {
            nodesRevision &+= 1
            updateVisibleNodes()
        }
    }
    private var nodesRevision = 0
    private var quickOpenCache: (root: URL, revision: Int, index: WorkspaceQuickOpenIndex)?

    /// 書類一覧が変わるまで、クイックオープン・Wikiリンク・結合のシートで同じ索引を使う。
    var quickOpenIndex: WorkspaceQuickOpenIndex {
        guard let rootURL else { return .empty }
        if let cache = quickOpenCache, cache.root == rootURL, cache.revision == nodesRevision {
            return cache.index
        }
        let index = WorkspaceQuickOpenIndex(nodes: nodes, root: rootURL)
        quickOpenCache = (rootURL, nodesRevision, index)
        return index
    }
    @Published private(set) var visibleTree = WorkspaceOutlineTree([])
    var visibleNodes: [WorkspaceNode] { visibleTree.nodes }
    @Published private(set) var documentURLs: [URL] = []
    @Published private(set) var documentIndex = WorkspaceDocumentIndex(documents: [])
    @Published private(set) var fileSystemRevision = 0
    @Published private(set) var isTruncated = false
    /// 列挙できなかったサブフォルダの数。
    @Published private(set) var skippedDirectoryCount = 0
    /// ルートを読めないときの理由。読めるようになると次の更新で nil に戻る。
    /// ルートの URL は保持したままにして、どのフォルダが読めないのかを表示できるようにする。
    @Published private(set) var rootUnavailableError: WorkspaceRootUnavailableError?
    var isRootUnavailable: Bool { rootUnavailableError != nil }
    @Published private(set) var errorMessage: String?
    @Published private(set) var viewSettings = WorkspaceViewSettings() {
        didSet { if viewSettings != oldValue { updateVisibleNodes() } }
    }
    private var displayGeneration = 0
    private var displayTask: Task<Void, Never>?
    /// The registry's locks, mirrored so views that observe this store re-evaluate
    /// `isDocumentLocked` when another store sharing the registry takes or releases a lock.
    @Published private(set) var lockedDocumentPaths: Set<String> = []

    /// 開いている書類と未保存のバッファー。同じ登録簿を渡したストアの間で共有する。
    let openDocumentRegistry: WorkspaceOpenDocumentRegistry
    /// ファイル一覧で開いているフォルダ。フォルダのウインドウの全タブが同じ展開状態を表示する。
    /// 開閉のたびに書類ウインドウ全体を再評価しないよう、ストアとは別に公開する。
    let treeExpansion = WorkspaceTreeExpansion()
    private var lockSubscription: AnyCancellable?
    private let defaults: UserDefaults
    private var securityScope: WorkspaceSecurityScope?
    private var generation = 0
    private var isRefreshing = false
    private var refreshPending = false
    /// `close()` の後は真。フォルダのセッションが終わったことをテストで確かめる。
    private(set) var isClosed = false
    private var directoryMonitor: WorkspaceDirectoryMonitor?
    private var lastRefresh = Date.distantPast

    // Open documents live in the shared registry. These forwarders keep the store's API so
    // callers do not need to know whether the registry is shared.

    /// Observed only by embedded document views; see `WorkspaceContentRevisions`.
    /// The registry's single instance, so typing does not publish through this store.
    var contentRevisions: WorkspaceContentRevisions { openDocumentRegistry.contentRevisions }
    var openBufferRevisions: [URL: Int] { openDocumentRegistry.openBufferRevisions }
    /// Includes documents outside this store's root when the registry is shared;
    /// consumers filter by root or check membership of specific files.
    var openDocumentURLs: [URL] { openDocumentRegistry.openDocumentURLs }

    func openBufferDidChange(for url: URL) { openDocumentRegistry.openBufferDidChange(for: url) }

    func registerOpenBuffer(id: UUID, url: URL, document: @escaping () -> MarkdownDocument,
                            isReadOnly: @escaping () -> Bool = { false },
                            updateText: @escaping (String) -> Void) {
        openDocumentRegistry.registerOpenBuffer(id: id, url: url, document: document,
                                                isReadOnly: isReadOnly, updateText: updateText)
    }

    func unregisterOpenBuffer(id: UUID, url: URL) {
        openDocumentRegistry.unregisterOpenBuffer(id: id, url: url)
    }

    func openBufferSnapshots(under root: URL? = nil, including requested: Set<URL>? = nil) throws -> [URL: Data] {
        try openDocumentRegistry.openBufferSnapshots(under: root, including: requested)
    }

    func openBufferDocuments(under root: URL? = nil, including requested: Set<URL>? = nil) throws -> [URL: MarkdownDocument] {
        try openDocumentRegistry.openBufferDocuments(under: root, including: requested)
    }

    func validateOpenBuffers(in plan: WorkspaceMovePlan, allowAppliedData: Bool = false) throws {
        try openDocumentRegistry.validateOpenBuffers(in: plan, allowAppliedData: allowAppliedData)
    }

    func applyOpenBufferChanges(in plan: WorkspaceMovePlan) throws {
        try openDocumentRegistry.applyOpenBufferChanges(in: plan)
    }

    func lockOpenDocuments(in plan: WorkspaceMovePlan) -> UUID {
        openDocumentRegistry.lockOpenDocuments(in: plan)
    }

    func unlockOpenDocuments(_ id: UUID) { openDocumentRegistry.unlockOpenDocuments(id) }

    func isDocumentLocked(_ url: URL?) -> Bool { openDocumentRegistry.isDocumentLocked(url) }

    func isDocumentReadOnly(_ url: URL) -> Bool { openDocumentRegistry.isDocumentReadOnly(url) }

    func registerOpenDocument(_ url: URL) { openDocumentRegistry.registerOpenDocument(url) }

    func unregisterOpenDocument(_ url: URL) { openDocumentRegistry.unregisterOpenDocument(url) }

    /// - Parameter openDocuments: 省略するとこのストア専用の登録簿を作る。
    /// ルートは持たずに始まる。開くフォルダは `WorkspaceWindowCoordinator` が `setRoot(_:)` で決める。
    init(defaults: UserDefaults = .standard,
         openDocuments: WorkspaceOpenDocumentRegistry = WorkspaceOpenDocumentRegistry()) {
        self.defaults = defaults
        openDocumentRegistry = openDocuments
        lockedDocumentPaths = openDocuments.lockedDocumentPaths
        // Forward lock changes only. Content revisions change on every keystroke and must not
        // re-evaluate every view that observes this store.
        lockSubscription = openDocuments.$lockedDocumentPaths.dropFirst().sink { [weak self] paths in
            MainActor.assumeIsolated { self?.lockedDocumentPaths = paths }
        }
    }

    /// 保存済みブックマークから開くフォルダを求める。解決できない（削除・取り外し）ときは
    /// ブックマークに記録されたパスを返し、どのフォルダが読めないのかを示せるようにする。
    static func restoreBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var stale = false
        if let url = (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                               relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [],
                         relativeTo: nil, bookmarkDataIsStale: &stale)) {
            return (url, stale)
        }
        guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path else {
            return nil
        }
        // 作り直すとセキュリティスコープ付きの元のブックマークを失うため、古い扱いにしない。
        return (URL(fileURLWithPath: path, isDirectory: true), false)
    }

    /// ストアの外で起きたフォルダの失敗を、このフォルダのウインドウの警告に出す。
    func reportError(_ message: String) { errorMessage = message }

    /// フォルダのブックマークを作る。セキュリティスコープ付きを優先し、作れないときは通常のものにする。
    static func bookmarkData(for url: URL) throws -> Data {
        let data = try? url.bookmarkData(options: [.withSecurityScope],
                                         includingResourceValuesForKeys: nil,
                                         relativeTo: nil)
        return try data ?? url.bookmarkData(options: [],
                                            includingResourceValuesForKeys: nil,
                                            relativeTo: nil)
    }

    /// ルートが読めない間だけ読み直す。アプリが前面に戻ったときやボリュームのマウント時に呼ぶ。
    func refreshIfRootUnavailable() {
        if isRootUnavailable { refresh(force: true) }
    }

    func setRoot(_ url: URL) {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        directoryMonitor?.stop()
        directoryMonitor = nil
        // Release the previous root's access before starting the new one.
        securityScope = nil
        securityScope = WorkspaceSecurityScope(url)
        isClosed = false
        if rootURL != url { treeExpansion.removeAll() }
        rootURL = url
        if let data = defaults.data(forKey: settingsKey(for: url)),
           let saved = try? JSONDecoder().decode(WorkspaceViewSettings.self, from: data) {
            viewSettings = saved
        } else {
            viewSettings = WorkspaceViewSettings()
        }
        nodes = []
        rootUnavailableError = nil
        skippedDirectoryCount = 0
        // Published caches belong to the previous root until their worker finishes.
        // Clear them synchronously so the new workspace cannot expose old files.
        visibleTree = WorkspaceOutlineTree([])
        documentIndex = WorkspaceDocumentIndex(documents: [])
        documentURLs = []
        generation += 1
        isRefreshing = false
        lastRefresh = .distantPast
        refreshPending = false
        fileSystemRevision &+= 1
        directoryMonitor = WorkspaceDirectoryMonitor(root: url) { [weak self] in
            // An event queued before close() must not publish for a closed root.
            guard let self, !self.isClosed else { return }
            self.fileSystemRevision &+= 1
            self.refresh(force: true)
        }
        refresh()
    }

    /// ルートの寿命を終える。フォルダの監視とアクセス権を手放し、実行中の読み込みや表示の更新を
    /// 捨てて、以後は何も公開しない。共有の登録簿には触れない。何度呼んでもよい。
    /// 公開済みの値（`rootURL` や一覧）は残すので、閉じる途中のウインドウの表示は変わらない。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        directoryMonitor?.stop()
        directoryMonitor = nil
        securityScope = nil
        displayTask?.cancel()
        displayTask = nil
        displayGeneration += 1
        // An in-flight scan compares its generation before publishing.
        generation += 1
        isRefreshing = false
        refreshPending = false
    }

    func clearError() { errorMessage = nil }

    private func updateVisibleNodes() {
        func documents(in nodes: [WorkspaceNode]) -> [URL] {
            nodes.flatMap { node in
                node.children.map { documents(in: $0) } ?? (node.isEditableDocument ? [node.url] : [])
            }
        }
        let urls = documents(in: nodes)
        displayGeneration += 1
        let requested = displayGeneration
        displayTask?.cancel()
        guard !isClosed, let rootURL else { return }
        let nodes = nodes
        let settings = viewSettings
        let existingIndex = documentURLs == urls ? documentIndex : nil
        displayTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                (settings.display(nodes, root: rootURL), existingIndex ?? WorkspaceDocumentIndex(documents: urls, root: rootURL))
            }.value
            guard let self, !Task.isCancelled, self.displayGeneration == requested else { return }
            if self.documentURLs != urls {
                self.documentIndex = result.1
                self.documentURLs = urls
            }
            if self.visibleNodes != result.0 { self.visibleTree = WorkspaceOutlineTree(result.0) }
        }
    }

    var availableExtensions: [String] {
        WorkspaceViewSettings.availableExtensions(in: nodes)
    }

    func togglePin(_ url: URL) {
        guard let rootURL else { return }
        viewSettings.togglePin(url, root: rootURL)
        saveViewSettings()
    }

    func remapPins(from source: URL, to destination: URL) {
        guard let rootURL else { return }
        viewSettings.remapPins(from: source, to: destination, root: rootURL)
        saveViewSettings()
    }

    func removePins(under source: URL) {
        guard let rootURL else { return }
        viewSettings.removePins(under: source, root: rootURL)
        saveViewSettings()
    }

    func setSortOrder(_ value: WorkspaceViewSettings.SortOrder) {
        viewSettings.sortOrder = value
        saveViewSettings()
    }

    func setFileFilter(_ value: WorkspaceViewSettings.FileFilter) {
        viewSettings.filter = value
        saveViewSettings()
    }

    func setExtensionFilter(_ value: String?) {
        viewSettings.fileExtension = value
        saveViewSettings()
    }

    private func saveViewSettings() {
        guard let rootURL, let data = try? JSONEncoder().encode(viewSettings) else { return }
        defaults.set(data, forKey: settingsKey(for: rootURL))
    }

    private func settingsKey(for root: URL) -> String {
        "workspaceViewSettings.\(root.resolvingSymlinksInPath().standardizedFileURL.path)"
    }

    func refresh(force: Bool = false) {
        guard !isClosed, let rootURL else { return }
        if isRefreshing {
            if force { refreshPending = true }
            return
        }
        guard force || Date().timeIntervalSince(lastRefresh) >= 2 else { return }
        isRefreshing = true
        lastRefresh = Date()
        let currentGeneration = generation
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { () throws(WorkspaceRootUnavailableError) -> WorkspaceScanResult in
                    try WorkspaceFileIndex.scan(root: rootURL)
                }
            }.value
            guard currentGeneration == generation else { return }
            switch result {
            case let .success(result):
                if rootUnavailableError != nil { rootUnavailableError = nil }
                if nodes != result.nodes { nodes = result.nodes }
                if isTruncated != result.isTruncated { isTruncated = result.isTruncated }
                if skippedDirectoryCount != result.skippedDirectories {
                    skippedDirectoryCount = result.skippedDirectories
                }
            case let .failure(error):
                // 以前の一覧は存在しないファイルを指しうるため残さない。
                if rootUnavailableError != error { rootUnavailableError = error }
                if !nodes.isEmpty { nodes = [] }
                if isTruncated { isTruncated = false }
                if skippedDirectoryCount != 0 { skippedDirectoryCount = 0 }
            }
            isRefreshing = false
            if refreshPending {
                refreshPending = false
                refresh(force: true)
            }
        }
    }
}
