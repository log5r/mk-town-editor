import AppKit
import SwiftUI

/// フォルダを開いたウインドウの組を管理する（Issue #157）。フォルダごとに `WorkspaceFolderSession` を
/// 1つ持ち、同じフォルダを開き直すと既存のウインドウを前面に出す。フォルダを開く操作（メニュー、
/// サイドバー、最近使ったフォルダ、CLI）と、ほかの書類を開く操作は、すべてここを通る。
@MainActor
final class WorkspaceWindowCoordinator: ObservableObject {
    /// AppKit の書類管理とアプリの起動状態に触れる部分。テストでは差し替える。
    struct Dependencies {
        /// 書類を表示せずに開く。すでに開いている書類はその書類を返す。
        var openDocument: @MainActor (URL) async throws -> NSDocument
        /// フォルダを開く要求でアプリを前面に出す。`--background` の要求では呼ばない。
        var activate: @MainActor () -> Void
        /// 書類のないときに表示するウインドウの中身。
        var makeHomeContent: @MainActor (WorkspaceFolderSession) -> NSViewController
        /// 閉じる操作がタイトルバーの赤いボタンから来たか。タブのグループ全体が閉じる。
        var isClosingFromRedButton: @MainActor () -> Bool
        /// フォルダを選ぶパネルを表示する。テストでは表示せずに記録する。
        var presentFolderPanel: @MainActor (NSOpenPanel, @escaping (NSApplication.ModalResponse) -> Void) -> Void = {
            panel, completion in panel.beginAttached(completionHandler: completion)
        }

        static func live(settingsStore: EditorSettingsStore, navigation: DocumentLinkNavigation,
                         layoutActivation: WorkspaceLayoutActivation) -> Dependencies {
            Dependencies(
                openDocument: { url in
                    try await withCheckedThrowingContinuation { continuation in
                        NSDocumentController.shared.openDocument(withContentsOf: url,
                                                                 display: false) { document, _, error in
                            if let document { continuation.resume(returning: document) }
                            else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                        }
                    }
                },
                activate: { NSApp.activate() },
                makeHomeContent: { session in
                    NSHostingController(rootView: WorkspaceFolderHomeView()
                        .environmentObject(settingsStore)
                        .environmentObject(navigation)
                        .environmentObject(session.store)
                        .environmentObject(layoutActivation)
                        .environment(\.workspaceWindowCoordinator, session.coordinator)
                        .environment(\.workspaceFolderSession, session))
                },
                isClosingFromRedButton: { WorkspaceWindowCoordinator.isRedCloseButton(NSApp.currentEvent) })
        }
    }

    /// 単独のウインドウ・フォルダのウインドウの区別なく、開いている書類と未保存のバッファーを共有する。
    let registry = WorkspaceOpenDocumentRegistry()
    let library: WorkspaceFolderLibrary
    /// どのフォルダにも属さないウインドウのストア。ルートは持たない。
    let standaloneStore: WorkspaceStore
    let dependencies: Dependencies
    /// フォルダの開閉と書類ウインドウの所属が変わるたびに増える。ビューはこれを見てストアを選び直す。
    @Published private(set) var membershipRevision = 0
    /// 正規化したルートのパスごとのセッション。
    private(set) var sessions: [String: WorkspaceFolderSession] = [:]
    private let defaults: UserDefaults
    /// 表示中の「フォルダを開く…」のパネル。答えが出るまで保持し、2つ目を開かない。
    private weak var folderPanel: NSOpenPanel?

    init(defaults: UserDefaults = .standard, library: WorkspaceFolderLibrary? = nil,
         dependencies: Dependencies) {
        self.defaults = defaults
        self.library = library ?? WorkspaceFolderLibrary(defaults: defaults)
        self.dependencies = dependencies
        standaloneStore = WorkspaceStore(defaults: defaults, openDocuments: registry)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeMain(_:)),
                                               name: NSWindow.didBecomeMainNotification, object: nil)
    }

    /// The key that identifies a folder. The same folder reached through a symbolic link or a
    /// non-standard path shares the key.
    static func key(for root: URL) -> String { WorkspaceFolderLibrary.normalized(root).path }

    var openSessions: [WorkspaceFolderSession] { Array(sessions.values) }

    // MARK: - Opening folders

    /// 標準のパネルでフォルダを選んで開く。書類のウインドウがなくても使える。
    /// パネルの表示中に呼ぶと、新しいパネルを作らずに表示中のパネルを前面に出す。
    func chooseFolder() {
        if let panel = folderPanel {
            if panel.isVisible {
                if let parent = panel.sheetParent { parent.makeKeyAndOrderFront(nil) }
                panel.makeKeyAndOrderFront(nil)
            }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "開く")
        folderPanel = panel
        dependencies.presentFolderPanel(panel) { [weak self] response in
            self?.folderPanel = nil
            guard response == .OK, let url = panel.url else { return }
            self?.openFolder(at: url)
        }
    }

    /// フォルダを開く唯一の入口。同じフォルダのセッションがあればそのウインドウを前面に出す。
    /// 読めないフォルダも開き、ルートを読めない理由と再試行の手段を表示する。
    @discardableResult
    func openFolder(at url: URL, activates: Bool = true) -> WorkspaceFolderSession {
        openFolder(at: url, activates: activates) { [library] in try library.record(url) }
    }

    /// 最近使ったフォルダを開く。移動したフォルダは移動先で開いてブックマークを作り直し、
    /// 削除・取り外したフォルダは記録されたパスで利用不可として開いてブックマークを残す。
    @discardableResult
    func openRecent(_ entry: WorkspaceFolderLibrary.Entry, activates: Bool = true) -> WorkspaceFolderSession {
        let resolved = library.resolve(entry)
        let exists = FileManager.default.fileExists(atPath: resolved.url.path)
        return openFolder(at: resolved.url, activates: activates) { [library] in
            // Re-creating the bookmark of a missing folder would lose its security scope, and the
            // folder could not be reopened when the disk comes back.
            guard exists else { return }
            if resolved.isStale { try library.refreshBookmark(for: entry, resolvedURL: resolved.url) }
            try library.record(resolved.url)
        }
    }

    /// `record` runs after the store has started accessing the folder, so a bookmark can be made
    /// from a security-scoped URL.
    private func openFolder(at url: URL, activates: Bool,
                            record: () throws -> Void) -> WorkspaceFolderSession {
        let key = Self.key(for: url)
        if let session = sessions[key] {
            // Reopening counts as recent use; the session already holds the folder's access.
            do { try record() } catch { session.store.reportError(error.localizedDescription) }
            if activates { dependencies.activate() }
            session.showFront(activates: activates)
            return session
        }
        let store = WorkspaceStore(defaults: defaults, openDocuments: registry)
        store.setRoot(url)
        do { try record() } catch { store.reportError(error.localizedDescription) }
        let session = WorkspaceFolderSession(rootURL: store.rootURL ?? WorkspaceFolderLibrary.normalized(url),
                                             store: store, coordinator: self)
        sessions[key] = session
        membershipDidChange()
        if activates { dependencies.activate() }
        session.begin(lastDocument: library.lastDocumentURL(for: url), activates: activates)
        return session
    }

    /// フォルダの書類を標準の保存確認を通して閉じ、セッションを終える。確認をすべて終えてから閉じるため、
    /// 取り消すと何も閉じない。
    func closeFolder(_ session: WorkspaceFolderSession) {
        Task { await session.closeFolder() }
    }

    /// 別のフォルダを選んでこのセッションのルートにする。同じフォルダを選び直すとアクセス権を取り戻す。
    func reselectFolder(for session: WorkspaceFolderSession) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "開く")
        panel.directoryURL = session.rootURL.deletingLastPathComponent()
        panel.beginAttached { [weak self, weak session] response in
            guard response == .OK, let url = panel.url, let session else { return }
            self?.reselect(session, to: url)
        }
    }

    /// 選び直したフォルダにすでにセッションがあれば、そのウインドウを前面に出す。
    func reselect(_ session: WorkspaceFolderSession, to url: URL) {
        guard !session.isEnded else { return }
        let key = Self.key(for: url)
        if let other = sessions[key], other !== session {
            other.showFront(activates: true)
            return
        }
        sessions = sessions.filter { $0.value !== session }
        session.store.setRoot(url)
        do { try library.record(url) } catch { session.store.reportError(error.localizedDescription) }
        session.rootDidChange(to: session.store.rootURL ?? WorkspaceFolderLibrary.normalized(url))
        sessions[key] = session
        membershipDidChange()
    }

    // MARK: - Opening documents

    /// ほかの書類を開く操作の唯一の経路。フォルダのウインドウから、そのフォルダの中の書類を開くと
    /// 同じウインドウのタブにする。それ以外は従来どおり単独の書類として開く。
    func openDocument(at url: URL, from session: WorkspaceFolderSession?) async throws {
        if let session, !session.isEnded, session.contains(documentAt: url) {
            try await openDocument(at: url, in: session, activates: true)
        } else {
            let document = try await dependencies.openDocument(url)
            if document.windowControllers.isEmpty { document.makeWindowControllers() }
            document.showWindows()
        }
    }

    func openDocument(at url: URL, in session: WorkspaceFolderSession, activates: Bool) async throws {
        let document = try await dependencies.openDocument(url)
        if document.windowControllers.isEmpty { document.makeWindowControllers() }
        guard !session.isEnded, let window = document.windowControllers.first?.window else {
            document.showWindows()
            return
        }
        session.attach(window, activates: activates)
    }

    // MARK: - Lookup

    func session(for window: NSWindow?) -> WorkspaceFolderSession? {
        guard let window else { return nil }
        return sessions.values.first { $0.contains(window) || $0.homeWindow === window }
    }

    /// The session that has a window showing the document. Follows renames and moves because it
    /// reads the documents' current URLs.
    func session(containingDocumentAt url: URL?) -> WorkspaceFolderSession? {
        guard let url else { return nil }
        let key = Self.key(for: url)
        return sessions.values.first { session in
            session.memberWindows.contains { window in
                (window.windowController?.document as? NSDocument)?.fileURL.map(Self.key(for:)) == key
            }
        }
    }

    /// A standalone document can use an open folder's index. Prefer its own folder, then
    /// the most specific containing root when a parent and a child folder are both open.
    func wikiLinkFolder(for source: URL?, owner: WorkspaceFolderSession?) -> WorkspaceFolderSession? {
        guard let source else { return nil }
        if let owner, !owner.isEnded, owner.contains(documentAt: source) { return owner }
        return sessions.values.filter { $0.contains(documentAt: source) }
            .max { $0.rootURL.pathComponents.count < $1.rootURL.pathComponents.count }
    }

    func store(for window: NSWindow?) -> WorkspaceStore {
        session(for: window)?.store ?? standaloneStore
    }

    func store(forDocumentAt url: URL?) -> WorkspaceStore {
        session(containingDocumentAt: url)?.store ?? standaloneStore
    }

    // MARK: - Session callbacks

    func membershipDidChange() { membershipRevision &+= 1 }

    func sessionDidEnd(_ session: WorkspaceFolderSession) {
        sessions = sessions.filter { $0.value !== session }
        membershipDidChange()
    }

    /// Removes the window from every session except `session`. A session left without
    /// documents returns to its home window where the window was.
    func detach(_ window: NSWindow, joining session: WorkspaceFolderSession) {
        for other in sessions.values where other !== session && other.contains(window) {
            other.removeMember(window, returnsHomeAt: window.frame)
        }
    }

    /// A document window that ends up in a folder's tab group belongs to that folder: the tab
    /// bar's "+" button creates an untitled document there, and the user can drag a tab in.
    /// The last document of a folder is recorded when its window becomes main.
    @objc private func windowDidBecomeMain(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        followTabGroup(of: window)
        // The tab bar's "+" button makes the new document's window main before AppKit adds it to
        // the group, so look again once the current event has been handled.
        Task { @MainActor [weak self, weak window] in
            guard let self, let window else { return }
            followTabGroup(of: window)
        }
    }

    private func followTabGroup(of window: NSWindow) {
        guard let document = window.windowController?.document as? NSDocument else { return }
        let current = session(for: window)
        let neighbours = (window.tabbedWindows ?? []).filter { $0 !== window }
        let groupSessions = neighbours.compactMap { neighbour in
            sessions.values.first { $0.contains(neighbour) }
        }
        if let target = groupSessions.first,
           !groupSessions.contains(where: { $0 === current }) {
            target.adopt(window)
        }
        if let session = self.session(for: window), let url = document.fileURL,
           session.contains(documentAt: url) {
            library.setLastDocument(url, for: session.rootURL)
        }
    }

    /// The red button closes every tab of a group, while ⌘W and a tab's own close button close
    /// one tab. Hit-test the event's own window: for an unselected tab it is the selected one.
    /// A programmatic close carries an unrelated event, so both the type and the location count.
    static func isRedCloseButton(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseUp, let window = event.window,
              let button = window.standardWindowButton(.closeButton),
              let superview = button.superview else { return false }
        return superview.convert(button.frame, to: nil).contains(event.locationInWindow)
    }

    /// 最近使ったフォルダのメニュー項目名。同じ名前のフォルダは、区別できるまで親フォルダの名前を加える。
    static func menuTitles(forPaths paths: [String]) -> [String] {
        let components = paths.map { URL(fileURLWithPath: $0).pathComponents.filter { $0 != "/" } }
        func title(_ index: Int, depth: Int) -> String {
            let parts = components[index]
            guard let name = parts.last else { return paths[index] }
            guard depth > 0 else { return name }
            let parents = parts.dropLast().suffix(depth)
            return name + " — " + parents.joined(separator: "/")
        }
        var depths = Array(repeating: 0, count: paths.count)
        while true {
            let titles = paths.indices.map { title($0, depth: depths[$0]) }
            var grew = false
            for index in paths.indices where titles.filter({ $0 == titles[index] }).count > 1 {
                if depths[index] < components[index].count - 1 {
                    depths[index] += 1
                    grew = true
                }
            }
            if !grew { return titles }
        }
    }
}

private final class WeakWindow {
    weak var window: NSWindow?
    /// The identifier the window had before it joined the folder. A window that leaves the folder
    /// but stays open gets it back, so it no longer groups with the folder's windows.
    let originalTabbingIdentifier: String

    init(_ window: NSWindow, originalTabbingIdentifier: String) {
        self.window = window
        self.originalTabbingIdentifier = originalTabbingIdentifier
    }
}

/// 開いているフォルダ1つ分のウインドウ群。書類のないときの「ホーム」ウインドウと、フォルダの書類を
/// 表示するタブのウインドウを持つ。書類ウインドウは弱参照で持ち、閉じたウインドウを生かさない。
/// 閉じた書類ウインドウを保持すると、同じファイルを開き直したときにツールバーの識別子が重なる。
@MainActor
final class WorkspaceFolderSession: NSObject {
    private(set) var rootURL: URL
    let store: WorkspaceStore
    private(set) weak var coordinator: WorkspaceWindowCoordinator?
    let homeWindow: NSWindow
    /// 自動のタブ化と「すべてのウインドウを結合」で、同じフォルダのウインドウだけがまとまるようにする。
    let tabbingIdentifier = "mktown-folder-" + UUID().uuidString
    private(set) var isEnded = false
    /// フォルダを開いてから最初のウインドウを表示し終えるまで。CLI はこれを待って応答する。
    private(set) var openingTask: Task<Void, Never>?
    private var members: [WeakWindow] = []
    private var isClosingFolder = false
    private var endHandlers: [() -> Void] = []
    /// The confirmation AppKit is showing for `closeFolder()`. It keeps itself alive until AppKit
    /// answers; the session only needs it to stop waiting when the folder ends first.
    private weak var pendingConfirmation: CloseConfirmation?
    private static var cascadePoint = NSPoint.zero
    /// Wide enough for a document window with the file sidebar shown (about 1030 points on
    /// macOS 27), so the first document takes the home window's frame without widening it.
    static let homeContentSize = NSSize(width: 1080, height: 640)

    init(rootURL: URL, store: WorkspaceStore, coordinator: WorkspaceWindowCoordinator) {
        self.rootURL = rootURL
        self.store = store
        self.coordinator = coordinator
        homeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.homeContentSize.width,
                                                  height: Self.homeContentSize.height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        super.init()
        homeWindow.isReleasedWhenClosed = false
        // A folder is reopened from the recent folders, not from window restoration.
        homeWindow.isRestorable = false
        homeWindow.tabbingMode = .disallowed
        homeWindow.contentViewController = coordinator.dependencies.makeHomeContent(self)
        homeWindow.setContentSize(Self.homeContentSize)
        homeWindow.center()
        Self.cascadePoint = homeWindow.cascadeTopLeft(from: Self.cascadePoint)
        updateTitles()
        NotificationCenter.default.addObserver(self, selector: #selector(homeWindowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: homeWindow)
    }

    var displayName: String { FileManager.default.displayName(atPath: rootURL.path) }

    var memberWindows: [NSWindow] { members.compactMap(\.window) }

    func contains(_ window: NSWindow) -> Bool { members.contains { $0.window === window } }

    func contains(documentAt url: URL) -> Bool {
        let document = WorkspaceFolderLibrary.normalized(url).pathComponents
        let root = rootURL.pathComponents
        return document.count > root.count && document.starts(with: root)
    }

    /// The window to bring forward: the selected tab of the front member, or the home window.
    var frontWindow: NSWindow? {
        if let anchor = tabAnchor(excluding: nil) { return anchor }
        return isEnded ? nil : homeWindow
    }

    /// Opens the folder's last document when it still exists, and the home window otherwise.
    func begin(lastDocument: URL?, activates: Bool) {
        openingTask = Task { [weak self] in
            guard let self else { return }
            if let lastDocument, let coordinator, !isEnded {
                do {
                    try await coordinator.openDocument(at: lastDocument, in: self, activates: activates)
                    if !memberWindows.isEmpty { return }
                } catch {
                    // The document cannot be read any more; the tree lets the user choose another.
                }
            }
            if !isEnded, memberWindows.isEmpty { showHome(frame: nil, activates: activates) }
        }
    }

    /// Runs `handler` once when the session ends, or now if it already has.
    func onEnd(_ handler: @escaping () -> Void) {
        if isEnded { handler() } else { endHandlers.append(handler) }
    }

    func showFront(activates: Bool) {
        guard !isEnded, let window = frontWindow else { return }
        if activates {
            window.makeKeyAndOrderFront(nil)
        } else if !window.isVisible {
            window.orderBack(nil)
        }
    }

    // MARK: - Members

    /// Shows a document window as a tab of this folder. The first document takes the home
    /// window's place; later ones join the front tab group and are selected.
    func attach(_ window: NSWindow, activates: Bool) {
        guard !isEnded else { return }
        if !contains(window) {
            coordinator?.detach(window, joining: self)
            let homeFrame = homeWindow.isVisible ? homeWindow.frame : nil
            if let anchor = tabAnchor(excluding: window) {
                if !(anchor.tabbedWindows ?? []).contains(where: { $0 === window }) {
                    anchor.addTabbedWindow(window, ordered: .above)
                }
            } else {
                // The window may still be a tab of the folder it leaves: `detach` only drops the
                // membership. Left in that group, the window would follow the group back to the
                // other folder the next time it becomes main.
                if window.tabbedWindows != nil { window.tabGroup?.removeWindow(window) }
                if let homeFrame { window.setFrame(homeFrame, display: false) }
            }
            register(window)
        }
        if activates {
            window.tabGroup?.selectedWindow = window
            window.makeKeyAndOrderFront(nil)
        } else if (window.tabbedWindows?.count ?? 0) < 2, !window.isVisible {
            // A background request must not take the key window. An unselected tab is
            // never visible, so only a window outside any group is ordered in.
            window.orderBack(nil)
        }
        if homeWindow.isVisible { homeWindow.orderOut(nil) }
    }

    /// Makes a window that is already in this folder's tab group a member, without moving it.
    func adopt(_ window: NSWindow) {
        guard !isEnded, !contains(window) else { return }
        coordinator?.detach(window, joining: self)
        register(window)
        if homeWindow.isVisible { homeWindow.orderOut(nil) }
    }

    private func register(_ window: NSWindow) {
        members.removeAll { $0.window == nil }
        // Read before the identifier changes, so the window's own one is kept.
        members.append(WeakWindow(window, originalTabbingIdentifier: window.tabbingIdentifier))
        window.tabbingIdentifier = tabbingIdentifier
        window.subtitle = displayName
        NotificationCenter.default.addObserver(self, selector: #selector(memberWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        coordinator?.membershipDidChange()
    }

    /// Drops a member that moved to another folder. When it was the last one, the home window
    /// takes its place.
    func removeMember(_ window: NSWindow, returnsHomeAt frame: NSRect?) {
        // Restores the window's own identifier first, so the folder it joins saves that one
        // rather than this folder's.
        drop(window)
        if !isEnded, memberWindows.isEmpty { showHome(frame: frame, activates: false) }
    }

    /// Lets go of a member that stays open. It no longer groups or titles itself as this folder.
    private func drop(_ window: NSWindow) {
        let original = members.first { $0.window === window }?.originalTabbingIdentifier
        unregister(window)
        if let original { window.tabbingIdentifier = original }
        window.subtitle = ""
    }

    private func unregister(_ window: NSWindow) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        members.removeAll { $0.window == nil || $0.window === window }
        coordinator?.membershipDidChange()
    }

    @objc private func memberWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // AppKit may adjust the frame after the window closes; the home window replaces it here.
        let frame = window.frame
        let closesGroup = coordinator?.dependencies.isClosingFromRedButton() ?? false
        unregister(window)
        guard !isEnded, memberWindows.isEmpty else { return }
        if isClosingFolder || closesGroup {
            end()
        } else {
            showHome(frame: frame, activates: true)
        }
    }

    @objc private func homeWindowWillClose(_ notification: Notification) {
        end(closingHomeWindow: false)
    }

    private func showHome(frame: NSRect?, activates: Bool) {
        guard !isEnded else { return }
        if let frame { homeWindow.setFrame(frame, display: false) }
        if activates { homeWindow.makeKeyAndOrderFront(nil) } else { homeWindow.orderBack(nil) }
    }

    /// The selected tab of the member window nearest the front.
    private func tabAnchor(excluding window: NSWindow?) -> NSWindow? {
        let candidates = memberWindows.filter { $0 !== window }
        guard let fallback = candidates.first else { return nil }
        let front = NSApplication.shared.orderedWindows.first { ordered in candidates.contains { $0 === ordered } } ?? fallback
        return front.tabGroup?.selectedWindow ?? front
    }

    // MARK: - Root

    func rootDidChange(to url: URL) {
        let previous = rootURL
        rootURL = url
        updateTitles()
        // Choosing the same folder again only restarts its access; its members stay as they are.
        if WorkspaceWindowCoordinator.key(for: previous) != WorkspaceWindowCoordinator.key(for: url) {
            releaseDocumentsOutsideRoot()
        }
    }

    /// Lets go of the documents the new root no longer contains. Left as members, they kept the
    /// new folder's name and closed with it. They stay open and are not moved to another folder
    /// that contains them. Untitled documents and windows without a document stay: they have no
    /// place outside the folder.
    private func releaseDocumentsOutsideRoot() {
        guard !isEnded else { return }
        let leaving = memberWindows.filter { window in
            guard let url = (window.windowController?.document as? NSDocument)?.fileURL else { return false }
            return !contains(documentAt: url)
        }
        guard !leaving.isEmpty else { return }
        let frontFrame = tabAnchor(excluding: nil)?.frame
        for window in leaving { drop(window) }

        var handled: [NSWindow] = []
        for window in leaving where !handled.contains(where: { $0 === window }) {
            let tabs = window.tabbedWindows ?? [window]
            let leavingTabs = tabs.filter { tab in leaving.contains { $0 === tab } }
            handled += leavingTabs
            // A group that leaves as a whole keeps its tabs and frame.
            guard leavingTabs.count < tabs.count, let first = leavingTabs.first else { continue }
            // Left in the folder's group, the windows would join the folder again when they become
            // main. They move one step aside so the folder's tabs stay where they are.
            let selected = first.tabGroup?.selectedWindow
            // An unselected tab's own frame may differ from the one its group shows.
            let frame = (selected ?? first).frame
            first.tabGroup?.removeWindow(first)
            Self.cascade(first, from: frame)
            var previous = first
            for next in leavingTabs.dropFirst() {
                previous.addTabbedWindow(next, ordered: .above)
                previous = next
            }
            if let selected, leavingTabs.contains(where: { $0 === selected }) {
                first.tabGroup?.selectedWindow = selected
            }
        }

        if memberWindows.isEmpty {
            // One step aside, so the home window does not hide the documents that stayed open.
            if let frontFrame { Self.cascade(homeWindow, from: frontFrame) }
            homeWindow.makeKeyAndOrderFront(nil)
        } else {
            showFront(activates: true)
        }
    }

    /// Places `window` one cascade step below and to the right of `frame`.
    private static func cascade(_ window: NSWindow, from frame: NSRect) {
        window.setFrame(frame, display: false)
        let topLeft = NSPoint(x: frame.minX, y: frame.maxY)
        window.cascadeTopLeft(from: window.cascadeTopLeft(from: topLeft))
    }

    private func updateTitles() {
        homeWindow.title = displayName
        homeWindow.representedURL = rootURL
        for window in memberWindows { window.subtitle = displayName }
    }

    // MARK: - Ending

    /// Closes the folder's documents after the standard save confirmation. Every document that
    /// needs one is asked first, and nothing closes until all of them agree: cancelling any of
    /// them leaves the folder exactly as it was. A document that joins the folder or is edited
    /// while another one is asked is asked too, even if it agreed earlier and saved; one that
    /// agreed to discard its changes is not asked again.
    ///
    /// Only one close runs at a time. A call made while another is still asking returns `false`
    /// at once and changes nothing; the running one decides. Returns `true` when the folder has
    /// ended, including when it ended some other way while a confirmation was up.
    @discardableResult
    func closeFolder() async -> Bool {
        guard !isEnded else { return true }
        guard !isClosingFolder else { return false }
        isClosingFolder = true
        defer { isClosingFolder = false }
        // Ask until no member needs it. While a confirmation is up the user can edit any document
        // and documents can join the folder, so the members are read again after every answer.
        // A document that agreed but still has changes agreed to discard them and is not asked
        // again.
        var discarded: [NSDocument] = []
        while let (window, document) = nextDocumentToConfirm(excluding: discarded) {
            if document.isDocumentEdited {
                // Show the document whose confirmation sheet appears.
                window.tabGroup?.selectedWindow = window
                window.makeKeyAndOrderFront(nil)
            }
            let canClose = await canClose(document)
            // The red button or the home window may have ended the folder while the sheet was up.
            if isEnded { return true }
            guard canClose else { return false }
            if Self.needsCloseConfirmation(document) { discarded.append(document) }
        }
        // No suspension from the check above to here: every member is unchanged or discarded.
        for window in memberWindows where contains(window) {
            if let document = window.windowController?.document as? NSDocument {
                document.close()
            } else {
                window.close()
            }
        }
        end()
        return true
    }

    /// The first member document that has changes and has not agreed to discard them.
    private func nextDocumentToConfirm(excluding discarded: [NSDocument]) -> (NSWindow, NSDocument)? {
        for window in memberWindows {
            guard let document = window.windowController?.document as? NSDocument,
                  Self.needsCloseConfirmation(document),
                  !discarded.contains(where: { $0 === document }) else { continue }
            return (window, document)
        }
        return nil
    }

    /// A document without changes is never asked. Asking one anyway gave no answer while another
    /// window showed an autocorrection suggestion, until the user clicked or typed (macOS 27.0.1),
    /// so closing the folder from the menu seemed to stop.
    private static func needsCloseConfirmation(_ document: NSDocument) -> Bool {
        document.isDocumentEdited || document.hasUnautosavedChanges
    }

    private func canClose(_ document: NSDocument) async -> Bool {
        await withCheckedContinuation { continuation in
            let confirmation = CloseConfirmation(continuation)
            pendingConfirmation = confirmation
            document.canClose(withDelegate: confirmation,
                              shouldClose: #selector(CloseConfirmation.document(_:shouldClose:contextInfo:)),
                              contextInfo: nil)
        }
    }

    /// フォルダの寿命を終える。監視とアクセス権を手放し、ホームウインドウを閉じ、待っている CLI に知らせる。
    func end() { end(closingHomeWindow: true) }

    private func end(closingHomeWindow: Bool) {
        guard !isEnded else { return }
        isEnded = true
        openingTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        members.removeAll()
        store.close()
        // A close waiting for an answer finishes now; the answer, when it comes, is ignored.
        pendingConfirmation?.abandon()
        // A sheet left on the closed home window would stay on screen for a folder that no longer
        // exists, such as the new document sheet when the folder is closed from the menu.
        if let sheet = homeWindow.attachedSheet { homeWindow.endSheet(sheet, returnCode: .cancel) }
        if closingHomeWindow { homeWindow.close() }
        // The hosted view refers to this session; release it once the window has finished closing.
        let window = homeWindow
        Task { @MainActor in window.contentViewController = nil }
        coordinator?.sessionDidEnd(self)
        let handlers = endHandlers
        endHandlers = []
        handlers.forEach { $0() }
    }
}

/// Receives `NSDocument.canClose(withDelegate:shouldClose:contextInfo:)`'s answer. AppKit does
/// not retain the delegate, so each confirmation keeps itself alive until its own answer arrives;
/// no other owner can release it while AppKit still has to call it.
@MainActor
private final class CloseConfirmation: NSObject {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var retainedUntilAnswered: CloseConfirmation?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
        super.init()
        retainedUntilAnswered = self
    }

    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        finish(shouldClose)
        retainedUntilAnswered = nil
    }

    /// Lets the waiting close go on without the answer. AppKit's later answer is then ignored.
    func abandon() { finish(false) }

    private func finish(_ shouldClose: Bool) {
        continuation?.resume(returning: shouldClose)
        continuation = nil
    }
}

private struct WorkspaceWindowCoordinatorKey: EnvironmentKey {
    static let defaultValue: WorkspaceWindowCoordinator? = nil
}

private struct WorkspaceFolderSessionKey: EnvironmentKey {
    static let defaultValue: WorkspaceFolderSession? = nil
}

extension EnvironmentValues {
    /// アプリのウインドウの組。テストで単独に表示したビューでは `nil` になる。
    var workspaceWindowCoordinator: WorkspaceWindowCoordinator? {
        get { self[WorkspaceWindowCoordinatorKey.self] }
        set { self[WorkspaceWindowCoordinatorKey.self] = newValue }
    }

    /// ビューのウインドウが属するフォルダ。単独のウインドウでは `nil`。
    var workspaceFolderSession: WorkspaceFolderSession? {
        get { self[WorkspaceFolderSessionKey.self] }
        set { self[WorkspaceFolderSessionKey.self] = newValue }
    }
}

extension WorkspaceWindowCoordinator {
    /// Opens and shows a document without a coordinator, for views hosted on their own.
    static func openStandaloneDocument(at url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if document != nil { continuation.resume() }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }
}
