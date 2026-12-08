import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

/// フォルダごとのウインドウの組と、その寿命・タブ・最近使ったフォルダ・CLI の待機（Issue #157）。
/// 書類は `NSDocument` と `NSWindowController(window:)` で代用し、AppKit の書類管理を通さない。
@MainActor
final class WorkspaceWindowCoordinatorTests: XCTestCase {
    /// Records what the coordinator asked AppKit to do.
    final class Harness {
        var documents: [String: NSDocument] = [:]
        var opened: [URL] = []
        var activations = 0
        var closesFromRedButton = false
        var windows: [NSWindow] = []
        var makeDocument: (@MainActor () -> NSDocument)?
    }

    /// Answers `canClose` at once without a dialog and records whether its window was the
    /// selected tab when it was asked.
    final class CloseRecordingDocument: NSDocument {
        var shownWhenAsked: [Bool] = []
        /// The answer to `canClose`: `false` is the user cancelling the confirmation.
        var allowsClose = true

        override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                               contextInfo: UnsafeMutableRawPointer?) {
            let window = windowControllers.first?.window
            shownWhenAsked.append(window != nil && window?.tabGroup?.selectedWindow === window)
            guard let shouldCloseSelector else { return }
            typealias Answer = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            let target = delegate as AnyObject
            unsafeBitCast(target.method(for: shouldCloseSelector), to: Answer.self)(
                target, shouldCloseSelector, self, allowsClose, contextInfo)
        }
    }

    /// Holds `canClose` until the test answers. Like AppKit, it does not retain the delegate.
    final class DeferredCloseDocument: NSDocument {
        private(set) var askCount = 0
        /// Agreeing then stands for Save: the changes are gone. Otherwise for Don't Save.
        var clearsChangesWhenAgreeing = false
        private weak var delegate: AnyObject?
        private var selector: Selector?

        override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                               contextInfo: UnsafeMutableRawPointer?) {
            askCount += 1
            self.delegate = delegate as AnyObject
            selector = shouldCloseSelector
        }

        /// Answers the latest question. Returns `false` when its delegate no longer exists.
        @discardableResult
        func answer(_ shouldClose: Bool) -> Bool {
            guard let delegate, let selector else { return false }
            self.delegate = nil
            self.selector = nil
            if shouldClose, clearsChangesWhenAgreeing { updateChangeCount(.changeCleared) }
            typealias Answer = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            unsafeBitCast(delegate.method(for: selector), to: Answer.self)(delegate, selector, self, shouldClose, nil)
            return true
        }
    }

    private lazy var base: URL = {
        let base = URL(fileURLWithPath: "/private/tmp/workspace-coordinator-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }()

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "mktown-workspace-coordinator-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func folder(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func dependencies(_ harness: Harness,
                             homeContent: (@MainActor (WorkspaceFolderSession) -> NSViewController)? = nil)
        -> WorkspaceWindowCoordinator.Dependencies {
        WorkspaceWindowCoordinator.Dependencies(
            openDocument: { url in
                let key = WorkspaceWindowCoordinator.key(for: url)
                harness.opened.append(url)
                // A closed document has no window controllers; it is opened again as a new one.
                if let document = harness.documents[key], !document.windowControllers.isEmpty { return document }
                guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileReadNoSuchFile) }
                let document = harness.makeDocument?() ?? NSDocument()
                document.fileURL = url
                let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400),
                                      styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                      backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                document.addWindowController(NSWindowController(window: window))
                harness.documents[key] = document
                harness.windows.append(window)
                return document
            },
            activate: { harness.activations += 1 },
            makeHomeContent: homeContent ?? { _ in NSHostingController(rootView: Color.clear.frame(width: 300, height: 200)) },
            isClosingFromRedButton: { harness.closesFromRedButton })
    }

    private func makeCoordinator(_ harness: Harness, defaults: UserDefaults? = nil) throws -> WorkspaceWindowCoordinator {
        let coordinator = WorkspaceWindowCoordinator(defaults: try defaults ?? makeDefaults(),
                                                     dependencies: Self.dependencies(harness))
        addTeardownBlock { @MainActor in
            for session in coordinator.openSessions { session.end() }
            for window in harness.windows { window.close() }
        }
        return coordinator
    }

    private func window(of url: URL, in harness: Harness) throws -> NSWindow {
        try XCTUnwrap(harness.documents[WorkspaceWindowCoordinator.key(for: url)]?.windowControllers.first?.window)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(3)) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: - Sessions

    func testWikiLinkOpensIndexedNoteInFolderAndStandaloneWindows() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("Wiki")
        let original = Data("詳しくは [[ MyNote ]] を参照".utf8)
        let source = root.appendingPathComponent("Index.md")
        try original.write(to: source)
        let target = try write("# Note", to: root.appendingPathComponent("Mynote.md"))
        let standalone = try PreviewWikiLinkDestination.resolve("MyNote", from: source, workspaceIndex: nil, root: nil)
        try await coordinator.openDocument(at: standalone.fileURL, from: nil)
        let standaloneWindow = try window(of: target, in: harness)
        XCTAssertNil(coordinator.session(for: standaloneWindow))

        let session = coordinator.openFolder(at: root)
        try await waitUntil { session.store.documentURLs.count == 2 }
        let workspace = try XCTUnwrap(coordinator.wikiLinkFolder(for: source, owner: nil))
        XCTAssertTrue(workspace === session)
        let indexed = try PreviewWikiLinkDestination.resolve("MyNote", from: source,
            workspaceIndex: workspace.store.documentIndex, root: workspace.rootURL)
        try await coordinator.openDocument(at: indexed.fileURL, from: session)
        XCTAssertTrue(try window(of: target, in: harness) === standaloneWindow)
        XCTAssertTrue(coordinator.session(for: standaloneWindow) === session)
        let note = try MarkdownDocument(data: Data(contentsOf: source))
        XCTAssertEqual(try note.encodedData(), original)
    }

    func testOpeningTheSameFolderAgainReusesItsSessionAndWindow() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("notes")
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)

        let first = coordinator.openFolder(at: root)
        await first.openingTask?.value
        XCTAssertTrue(first.homeWindow.isVisible, "a folder without a last document shows its home window")
        XCTAssertEqual(first.homeWindow.title, "notes")
        XCTAssertEqual(coordinator.openFolder(at: root), first)
        XCTAssertEqual(coordinator.openFolder(at: link), first, "a symbolic link reaches the same folder")
        XCTAssertEqual(coordinator.openFolder(at: root.appendingPathComponent("../notes")), first)
        XCTAssertEqual(coordinator.openSessions.count, 1)
        XCTAssertEqual(harness.activations, 4, "each request brings the folder forward")
    }

    func testTwoFoldersKeepSeparateFilesAndEndingOneLeavesTheOtherMonitoring() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let first = try folder("first"), second = try folder("second")
        _ = try write("a", to: first.appendingPathComponent("a.md"))
        _ = try write("b", to: second.appendingPathComponent("b.md"))
        let a = coordinator.openFolder(at: first), b = coordinator.openFolder(at: second)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.store.openDocumentRegistry === b.store.openDocumentRegistry)
        XCTAssertTrue(a.store.openDocumentRegistry === coordinator.standaloneStore.openDocumentRegistry)
        try await waitUntil { !a.store.nodes.isEmpty && !b.store.nodes.isEmpty }
        XCTAssertEqual(a.store.nodes.map(\.name), ["a.md"])
        XCTAssertEqual(b.store.nodes.map(\.name), ["b.md"])
        XCTAssertNotEqual(a.homeWindow, b.homeWindow)

        b.homeWindow.close()
        XCTAssertTrue(b.isEnded, "closing a folder's home window ends the folder")
        XCTAssertTrue(b.store.isClosed)
        XCTAssertNil(coordinator.session(for: b.homeWindow))
        XCTAssertEqual(coordinator.openSessions, [a])
        _ = try write("new", to: first.appendingPathComponent("new.md"))
        try await waitUntil({ a.store.nodes.count == 2 }, timeout: .seconds(6))
        XCTAssertEqual(a.store.nodes.map(\.name), ["a.md", "new.md"], "the other folder keeps monitoring")
        XCTAssertFalse(a.store.isClosed)
    }

    func testOpeningAFolderWritesNothingIntoIt() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let empty = try folder("empty")
        let session = coordinator.openFolder(at: empty)
        await session.openingTask?.value
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: empty.path), [])
        XCTAssertFalse(session.store.isRootUnavailable, "an empty folder is not an unreadable one")
        XCTAssertTrue(session.homeWindow.isVisible)
    }

    // MARK: - Documents

    func testDocumentsOfTheFolderBecomeTabsAndOthersStayStandalone() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("book")
        let chapter1 = try write("# 1", to: root.appendingPathComponent("chapter1.md"))
        let chapter2 = try write("# 2", to: root.appendingPathComponent("part/chapter2.md"))
        let outside = try write("# x", to: base.appendingPathComponent("outside.md"))
        let session = coordinator.openFolder(at: root)
        await session.openingTask?.value
        let homeFrame = session.homeWindow.frame

        try await coordinator.openDocument(at: chapter1, from: session)
        let first = try window(of: chapter1, in: harness)
        XCTAssertTrue(session.contains(first))
        XCTAssertEqual(first.tabbingIdentifier, session.tabbingIdentifier)
        XCTAssertEqual(first.subtitle, "book")
        XCTAssertEqual(first.frame, homeFrame, "the first document takes the home window's place")
        XCTAssertFalse(session.homeWindow.isVisible)
        XCTAssertTrue(coordinator.store(for: first) === session.store)
        XCTAssertTrue(coordinator.store(forDocumentAt: chapter1) === session.store)

        try await coordinator.openDocument(at: chapter2, from: session)
        let second = try window(of: chapter2, in: harness)
        XCTAssertTrue(session.contains(second))
        XCTAssertTrue(first.tabbedWindows?.contains(second) == true, "a second document joins the first one's tabs")

        try await coordinator.openDocument(at: outside, from: session)
        let standalone = try window(of: outside, in: harness)
        XCTAssertFalse(session.contains(standalone))
        XCTAssertNil(coordinator.session(for: standalone))
        XCTAssertTrue(coordinator.store(for: standalone) === coordinator.standaloneStore)
        XCTAssertTrue(standalone.isVisible)
        XCTAssertFalse(first.tabbedWindows?.contains(standalone) == true)

        // Opening a document that is already a tab selects it instead of adding another.
        try await coordinator.openDocument(at: chapter1, from: session)
        XCTAssertEqual(session.memberWindows.count, 2)
    }

    func testDocumentFromAnotherFolderMovesAndLeavesItsHomeWindow() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let parent = try folder("parent")
        let child = parent.appendingPathComponent("child")
        let note = try write("# note", to: child.appendingPathComponent("note.md"))
        let outer = coordinator.openFolder(at: parent), inner = coordinator.openFolder(at: child)
        await outer.openingTask?.value
        await inner.openingTask?.value

        try await coordinator.openDocument(at: note, from: outer)
        let window = try window(of: note, in: harness)
        XCTAssertTrue(outer.contains(window))
        XCTAssertFalse(outer.homeWindow.isVisible)
        let frame = window.frame

        try await coordinator.openDocument(at: note, from: inner)
        XCTAssertTrue(inner.contains(window))
        XCTAssertFalse(outer.contains(window))
        XCTAssertEqual(window.tabbingIdentifier, inner.tabbingIdentifier)
        XCTAssertTrue(outer.homeWindow.isVisible, "the folder left without documents returns to its home window")
        XCTAssertEqual(outer.homeWindow.frame, frame)
        XCTAssertFalse(outer.isEnded)
    }

    /// A folder `outer` with y.md and sub/x.md open as tabs of one window, and its subfolder.
    private func overlappingFolders(_ harness: Harness, _ coordinator: WorkspaceWindowCoordinator, name: String)
        async throws -> (outer: WorkspaceFolderSession, sub: URL, x: URL, y: NSWindow, xWindow: NSWindow) {
        let root = try folder(name)
        let sub = root.appendingPathComponent("sub")
        let y = try write("# y", to: root.appendingPathComponent("y.md"))
        let x = try write("# x", to: sub.appendingPathComponent("x.md"))
        let outer = coordinator.openFolder(at: root)
        await outer.openingTask?.value
        try await coordinator.openDocument(at: y, from: outer)
        try await coordinator.openDocument(at: x, from: outer)
        let yWindow = try window(of: y, in: harness), xWindow = try window(of: x, in: harness)
        yWindow.tabGroup?.selectedWindow = yWindow
        XCTAssertTrue(yWindow.tabbedWindows?.contains(xWindow) == true, "x and y start as tabs of one window")
        return (outer, sub, x, yWindow, xWindow)
    }

    /// Simulates the window becoming main, which makes a window follow the folder of its tab group.
    private func becomeMain(_ window: NSWindow) async throws {
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
        try await Task.sleep(for: .milliseconds(200))
    }

    /// A tab of another folder's window that becomes the first document of an overlapping folder
    /// leaves that tab group. Before, only the membership moved, the window stayed a tab of the
    /// other folder and went back to it when it became main (Codex review on PR #159).
    func testFirstDocumentTakenFromAnotherFoldersTabsLeavesItsTabGroup() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let (outer, sub, x, y, xWindow) = try await overlappingFolders(harness, coordinator, name: "tabs-to-first")
        let yFrame = y.frame
        let inner = coordinator.openFolder(at: sub)
        await inner.openingTask?.value
        XCTAssertTrue(inner.homeWindow.isVisible)

        try await coordinator.openDocument(at: x, from: inner)
        XCTAssertTrue(inner.contains(xWindow))
        XCTAssertFalse(outer.contains(xWindow))
        XCTAssertFalse(y.tabbedWindows?.contains(xWindow) == true, "x left the other folder's tabs")
        XCTAssertFalse(xWindow.tabbedWindows?.contains(y) == true)
        XCTAssertTrue(xWindow.isVisible)
        XCTAssertFalse(inner.homeWindow.isVisible)
        XCTAssertTrue(outer.contains(y))
        XCTAssertEqual(y.frame, yFrame, "the tabs left behind do not move")

        try await becomeMain(xWindow)
        XCTAssertTrue(inner.contains(xWindow), "the window does not follow its old tab group back")
        XCTAssertFalse(outer.contains(xWindow))
        try await becomeMain(y)
        XCTAssertTrue(outer.contains(y))
        XCTAssertFalse(outer.contains(xWindow))
    }

    /// The same when the folder's home window is not shown: a folder opened with its last
    /// document takes that document as its first one before showing the home window.
    func testLastDocumentTakenFromAnotherFoldersTabsLeavesItsTabGroup() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let (outer, sub, x, y, xWindow) = try await overlappingFolders(harness, coordinator, name: "tabs-to-last")
        try coordinator.library.record(sub)
        coordinator.library.setLastDocument(x, for: sub)
        XCTAssertNotNil(coordinator.library.lastDocumentURL(for: sub))

        let inner = coordinator.openFolder(at: sub)
        await inner.openingTask?.value
        XCTAssertTrue(inner.contains(xWindow))
        XCTAssertFalse(outer.contains(xWindow))
        XCTAssertFalse(y.tabbedWindows?.contains(xWindow) == true)
        XCTAssertTrue(xWindow.isVisible)
        XCTAssertFalse(inner.homeWindow.isVisible)

        try await becomeMain(xWindow)
        XCTAssertTrue(inner.contains(xWindow))
        XCTAssertFalse(outer.contains(xWindow))
    }

    /// A tab of another folder's window that joins a folder with documents moves to that
    /// folder's tab group and leaves the other one.
    func testDocumentTakenFromAnotherFoldersTabsJoinsTheFolderTabs() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let (outer, sub, x, y, xWindow) = try await overlappingFolders(harness, coordinator, name: "tabs-to-tabs")
        let w = try write("# w", to: sub.appendingPathComponent("w.md"))
        let inner = coordinator.openFolder(at: sub)
        await inner.openingTask?.value
        try await coordinator.openDocument(at: w, from: inner)
        let wWindow = try window(of: w, in: harness)

        try await coordinator.openDocument(at: x, from: inner)
        XCTAssertTrue(inner.contains(xWindow))
        XCTAssertFalse(outer.contains(xWindow))
        XCTAssertTrue(wWindow.tabbedWindows?.contains(xWindow) == true, "x joins the folder's tabs")
        XCTAssertFalse(y.tabbedWindows?.contains(xWindow) == true)
        XCTAssertTrue(xWindow.tabGroup?.selectedWindow === xWindow)

        try await becomeMain(xWindow)
        XCTAssertTrue(inner.contains(xWindow))
        XCTAssertTrue(outer.contains(y))
    }

    func testWindowJoiningAFolderTabGroupIsAdopted() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("adopt")
        let inside = try write("# in", to: root.appendingPathComponent("in.md"))
        let other = try write("# other", to: base.appendingPathComponent("other.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: inside, from: session)
        try await coordinator.openDocument(at: other, from: nil)
        let member = try window(of: inside, in: harness), dragged = try window(of: other, in: harness)
        XCTAssertFalse(session.contains(dragged))

        member.addTabbedWindow(dragged, ordered: .above)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: dragged)
        XCTAssertTrue(session.contains(dragged), "a tab dragged into a folder's window belongs to that folder")
        XCTAssertEqual(dragged.tabbingIdentifier, session.tabbingIdentifier)
        XCTAssertTrue(coordinator.store(for: dragged) === session.store)
    }

    /// The tab bar's "+" button makes the new document's window main before AppKit adds it to the
    /// group. Such a tab joined the folder only when it became main again (found in the app on
    /// 2026-12-08).
    func testTabThatBecomesMainBeforeJoiningTheGroupIsAdopted() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("plus")
        let inside = try write("# in", to: root.appendingPathComponent("in.md"))
        let other = try write("# new", to: base.appendingPathComponent("new.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: inside, from: session)
        try await coordinator.openDocument(at: other, from: nil)
        let member = try window(of: inside, in: harness), added = try window(of: other, in: harness)

        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: added)
        member.addTabbedWindow(added, ordered: .above)
        XCTAssertFalse(session.contains(added), "the window was outside the group when it became main")
        try await waitUntil { session.contains(added) }
        XCTAssertTrue(session.contains(added), "the window is adopted once it has joined the group")
        XCTAssertTrue(coordinator.store(for: added) === session.store)
    }

    /// Reports the store a view receives from `WorkspaceWindowResolver`.
    private final class ResolvedStore {
        var store: WorkspaceStore?
    }

    private struct StoreProbe: View {
        @EnvironmentObject private var store: WorkspaceStore
        let resolved: ResolvedStore

        var body: some View {
            Color.clear
                .frame(width: 200, height: 100)
                .onChange(of: ObjectIdentifier(store), initial: true) { resolved.store = store }
        }
    }

    /// A closed document window must be released. The resolver once kept its window in the view
    /// graph that the window itself owns, and reopening the same file then crashed in NSToolbar,
    /// whose identifier derives from the document's URL (found in the app on 2026-12-08).
    func testFolderResolverDoesNotKeepAClosedWindowAlive() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let session = coordinator.openFolder(at: try folder("release"))
        await session.openingTask?.value
        let resolved = ResolvedStore()
        weak var released: NSWindow?
        do {
            let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            session.attach(window, activates: false)
            window.contentView = NSHostingView(rootView: StoreProbe(resolved: resolved)
                .modifier(WorkspaceWindowResolver(coordinator: coordinator, fileURL: nil))
                .environmentObject(coordinator.standaloneStore))
            try await waitUntil { resolved.store === session.store }
            XCTAssertTrue(resolved.store === session.store, "the resolver found the folder through its window")
            released = window
            window.close()
        }
        try await waitUntil { released == nil }
        XCTAssertNil(released, "the closed window outlives its document")
    }

    // MARK: - Closing

    func testClosingTheLastDocumentReturnsToTheHomeWindowAtItsFrame() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("home")
        let note = try write("# note", to: root.appendingPathComponent("note.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: note, from: session)
        let window = try window(of: note, in: harness)
        // Inside the visible area of any screen: AppKit moves a window that sticks out when it is
        // ordered in, and the CI runner's screen is 1024×768.
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1024, height: 737)
        let frame = NSRect(x: visible.minX + 40, y: visible.minY + 40,
                           width: min(820, visible.width - 120), height: min(560, visible.height - 120)).integral
        XCTAssertNotEqual(frame, session.homeWindow.frame, "the home window must move to the document's place")
        window.setFrame(frame, display: false)

        window.close()
        XCTAssertFalse(session.contains(window))
        XCTAssertTrue(session.homeWindow.isVisible)
        XCTAssertEqual(session.homeWindow.frame, frame)
        XCTAssertFalse(session.isEnded)
        XCTAssertFalse(session.store.isClosed)
        XCTAssertEqual(coordinator.openSessions, [session])
    }

    func testRedCloseButtonClosingTheTabGroupEndsTheFolder() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("red")
        let a = try write("a", to: root.appendingPathComponent("a.md"))
        let b = try write("b", to: root.appendingPathComponent("b.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: a, from: session)
        try await coordinator.openDocument(at: b, from: session)
        var ended = 0
        session.onEnd { ended += 1 }

        harness.closesFromRedButton = true
        try window(of: a, in: harness).close()
        XCTAssertFalse(session.isEnded, "the session waits for the group's last tab")
        try window(of: b, in: harness).close()
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(session.store.isClosed)
        XCTAssertFalse(session.homeWindow.isVisible)
        XCTAssertEqual(ended, 1)
        XCTAssertTrue(coordinator.openSessions.isEmpty)
    }

    func testCloseFolderClosesItsDocumentsAndEndsTheSession() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("close")
        let a = try write("a", to: root.appendingPathComponent("a.md"))
        let b = try write("b", to: root.appendingPathComponent("b.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: a, from: session)
        try await coordinator.openDocument(at: b, from: session)
        let windows = session.memberWindows

        let closed = await session.closeFolder()
        XCTAssertTrue(closed)
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(session.store.isClosed)
        XCTAssertTrue(windows.allSatisfy { !$0.isVisible })
        XCTAssertTrue(windows.allSatisfy { ($0.windowController?.document) == nil })
        XCTAssertFalse(session.homeWindow.isVisible, "closing the folder does not show its home window")
        XCTAssertTrue(coordinator.openSessions.isEmpty)
    }

    /// A document without changes is closed without asking it. Asking gave no answer while another
    /// window showed an autocorrection suggestion, so closing the folder stopped until the user
    /// clicked or typed (found in the app on 2026-12-08). An edited one is shown, then asked.
    func testCloseFolderAsksOnlyEditedDocumentsAndShowsThemFirst() async throws {
        let harness = Harness()
        var documents: [CloseRecordingDocument] = []
        harness.makeDocument = {
            let document = CloseRecordingDocument()
            documents.append(document)
            return document
        }
        let coordinator = try makeCoordinator(harness)
        let root = try folder("ask-edited")
        let a = try write("a", to: root.appendingPathComponent("a.md"))
        let b = try write("b", to: root.appendingPathComponent("b.md"))
        let c = try write("c", to: root.appendingPathComponent("c.md"))
        let session = coordinator.openFolder(at: root)
        for url in [a, b, c] { try await coordinator.openDocument(at: url, from: session) }
        documents[1].updateChangeCount(.changeDone)
        let edited = try window(of: b, in: harness)
        XCTAssertFalse(edited.tabGroup?.selectedWindow === edited, "the edited document is an unselected tab")

        let closed = await session.closeFolder()
        XCTAssertTrue(closed)
        XCTAssertTrue(session.isEnded)
        XCTAssertEqual(documents.map(\.shownWhenAsked), [[], [true], []])
    }

    /// Every confirmation comes before any document closes, so cancelling one leaves the folder
    /// exactly as it was. Closing one by one left the documents before the cancelled one closed.
    func testCancellingAnyConfirmationClosesNothingAndAgreeingClosesEverything() async throws {
        let harness = Harness()
        var documents: [CloseRecordingDocument] = []
        harness.makeDocument = {
            let document = CloseRecordingDocument()
            documents.append(document)
            return document
        }
        let coordinator = try makeCoordinator(harness)
        let root = try folder("cancel-close")
        let urls = try ["a", "b", "c"].map { try write($0, to: root.appendingPathComponent("\($0).md")) }
        let session = coordinator.openFolder(at: root)
        for url in urls { try await coordinator.openDocument(at: url, from: session) }
        for document in documents { document.updateChangeCount(.changeDone) }
        documents[1].allowsClose = false
        let windows = try urls.map { try window(of: $0, in: harness) }

        let cancelled = await session.closeFolder()
        XCTAssertFalse(cancelled)
        XCTAssertEqual(documents.map(\.shownWhenAsked.count), [1, 1, 0], "asking stops at the cancelled one")
        XCTAssertFalse(session.isEnded)
        XCTAssertFalse(session.store.isClosed)
        XCTAssertTrue(coordinator.openSessions.contains { $0 === session })
        XCTAssertTrue(documents.allSatisfy { !$0.windowControllers.isEmpty }, "no document was closed")
        XCTAssertTrue(windows.allSatisfy { session.contains($0) })
        XCTAssertFalse(session.homeWindow.isVisible)

        documents[1].allowsClose = true
        let closed = await session.closeFolder()
        XCTAssertTrue(closed)
        XCTAssertEqual(documents.map(\.shownWhenAsked.count), [2, 2, 1])
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(session.store.isClosed)
        XCTAssertTrue(documents.allSatisfy { $0.windowControllers.isEmpty })
        XCTAssertTrue(windows.allSatisfy { !$0.isVisible })
        XCTAssertTrue(coordinator.openSessions.isEmpty)
    }

    /// A second Close Folder while the first one's confirmation is up does nothing. Before, it
    /// asked the document again and released the first delegate, which AppKit does not retain, so
    /// the first close never finished (Codex review on PR #159).
    func testCloseFolderWhileAConfirmationIsUpAsksOnceAndCanBeRetriedAfterCancelling() async throws {
        let harness = Harness()
        var documents: [DeferredCloseDocument] = []
        harness.makeDocument = {
            let document = DeferredCloseDocument()
            documents.append(document)
            return document
        }
        let coordinator = try makeCoordinator(harness)
        let root = try folder("overlapping-close")
        let url = try write("a", to: root.appendingPathComponent("a.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: url, from: session)
        let document = try XCTUnwrap(documents.first)
        document.updateChangeCount(.changeDone)
        var ended = 0
        session.onEnd { ended += 1 }

        var firstResult: Bool?
        Task { firstResult = await session.closeFolder() }
        try await waitUntil { document.askCount == 1 }
        // Not awaited directly: before the fix, the second call waited for an answer of its own.
        var secondResult: Bool?
        Task { secondResult = await session.closeFolder() }
        try await waitUntil { secondResult != nil || document.askCount > 1 }
        XCTAssertEqual(secondResult, false, "a close already in progress decides")
        XCTAssertEqual(document.askCount, 1)

        XCTAssertTrue(document.answer(false), "the first confirmation is still alive")
        try await waitUntil { firstResult != nil }
        XCTAssertEqual(firstResult, false)
        XCTAssertFalse(session.isEnded)
        XCTAssertFalse(document.windowControllers.isEmpty)

        var retryResult: Bool?
        Task { retryResult = await session.closeFolder() }
        try await waitUntil { document.askCount == 2 }
        XCTAssertEqual(document.askCount, 2, "a close after cancelling asks again")
        XCTAssertTrue(document.answer(true))
        try await waitUntil { retryResult != nil }
        XCTAssertEqual(retryResult, true)
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(document.windowControllers.isEmpty)
        XCTAssertEqual(ended, 1)
    }

    /// A folder of `DeferredCloseDocument`s opened in the given order, as tabs of one window.
    private func deferredFolder(_ name: String, documents names: [String]) async throws
        -> (WorkspaceWindowCoordinator, WorkspaceFolderSession, [String: DeferredCloseDocument], Harness) {
        let harness = Harness()
        harness.makeDocument = { DeferredCloseDocument() }
        let coordinator = try makeCoordinator(harness)
        let root = try folder(name)
        let session = coordinator.openFolder(at: root)
        var documents: [String: DeferredCloseDocument] = [:]
        for name in names {
            let url = try write(name, to: root.appendingPathComponent("\(name).md"))
            try await coordinator.openDocument(at: url, from: session)
            documents[name] = try XCTUnwrap(harness.documents[WorkspaceWindowCoordinator.key(for: url)]
                as? DeferredCloseDocument)
        }
        return (coordinator, session, documents, harness)
    }

    /// An edited document that joins the folder while another one is asked is asked too, and
    /// cancelling it closes nothing. Before, the documents were closed from a list read after the
    /// confirmations, so it closed without a question (Codex review on PR #159).
    func testDocumentJoiningWhileAnotherIsAskedIsAskedToo() async throws {
        let (coordinator, session, documents, _) = try await deferredFolder("join-during-close", documents: ["a"])
        let a = try XCTUnwrap(documents["a"])
        a.clearsChangesWhenAgreeing = true
        a.updateChangeCount(.changeDone)

        var result: Bool?
        Task { result = await session.closeFolder() }
        try await waitUntil { a.askCount == 1 }
        let url = try write("b", to: session.rootURL.appendingPathComponent("b.md"))
        try await coordinator.openDocument(at: url, from: session)
        let b = try XCTUnwrap(session.memberWindows.compactMap { $0.windowController?.document as? DeferredCloseDocument }
            .first { $0 !== a })
        b.updateChangeCount(.changeDone)

        XCTAssertTrue(a.answer(true))
        try await waitUntil { b.askCount == 1 || result != nil }
        XCTAssertEqual(b.askCount, 1, "the document that joined is asked")
        XCTAssertNil(result)
        XCTAssertTrue(b.answer(false))
        try await waitUntil { result != nil }
        XCTAssertEqual(result, false)
        XCTAssertFalse(session.isEnded)
        XCTAssertFalse(a.windowControllers.isEmpty, "cancelling closes nothing")
        XCTAssertFalse(b.windowControllers.isEmpty)

        var retry: Bool?
        Task { retry = await session.closeFolder() }
        try await waitUntil { b.askCount == 2 || retry != nil }
        XCTAssertEqual(a.askCount, 1, "the saved document has nothing to confirm")
        XCTAssertTrue(b.answer(true))
        try await waitUntil { retry != nil }
        XCTAssertEqual(retry, true)
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(a.windowControllers.isEmpty && b.windowControllers.isEmpty)
    }

    /// A document that had nothing to confirm when it was passed is asked if it is edited while
    /// another one is asked.
    func testUnchangedDocumentEditedWhileAnotherIsAskedIsAskedToo() async throws {
        let (_, session, documents, _) = try await deferredFolder("edit-during-close", documents: ["b", "a"])
        let a = try XCTUnwrap(documents["a"]), b = try XCTUnwrap(documents["b"])
        a.clearsChangesWhenAgreeing = true
        b.clearsChangesWhenAgreeing = true
        a.updateChangeCount(.changeDone)

        var result: Bool?
        Task { result = await session.closeFolder() }
        try await waitUntil { a.askCount == 1 }
        XCTAssertEqual(b.askCount, 0, "b comes first and had no changes")
        b.updateChangeCount(.changeDone)
        XCTAssertTrue(a.answer(true))
        try await waitUntil { b.askCount == 1 || result != nil }
        XCTAssertEqual(b.askCount, 1, "the document edited meanwhile is asked")
        XCTAssertTrue(b.answer(true))
        try await waitUntil { result != nil }
        XCTAssertEqual(result, true)
        XCTAssertTrue(session.isEnded)
    }

    /// A document that saved when it agreed is asked again if it is edited while another one is
    /// asked; closing it would lose the new changes.
    func testDocumentEditedAgainAfterSavingIsAskedAgain() async throws {
        let (_, session, documents, _) = try await deferredFolder("save-then-edit", documents: ["a", "b"])
        let a = try XCTUnwrap(documents["a"]), b = try XCTUnwrap(documents["b"])
        for document in [a, b] {
            document.clearsChangesWhenAgreeing = true
            document.updateChangeCount(.changeDone)
        }

        var result: Bool?
        Task { result = await session.closeFolder() }
        try await waitUntil { a.askCount == 1 }
        XCTAssertTrue(a.answer(true))
        try await waitUntil { b.askCount == 1 }
        a.updateChangeCount(.changeDone)
        XCTAssertTrue(b.answer(true))
        try await waitUntil { a.askCount == 2 || result != nil }
        XCTAssertEqual(a.askCount, 2, "the new changes are confirmed")
        XCTAssertNil(result)
        XCTAssertTrue(a.answer(true))
        try await waitUntil { result != nil }
        XCTAssertEqual(result, true)
        XCTAssertEqual(b.askCount, 1)
        XCTAssertTrue(session.isEnded)
    }

    /// A document that agreed to close with its changes (Don't Save) is asked once, even though
    /// it still has changes, and the folder closes.
    func testDocumentThatAgreedToDiscardItsChangesIsAskedOnce() async throws {
        let (_, session, documents, _) = try await deferredFolder("discard", documents: ["a"])
        let a = try XCTUnwrap(documents["a"])
        a.updateChangeCount(.changeDone)

        var result: Bool?
        Task { result = await session.closeFolder() }
        try await waitUntil { a.askCount == 1 }
        XCTAssertTrue(a.answer(true))
        try await waitUntil { result != nil }
        XCTAssertEqual(result, true)
        XCTAssertEqual(a.askCount, 1)
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(a.windowControllers.isEmpty)
    }

    /// The folder ending another way while a confirmation is up finishes the waiting close at
    /// once; the answer that comes later is ignored.
    func testEndingTheFolderWhileAConfirmationIsUpFinishesTheWaitingClose() async throws {
        let harness = Harness()
        var documents: [DeferredCloseDocument] = []
        harness.makeDocument = {
            let document = DeferredCloseDocument()
            documents.append(document)
            return document
        }
        let coordinator = try makeCoordinator(harness)
        let root = try folder("end-during-close")
        let url = try write("a", to: root.appendingPathComponent("a.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: url, from: session)
        let document = try XCTUnwrap(documents.first)
        document.updateChangeCount(.changeDone)
        var ended = 0
        session.onEnd { ended += 1 }

        var result: Bool?
        Task { result = await session.closeFolder() }
        try await waitUntil { document.askCount == 1 }
        session.end()
        try await waitUntil { result != nil }
        XCTAssertEqual(result, true, "the close finishes without the answer")
        XCTAssertTrue(document.answer(true), "the confirmation outlives the close it served")
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(document.askCount, 1)
    }

    func testClosingTheFolderEndsASheetLeftOnItsHomeWindow() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let session = coordinator.openFolder(at: try folder("sheet"))
        await session.openingTask?.value
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        var ended: NSApplication.ModalResponse?
        session.homeWindow.beginSheet(sheet) { ended = $0 }
        try await waitUntil { session.homeWindow.attachedSheet === sheet }
        XCTAssertTrue(session.homeWindow.attachedSheet === sheet)

        coordinator.closeFolder(session)
        try await waitUntil { session.isEnded && ended != nil }
        XCTAssertTrue(session.isEnded)
        XCTAssertEqual(ended, .cancel)
        XCTAssertNil(session.homeWindow.attachedSheet)
        XCTAssertFalse(sheet.isVisible)
        XCTAssertFalse(session.homeWindow.isVisible)
    }

    /// ⌥⌘O while the panel is up brings that panel forward instead of opening a second one.
    func testChoosingAFolderWhileItsPanelIsUpOpensNoSecondPanel() throws {
        let harness = Harness()
        var presented: [(NSOpenPanel, (NSApplication.ModalResponse) -> Void)] = []
        var dependencies = Self.dependencies(harness)
        dependencies.presentFolderPanel = { panel, completion in presented.append((panel, completion)) }
        let coordinator = WorkspaceWindowCoordinator(defaults: try makeDefaults(), dependencies: dependencies)

        coordinator.chooseFolder()
        coordinator.chooseFolder()
        XCTAssertEqual(presented.count, 1)

        presented[0].1(.cancel)
        coordinator.chooseFolder()
        XCTAssertEqual(presented.count, 2, "a new panel opens once the previous one has answered")
        XCTAssertFalse(presented[0].0 === presented[1].0)
        presented[1].1(.cancel)
        XCTAssertTrue(coordinator.openSessions.isEmpty)
    }

    // MARK: - Reopening

    func testLastDocumentIsReopenedAndADeletedOneFallsBackToTheHomeWindow() async throws {
        let harness = Harness()
        let defaults = try makeDefaults()
        let coordinator = try makeCoordinator(harness, defaults: defaults)
        let root = try folder("last")
        let note = try write("# note", to: root.appendingPathComponent("drafts/note.md"))
        let session = coordinator.openFolder(at: root)
        try await coordinator.openDocument(at: note, from: session)
        let window = try window(of: note, in: harness)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
        XCTAssertEqual(coordinator.library.entries.first?.lastDocument, "drafts/note.md")
        await session.closeFolder()

        harness.opened = []
        let reopened = coordinator.openFolder(at: root)
        XCTAssertNotEqual(reopened, session)
        await reopened.openingTask?.value
        XCTAssertEqual(harness.opened.map { WorkspaceWindowCoordinator.key(for: $0) },
                       [WorkspaceWindowCoordinator.key(for: note)])
        XCTAssertEqual(reopened.memberWindows.count, 1)
        XCTAssertFalse(reopened.homeWindow.isVisible)
        await reopened.closeFolder()

        try FileManager.default.removeItem(at: note)
        let again = coordinator.openFolder(at: root)
        await again.openingTask?.value
        XCTAssertTrue(again.memberWindows.isEmpty)
        XCTAssertTrue(again.homeWindow.isVisible, "a deleted last document leaves the tree to choose from")
    }

    func testRecentFoldersFollowTheOrderOfOpening() throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let a = try folder("a"), b = try folder("b")
        coordinator.openFolder(at: a)
        coordinator.openFolder(at: b)
        coordinator.openFolder(at: a)
        XCTAssertEqual(coordinator.library.entries.map(\.path),
                       [WorkspaceWindowCoordinator.key(for: a), WorkspaceWindowCoordinator.key(for: b)])
    }

    func testReselectingAFolderRekeysTheSession() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let old = try folder("old"), new = try folder("new"), other = try folder("other")
        _ = try write("n", to: new.appendingPathComponent("n.md"))
        let session = coordinator.openFolder(at: old)
        let otherSession = coordinator.openFolder(at: other)

        coordinator.reselect(session, to: new)
        XCTAssertEqual(session.rootURL.path, WorkspaceWindowCoordinator.key(for: new))
        XCTAssertEqual(session.store.rootURL?.path, WorkspaceWindowCoordinator.key(for: new))
        XCTAssertEqual(session.homeWindow.title, "new")
        XCTAssertEqual(coordinator.openFolder(at: new), session)
        XCTAssertEqual(coordinator.openSessions.count, 2)
        XCTAssertNotEqual(coordinator.openFolder(at: old), session, "the old folder is no longer this session")
        try await waitUntil { !session.store.nodes.isEmpty }
        XCTAssertEqual(session.store.nodes.map(\.name), ["n.md"])

        // Choosing a folder that has its own window brings that one forward instead.
        coordinator.reselect(session, to: other)
        XCTAssertEqual(session.store.rootURL?.path, WorkspaceWindowCoordinator.key(for: new))
        XCTAssertFalse(otherSession.isEnded)
    }

    /// Choosing another folder lets go of the documents outside it. They stay open on their own,
    /// with their tabs and frames, and the folder shows its home window beside them. Before, they
    /// stayed members under the new folder's name, and closing the folder closed them too.
    func testReselectingAFolderReleasesDocumentsOutsideTheNewRoot() async throws {
        let harness = Harness()
        harness.makeDocument = { CloseRecordingDocument() }
        let coordinator = try makeCoordinator(harness)
        let container = try folder("released")
        let old = container.appendingPathComponent("old")
        let a = try write("# a", to: old.appendingPathComponent("a.md"))
        let b = try write("# b", to: old.appendingPathComponent("b.md"))
        let new = try folder("released-new")
        _ = try write("n", to: new.appendingPathComponent("n.md"))
        let session = coordinator.openFolder(at: old)
        await session.openingTask?.value
        // A folder that contains the documents: they must not move there either.
        let enclosing = coordinator.openFolder(at: container)
        await enclosing.openingTask?.value
        // Opened before they join the folder, to read the windows' own tab identifiers.
        _ = try await coordinator.dependencies.openDocument(a)
        _ = try await coordinator.dependencies.openDocument(b)
        let aWindow = try window(of: a, in: harness), bWindow = try window(of: b, in: harness)
        let aIdentifier = aWindow.tabbingIdentifier, bIdentifier = bWindow.tabbingIdentifier
        try await coordinator.openDocument(at: a, from: session)
        try await coordinator.openDocument(at: b, from: session)
        let aDocument = try XCTUnwrap(aWindow.windowController?.document as? CloseRecordingDocument)
        let bDocument = try XCTUnwrap(bWindow.windowController?.document as? CloseRecordingDocument)
        bDocument.updateChangeCount(.changeDone)
        XCTAssertTrue(aWindow.tabbedWindows?.contains(bWindow) == true, "a and b start as tabs of one window")
        XCTAssertEqual(aWindow.tabbingIdentifier, session.tabbingIdentifier)
        let aFrame = aWindow.frame, bFrame = bWindow.frame

        coordinator.reselect(session, to: new)
        for window in [aWindow, bWindow] {
            XCTAssertFalse(session.contains(window), "a document outside the new folder leaves it")
            XCTAssertNil(coordinator.session(for: window))
            XCTAssertTrue(coordinator.store(for: window) === coordinator.standaloneStore)
            XCTAssertEqual(window.subtitle, "", "the released window no longer shows the folder's name")
            XCTAssertNotEqual(window.tabbingIdentifier, session.tabbingIdentifier)
        }
        XCTAssertNil(coordinator.session(containingDocumentAt: a), "a released document does not move to another folder")
        XCTAssertNil(coordinator.session(containingDocumentAt: b))
        XCTAssertEqual(aWindow.tabbingIdentifier, aIdentifier, "the window's own tab identifier comes back")
        XCTAssertEqual(bWindow.tabbingIdentifier, bIdentifier)
        XCTAssertTrue(aWindow.tabbedWindows?.contains(bWindow) == true, "the released tabs stay together")
        XCTAssertEqual(aWindow.frame, aFrame, "the released windows do not move")
        XCTAssertEqual(bWindow.frame, bFrame)
        XCTAssertFalse(aDocument.windowControllers.isEmpty, "the released documents stay open")
        XCTAssertFalse(bDocument.windowControllers.isEmpty)
        XCTAssertTrue(bDocument.isDocumentEdited, "the released document keeps its changes")
        XCTAssertTrue(session.homeWindow.isVisible, "the folder left without documents shows its home window")
        XCTAssertEqual(session.homeWindow.frame.size, aFrame.size)
        XCTAssertNotEqual(session.homeWindow.frame.origin, aFrame.origin,
                          "the home window does not cover the released documents")

        try await becomeMain(aWindow)
        XCTAssertFalse(session.contains(aWindow), "the released window does not come back when it becomes main")
        XCTAssertNil(coordinator.session(for: aWindow))
        XCTAssertNil(coordinator.library.lastDocumentURL(for: new))

        let closed = await session.closeFolder()
        XCTAssertTrue(closed)
        XCTAssertEqual(bDocument.shownWhenAsked, [], "closing the folder does not ask a released document")
        XCTAssertFalse(aDocument.windowControllers.isEmpty, "closing the folder leaves the released documents open")
        XCTAssertFalse(bDocument.windowControllers.isEmpty)
        XCTAssertTrue((aWindow.tabGroup?.selectedWindow ?? aWindow).isVisible)
        XCTAssertFalse(enclosing.isEnded)
    }

    /// Narrowing a folder to a subfolder keeps the tabs inside it where they are and splits the
    /// others off into a window of their own, one step aside.
    func testReselectingASubfolderSplitsOffTheTabsOutsideIt() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("narrow")
        let sub = root.appendingPathComponent("sub")
        let y = try write("# y", to: root.appendingPathComponent("y.md"))
        let z = try write("# z", to: root.appendingPathComponent("z.md"))
        let x = try write("# x", to: sub.appendingPathComponent("x.md"))
        let session = coordinator.openFolder(at: root)
        await session.openingTask?.value
        for url in [y, z, x] { try await coordinator.openDocument(at: url, from: session) }
        let yWindow = try window(of: y, in: harness), zWindow = try window(of: z, in: harness)
        let xWindow = try window(of: x, in: harness)
        XCTAssertEqual(xWindow.tabbedWindows, [yWindow, zWindow, xWindow], "y, z and x start as tabs of one window")
        zWindow.tabGroup?.selectedWindow = zWindow
        let frame = xWindow.frame

        coordinator.reselect(session, to: sub)
        XCTAssertTrue(session.contains(xWindow), "the document inside the new folder stays")
        XCTAssertEqual(xWindow.frame, frame, "the tab left in the folder does not move")
        XCTAssertEqual(xWindow.subtitle, "sub")
        XCTAssertFalse(session.homeWindow.isVisible, "a folder with documents does not show its home window")
        for window in [yWindow, zWindow] {
            XCTAssertFalse(session.contains(window), "a document outside the new folder leaves it")
            XCTAssertNil(coordinator.session(for: window))
            XCTAssertFalse(xWindow.tabbedWindows?.contains(window) == true, "it leaves the folder's tab group")
            XCTAssertEqual(window.subtitle, "")
            XCTAssertEqual(window.frame.size, frame.size)
            XCTAssertNotEqual(window.frame.origin, frame.origin, "the split-off window does not cover the folder's")
        }
        XCTAssertEqual(yWindow.tabbedWindows, [yWindow, zWindow], "the released documents stay tabs in their order")
        XCTAssertTrue(zWindow.tabGroup?.selectedWindow === zWindow, "the selected tab stays selected")

        try await becomeMain(yWindow)
        XCTAssertFalse(session.contains(yWindow), "the released window does not come back when it becomes main")
        XCTAssertFalse(session.contains(zWindow))
        XCTAssertTrue(session.contains(xWindow))
    }

    /// An untitled document has no place outside the folder, so it stays when the folder is
    /// replaced by another one.
    func testReselectingAFolderKeepsItsUntitledDocuments() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let old = try folder("untitled-old"), new = try folder("untitled-new")
        let a = try write("# a", to: old.appendingPathComponent("a.md"))
        let session = coordinator.openFolder(at: old)
        await session.openingTask?.value
        let untitled = NSDocument()
        let untitledWindow = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400),
                                      styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                      backing: .buffered, defer: true)
        untitledWindow.isReleasedWhenClosed = false
        untitled.addWindowController(NSWindowController(window: untitledWindow))
        harness.windows.append(untitledWindow)
        session.attach(untitledWindow, activates: true)
        try await coordinator.openDocument(at: a, from: session)
        let aWindow = try window(of: a, in: harness)
        XCTAssertTrue(untitledWindow.tabbedWindows?.contains(aWindow) == true)

        coordinator.reselect(session, to: new)
        XCTAssertTrue(session.contains(untitledWindow), "an untitled document stays in the folder")
        XCTAssertEqual(untitledWindow.subtitle, "untitled-new")
        XCTAssertEqual(untitledWindow.tabbingIdentifier, session.tabbingIdentifier)
        XCTAssertFalse(session.contains(aWindow))
        XCTAssertFalse(untitledWindow.tabbedWindows?.contains(aWindow) == true)
        XCTAssertFalse(session.homeWindow.isVisible)
    }

    /// Choosing the same folder again only restarts its access: a tab dragged in from outside
    /// the folder stays a member.
    func testReselectingTheSameFolderKeepsATabDraggedInFromOutside() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("same")
        let inside = try write("# in", to: root.appendingPathComponent("in.md"))
        let other = try write("# other", to: base.appendingPathComponent("dragged.md"))
        let session = coordinator.openFolder(at: root)
        await session.openingTask?.value
        try await coordinator.openDocument(at: inside, from: session)
        try await coordinator.openDocument(at: other, from: nil)
        let member = try window(of: inside, in: harness), dragged = try window(of: other, in: harness)
        member.addTabbedWindow(dragged, ordered: .above)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: dragged)
        XCTAssertTrue(session.contains(dragged))

        coordinator.reselect(session, to: root)
        XCTAssertTrue(session.contains(dragged), "reselecting the same folder releases nothing")
        XCTAssertTrue(session.contains(member))
        XCTAssertTrue(member.tabbedWindows?.contains(dragged) == true)
        XCTAssertEqual(dragged.subtitle, "same")
    }

    func testReselectingTheSameFolderRestartsAccess() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("locked")
        _ = try write("a", to: root.appendingPathComponent("a.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        let session = coordinator.openFolder(at: root)
        try await waitUntil { session.store.isRootUnavailable }
        XCTAssertEqual(session.store.rootUnavailableError?.reason, .permissionDenied)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        coordinator.reselect(session, to: root)
        try await waitUntil { !session.store.nodes.isEmpty }
        XCTAssertFalse(session.store.isRootUnavailable)
        XCTAssertEqual(coordinator.openSessions, [session])
    }

    /// Moved from WorkspaceFileIndexTests: the recent folders now own the saved bookmarks.
    func testStaleRecentFolderOpensTheMovedFolderAndRefreshesItsBookmark() async throws {
        let manager = FileManager.default
        let original = try folder("original")
        let moved = base.appendingPathComponent("moved")
        _ = try write("body", to: original.appendingPathComponent("note.md"))
        let defaults = try makeDefaults()
        let library = WorkspaceFolderLibrary(defaults: defaults)
        try library.record(original)
        let bookmark = try XCTUnwrap(library.entries.first?.bookmark)
        try manager.moveItem(at: original, to: moved)
        XCTAssertTrue(try XCTUnwrap(WorkspaceStore.restoreBookmark(bookmark)).isStale,
                      "moving the folder must make the bookmark stale")

        let harness = Harness()
        let coordinator = WorkspaceWindowCoordinator(defaults: defaults, library: library,
                                                     dependencies: Self.dependencies(harness))
        let session = coordinator.openRecent(try XCTUnwrap(library.entries.first))
        defer { session.end() }
        XCTAssertEqual(session.store.rootURL?.path, WorkspaceWindowCoordinator.key(for: moved))
        XCTAssertNil(session.store.errorMessage)
        XCTAssertEqual(library.entries.map(\.path), [WorkspaceWindowCoordinator.key(for: moved)])
        let saved = try XCTUnwrap(library.entries.first?.bookmark)
        XCTAssertNotEqual(saved, bookmark)
        let refreshed = try XCTUnwrap(WorkspaceStore.restoreBookmark(saved))
        XCTAssertFalse(refreshed.isStale)
        XCTAssertEqual(WorkspaceWindowCoordinator.key(for: refreshed.url), WorkspaceWindowCoordinator.key(for: moved))
        try await waitUntil { !session.store.nodes.isEmpty }
        XCTAssertEqual(session.store.nodes.map(\.name), ["note.md"])
    }

    /// Moved from WorkspaceFileIndexTests.
    func testRecentFolderThatWasDeletedOpensUnavailableAndKeepsItsBookmark() async throws {
        let manager = FileManager.default
        let removed = try folder("removed")
        let defaults = try makeDefaults()
        let library = WorkspaceFolderLibrary(defaults: defaults)
        try library.record(removed)
        let entry = try XCTUnwrap(library.entries.first)
        try manager.removeItem(at: removed)

        let harness = Harness()
        let coordinator = WorkspaceWindowCoordinator(defaults: defaults, library: library,
                                                     dependencies: Self.dependencies(harness))
        let session = coordinator.openRecent(entry)
        defer { session.end() }
        XCTAssertEqual(session.store.rootURL?.lastPathComponent, "removed")
        XCTAssertEqual(session.store.rootURL?.deletingLastPathComponent().resolvingSymlinksInPath().path,
                       base.resolvingSymlinksInPath().path)
        try await waitUntil { session.store.isRootUnavailable }
        XCTAssertEqual(session.store.rootUnavailableError?.reason, .missing)
        XCTAssertTrue(session.store.nodes.isEmpty)
        XCTAssertNil(session.store.errorMessage, "a missing folder is shown in the tree, not as an alert")
        XCTAssertEqual(library.entries, [entry], "the bookmark is kept so the folder can return")
        await session.openingTask?.value
        XCTAssertTrue(session.homeWindow.isVisible)

        try manager.createDirectory(at: removed, withIntermediateDirectories: true)
        _ = try write("body", to: removed.appendingPathComponent("back.md"))
        session.store.refreshIfRootUnavailable()
        try await waitUntil { !session.store.nodes.isEmpty }
        XCTAssertNil(session.store.rootUnavailableError)
        XCTAssertEqual(session.store.nodes.map(\.name), ["back.md"])
    }

    func testRecentFolderMenuTitlesTellSameNamedFoldersApart() {
        XCTAssertEqual(WorkspaceWindowCoordinator.menuTitles(forPaths: ["/a/notes", "/b/notes", "/c/draft"]),
                       ["notes — a", "notes — b", "draft"])
        XCTAssertEqual(WorkspaceWindowCoordinator.menuTitles(forPaths: ["/x/a/notes", "/y/a/notes"]),
                       ["notes — x/a", "notes — y/a"])
        XCTAssertEqual(WorkspaceWindowCoordinator.menuTitles(forPaths: []), [])
    }

    // MARK: - Terminal

    private func makeReply() throws -> (UUID, ExternalOpenReply) {
        let id = UUID()
        let directory = ExternalOpenReply.temporaryDirectory
            .appendingPathComponent("mktown-open." + id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return (id, try XCTUnwrap(ExternalOpenReply(id: id)))
    }

    private func status(of reply: ExternalOpenReply) -> String? {
        try? String(contentsOf: reply.directory.appendingPathComponent("status"), encoding: .utf8)
    }

    private func folderRequest(_ folder: URL, id: UUID, query: String = "") throws -> ExternalDocumentOpenRequest {
        var components = URLComponents()
        components.scheme = "mktowneditor"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: folder.absoluteString),
                                 URLQueryItem(name: "request", value: id.uuidString)]
        let suffix = query.isEmpty ? "" : "&" + query
        return try XCTUnwrap(ExternalDocumentOpenRequest(url: XCTUnwrap(URL(string: components.url!.absoluteString + suffix))))
    }

    func testTerminalFolderRequestSharesTheMenuSessionAndWaitsForItsEnd() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("cli")
        let note = try write("# note", to: root.appendingPathComponent("note.md"))
        let fromMenu = coordinator.openFolder(at: root)
        let (id, reply) = try makeReply()

        try folderRequest(root, id: id, query: "wait=1").open(in: NSApplication.shared, coordinator: coordinator)
        try await waitUntil { status(of: reply) != nil }
        XCTAssertEqual(status(of: reply), "opened")
        XCTAssertEqual(coordinator.openSessions, [fromMenu], "the terminal and the menu share the folder's window")
        XCTAssertTrue(harness.documents.isEmpty, "opening a folder creates no untitled document")

        try await coordinator.openDocument(at: note, from: fromMenu)
        try window(of: note, in: harness).close()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(status(of: reply), "opened", "returning to the home window does not end the wait")

        fromMenu.homeWindow.close()
        try await waitUntil { status(of: reply) == "closed" }
        XCTAssertEqual(status(of: reply), "closed")
    }

    func testBackgroundFolderRequestDoesNotActivateOrTakeTheKeyWindow() async throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("background")
        let (id, reply) = try makeReply()

        try folderRequest(root, id: id, query: "background=1").open(in: NSApplication.shared, coordinator: coordinator)
        try await waitUntil { status(of: reply) != nil }
        XCTAssertEqual(status(of: reply), "opened")
        XCTAssertEqual(harness.activations, 0)
        let session = try XCTUnwrap(coordinator.openSessions.first)
        XCTAssertFalse(session.homeWindow.isKeyWindow)

        let (secondID, secondReply) = try makeReply()
        try folderRequest(root, id: secondID, query: "background=1").open(in: NSApplication.shared, coordinator: coordinator)
        try await waitUntil { status(of: secondReply) != nil }
        XCTAssertEqual(harness.activations, 0, "an open folder is not brought forward either")
        XCTAssertEqual(coordinator.openSessions, [session])
    }

    func testFolderRequestWithoutATerminalReplyIsRejected() throws {
        let harness = Harness()
        let coordinator = try makeCoordinator(harness)
        let root = try folder("plain")
        // Only a terminal request may open a folder; a URL without a request ID is refused when
        // parsed, and a reply directory is required.
        XCTAssertNil(ExternalDocumentOpenRequest(url: try XCTUnwrap(URL(string:
            "mktowneditor://open?url=\(root.absoluteString)"))))
        XCTAssertTrue(coordinator.openSessions.isEmpty)
    }
}
