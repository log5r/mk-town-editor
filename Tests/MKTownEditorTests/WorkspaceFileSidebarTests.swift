import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

/// フォルダのファイル一覧と、書類のないフォルダのウインドウ（Issue #157）。
@MainActor
final class WorkspaceFileSidebarTests: XCTestCase {
    private lazy var base: URL = {
        let base = URL(fileURLWithPath: "/private/tmp/workspace-sidebar-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }()

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "mktown-workspace-sidebar-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func write(_ text: String, to url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(3)) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func settle(_ view: NSView, for duration: Duration = .milliseconds(300)) async throws {
        let deadline = ContinuousClock.now.advanced(by: duration)
        while ContinuousClock.now < deadline {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        view.subviews.flatMap { ([$0 as? T].compactMap { $0 }) + descendants(of: $0, as: type) }
    }

    func testExpandingAncestorsSharesTheStateThroughTheStore() throws {
        let root = base.appendingPathComponent("root")
        let note = root.appendingPathComponent("part/chapter/note.md")
        let expansion = WorkspaceTreeExpansion()
        expansion.expandAncestors(of: note, under: root)
        XCTAssertTrue(expansion.isExpanded(root.appendingPathComponent("part")))
        XCTAssertTrue(expansion.isExpanded(root.appendingPathComponent("part/chapter", isDirectory: true)),
                      "a folder URL with a trailing slash is the same folder")
        XCTAssertFalse(expansion.isExpanded(root))
        XCTAssertEqual(expansion.expandedPaths.count, 2)
        expansion.expandAncestors(of: base.appendingPathComponent("elsewhere/x.md"), under: root)
        XCTAssertEqual(expansion.expandedPaths.count, 2, "documents outside the root expand nothing")
        expansion.setExpanded(false, for: root.appendingPathComponent("part"))
        XCTAssertFalse(expansion.isExpanded(root.appendingPathComponent("part")))
    }

    func testSidebarsOfOneFolderShowTheSameExpansionAndRevealTheCurrentDocument() async throws {
        let root = base.appendingPathComponent("book")
        let note = try write("# note", to: root.appendingPathComponent("part/note.md"))
        _ = try write("# other", to: root.appendingPathComponent("other/other.md"))
        let store = WorkspaceStore(defaults: try makeDefaults())
        store.setRoot(root)
        defer { store.close() }
        try await waitUntil { store.visibleNodes.count == 2 }

        func host(_ document: URL?) -> (NSWindow, NSHostingController<AnyView>) {
            let controller = NSHostingController(rootView: AnyView(
                WorkspaceFileSidebar(currentDocumentURL: document, selection: .constant(nil),
                                     actions: .init(openNode: { _ in }, fileAction: { _ in }))
                    .environmentObject(store)
                    .frame(width: 280, height: 400)))
            let window = NSWindow(contentViewController: controller)
            addTeardownBlock { @MainActor in window.close() }
            return (window, controller)
        }
        let (_, first) = host(note)
        try await settle(first.view)
        XCTAssertTrue(store.treeExpansion.isExpanded(root.appendingPathComponent("part")),
                      "showing a document expands its folders")
        XCTAssertFalse(store.treeExpansion.isExpanded(root.appendingPathComponent("other")))

        let (_, second) = host(nil)
        try await settle(second.view)
        let firstOutline = try XCTUnwrap(descendants(of: first.view, as: NSOutlineView.self).first)
        let secondOutline = try XCTUnwrap(descendants(of: second.view, as: NSOutlineView.self).first)
        XCTAssertEqual(firstOutline.numberOfRows, 3, "other, part and part/note.md")
        XCTAssertEqual(secondOutline.numberOfRows, 3, "another tab of the folder shows the same expansion")

        store.treeExpansion.setExpanded(true, for: root.appendingPathComponent("other"))
        try await settle(first.view)
        try await settle(second.view)
        XCTAssertEqual(firstOutline.numberOfRows, 4)
        XCTAssertEqual(secondOutline.numberOfRows, 4)
    }

    func testExpandingLargeFolderOnlyBuildsLabelsForVisibleItems() async throws {
        let folder = base.appendingPathComponent("notes", isDirectory: true)
        let count = 10_000
        let children = (0..<count).map { index in
            let name = "note-\(index).md"
            return WorkspaceNode(url: folder.appendingPathComponent(name, isDirectory: false),
                                 name: name, children: nil)
        }
        let nodes = [WorkspaceNode(url: folder, name: "notes", children: children)]
        let expansion = WorkspaceTreeExpansion()
        var settings = WorkspaceViewSettings()
        settings.togglePin(children[0].url, root: base)
        var labelsChecked = 0
        let controller = NSHostingController(rootView:
            WorkspaceFileOutline(tree: WorkspaceOutlineTree(nodes), expansion: expansion, selection: .constant(nil),
                                 pinnedPaths: settings.pinnedPaths, isPinned: { node in
                                     labelsChecked += 1
                                     return settings.isPinned(node.url, root: self.base)
                                 }, togglePin: { _ in }, open: { _ in }, fileAction: { _ in })
            .frame(width: 280, height: 400))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await settle(controller.view)
        let outline = try XCTUnwrap(descendants(of: controller.view, as: NSOutlineView.self).first)
        XCTAssertEqual(outline.numberOfRows, 1)
        labelsChecked = 0
        let start = ContinuousClock.now
        expansion.setExpanded(true, for: folder)
        try await waitUntil {
            controller.view.layoutSubtreeIfNeeded()
            return outline.numberOfRows == count + 1
        }
        print("Sidebar expansion (\(count) files): \(start.duration(to: .now)), \(labelsChecked) labels")
        XCTAssertEqual(outline.numberOfRows, count + 1)
        let lastItem = try XCTUnwrap(outline.item(atRow: count) as? WorkspaceOutlineTree.Item)
        XCTAssertEqual(lastItem.node.id, children.last?.id)
        XCTAssertGreaterThan(labelsChecked, 0)
        XCTAssertLessThan(labelsChecked, count / 10, "expansion should only prepare labels near the viewport")

        expansion.setExpanded(false, for: folder)
        try await waitUntil { outline.numberOfRows == 1 }
        XCTAssertEqual(outline.numberOfRows, 1)
        expansion.setExpanded(true, for: folder)
        try await waitUntil { outline.numberOfRows == count + 1 }
        XCTAssertTrue(outline.item(atRow: count) as? WorkspaceOutlineTree.Item === lastItem,
                      "reopening an indexed folder must reuse its child items")
    }

    func testReloadingFilteredTreeRestoresNestedExpansionAndSelectionByPath() async throws {
        let root = base.appendingPathComponent("filter")
        let note = try write("# one", to: root.appendingPathComponent("part/chapter/one.md"))
        _ = try write("", to: root.appendingPathComponent("part/chapter/two.png"))
        let hidden = root.appendingPathComponent("part/filtered", isDirectory: true)
        let sibling = root.appendingPathComponent("part-two", isDirectory: true)
        _ = try write("", to: hidden.appendingPathComponent("hidden.md"))
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let store = WorkspaceStore(defaults: try makeDefaults())
        store.setRoot(root)
        defer { store.close() }
        try await waitUntil { !store.visibleNodes.isEmpty }

        let selection = note.deletingLastPathComponent().appendingPathComponent("./one.md")
        let controller = NSHostingController(rootView:
            WorkspaceFileSidebar(currentDocumentURL: note, selection: .constant(selection),
                                 actions: .init(openNode: { _ in }, fileAction: { _ in }))
                .environmentObject(store).frame(width: 280, height: 400))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        try await settle(controller.view)
        let outline = try XCTUnwrap(descendants(of: controller.view, as: NSOutlineView.self).first)
        XCTAssertEqual(outline.numberOfRows, 6)
        func selectedName() -> String? {
            (outline.item(atRow: outline.selectedRow) as? WorkspaceOutlineTree.Item)?.node.name
        }
        XCTAssertEqual(selectedName(), "one.md")
        store.setFileFilter(.attachments)
        try await waitUntil { outline.numberOfRows == 3 }
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, -1)

        // Refresh the index while the parent is closed. Reopening it should also
        // restore the remembered child folder, now with the refreshed contents.
        let parent = try XCTUnwrap(outline.item(atRow: 0))
        outline.collapseItem(parent, collapseChildren: false)
        try await waitUntil { outline.numberOfRows == 1 }
        let chapter = root.appendingPathComponent("part/chapter", isDirectory: true)
        XCTAssertTrue(store.treeExpansion.isExpanded(chapter), "closing the parent preserves nested disclosure")
        XCTAssertFalse(store.treeExpansion.isExpanded(root.appendingPathComponent("part")))
        let previousTree = store.visibleTree
        store.setFileFilter(.all)
        try await waitUntil { store.visibleTree !== previousTree }
        try await settle(controller.view)
        XCTAssertEqual(outline.numberOfRows, 2)
        outline.expandItem(outline.item(atRow: 0))
        XCTAssertTrue(store.treeExpansion.isExpanded(root.appendingPathComponent("part")))
        XCTAssertTrue(store.treeExpansion.isExpanded(chapter))
        try await waitUntil {
            controller.view.layoutSubtreeIfNeeded()
            return outline.numberOfRows == 6
        }
        XCTAssertEqual(outline.numberOfRows, 6)
        XCTAssertEqual(selectedName(), "one.md")

        // Filtered-out folders can have remembered paths but no item to notify AppKit.
        store.treeExpansion.setExpanded(true, for: hidden)
        store.treeExpansion.setExpanded(true, for: sibling)
        store.setFileFilter(.attachments)
        try await waitUntil { outline.numberOfRows == 3 }
        XCTAssertEqual(outline.numberOfRows, 3)
        outline.collapseItem(outline.item(atRow: 0), collapseChildren: true)
        XCTAssertFalse(store.treeExpansion.isExpanded(chapter))
        XCTAssertFalse(store.treeExpansion.isExpanded(hidden))
        XCTAssertTrue(store.treeExpansion.isExpanded(sibling))
    }

    func testRefreshingAnExpandedFolderKeepsItsScrollPosition() async throws {
        let root = base.appendingPathComponent("scroll")
        let folder = root.appendingPathComponent("notes")
        let note = try write("", to: folder.appendingPathComponent("note.md"))
        for number in 0..<100 {
            _ = try write("", to: folder.appendingPathComponent("image-\(number).png"))
        }
        let store = WorkspaceStore(defaults: try makeDefaults())
        store.setRoot(root)
        defer { store.close() }
        try await waitUntil { store.visibleNodes.first?.children?.count == 101 }
        let controller = NSHostingController(rootView:
            WorkspaceFileSidebar(currentDocumentURL: note, selection: .constant(nil),
                                 actions: .init(openNode: { _ in }, fileAction: { _ in }))
                .environmentObject(store).frame(width: 280, height: 400))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await settle(controller.view)
        let outline = try XCTUnwrap(descendants(of: controller.view, as: NSOutlineView.self).first)
        for (index, filter) in [WorkspaceViewSettings.FileFilter.all, .attachments].enumerated() {
            store.setFileFilter(filter)
            let expectedSelection = filter == .all
            try await waitUntil { (outline.selectedRow >= 0) == expectedSelection }
            XCTAssertEqual(outline.selectedRow >= 0, expectedSelection)
            outline.scrollRowToVisible(90)
            let origin = outline.visibleRect.minY
            XCTAssertGreaterThan(origin, 0)
            let expectedRows = outline.numberOfRows + 1
            _ = try write("", to: folder.appendingPathComponent("image-new-\(index).png"))
            store.refresh(force: true)
            try await waitUntil { outline.numberOfRows == expectedRows }
            XCTAssertEqual(outline.numberOfRows, expectedRows)
            XCTAssertEqual(outline.visibleRect.minY, origin, accuracy: 1)
        }
    }

    func testPinningWithoutReorderingUpdatesTheDisplayedCell() async throws {
        let root = base.appendingPathComponent("pins")
        let note = try write("", to: root.appendingPathComponent("note.md"))
        let store = WorkspaceStore(defaults: try makeDefaults())
        store.setRoot(root)
        defer { store.close() }
        try await waitUntil { store.visibleNodes.count == 1 }
        let tree = store.visibleTree
        let controller = NSHostingController(rootView:
            WorkspaceFileSidebar(currentDocumentURL: nil, selection: .constant(nil),
                                 actions: .init(openNode: { _ in }, fileAction: { _ in }))
                .environmentObject(store).frame(width: 280, height: 400))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await settle(controller.view)
        let outline = try XCTUnwrap(descendants(of: controller.view, as: NSOutlineView.self).first)
        func pinLabel() -> String? {
            outline.view(atColumn: 0, row: 0, makeIfNecessary: true)?.accessibilityValue() as? String
        }
        XCTAssertNil(pinLabel())
        store.togglePin(note)
        try await waitUntil { pinLabel() == String(localized: "ピン留め") }
        XCTAssertEqual(pinLabel(), String(localized: "ピン留め"))
        XCTAssertTrue(store.visibleTree === tree)
    }

    func testCollapsingWithTheKeyboardUpdatesTheSharedExpansion() async throws {
        let root = base.appendingPathComponent("keys")
        _ = try write("# note", to: root.appendingPathComponent("part/note.md"))
        let pinned = try write("# pinned", to: root.appendingPathComponent("pinned.md"))
        _ = try write("# last", to: root.appendingPathComponent("last.md"))
        let store = WorkspaceStore(defaults: try makeDefaults())
        store.setRoot(root)
        defer { store.close() }
        store.togglePin(pinned)
        try await waitUntil { store.visibleNodes.map(\.name) == ["pinned.md", "part", "last.md"] }
        var opened: [URL] = []
        let controller = NSHostingController(rootView: AnyView(
            WorkspaceFileSidebar(currentDocumentURL: nil, selection: .constant(nil),
                                 actions: .init(openNode: { opened.append($0.url) }, fileAction: { _ in }))
                .environmentObject(store)
                .frame(width: 280, height: 400)))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await settle(controller.view)
        let outline = try XCTUnwrap(descendants(of: controller.view, as: NSOutlineView.self).first)
        XCTAssertEqual(outline.numberOfRows, 3)
        window.makeFirstResponder(outline)
        outline.selectRowIndexes([1], byExtendingSelection: false)

        func press(_ characters: String, keyCode: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
            outline.keyDown(with: event)
        }
        try press(String(UnicodeScalar(NSRightArrowFunctionKey)!), keyCode: 124)
        try await settle(controller.view)
        XCTAssertTrue(store.treeExpansion.isExpanded(root.appendingPathComponent("part")),
                      "→ expands the folder through the shared state")
        XCTAssertEqual(outline.numberOfRows, 4)

        outline.selectRowIndexes([2], byExtendingSelection: false)
        try press("\r", keyCode: 36)
        try await settle(controller.view)
        XCTAssertEqual(opened.map(\.lastPathComponent), ["note.md"], "Return opens the selected document")

        // The test's selection binding is constant, so SwiftUI clears the row selection on update.
        outline.selectRowIndexes([1], byExtendingSelection: false)
        try press(String(UnicodeScalar(NSLeftArrowFunctionKey)!), keyCode: 123)
        try await settle(controller.view)
        XCTAssertFalse(store.treeExpansion.isExpanded(root.appendingPathComponent("part")))
        XCTAssertEqual(outline.numberOfRows, 3)
    }

    func testStandaloneSidebarOffersToOpenAFolderAndListsRecentFolders() async throws {
        let defaults = try makeDefaults()
        let harness = WorkspaceWindowCoordinatorTests.Harness()
        let coordinator = WorkspaceWindowCoordinator(defaults: defaults,
            dependencies: WorkspaceWindowCoordinatorTests.dependencies(harness))
        for name in ["alpha", "beta", "gamma", "delta"] {
            let folder = base.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try coordinator.library.record(folder)
        }
        let items = WorkspaceRecentFolderButtons.items(in: coordinator.library)
        XCTAssertEqual(items.map(\.title), ["delta", "gamma", "beta"],
                       "the three most recent folders, newest first")

        // SwiftUI's buttons expose no titles to a unit test, so check the state that is shown:
        // a window outside every folder shows the empty state instead of a file list.
        let controller = NSHostingController(rootView: AnyView(
            WorkspaceFileSidebar(currentDocumentURL: nil, selection: .constant(nil),
                                 actions: .init(openNode: { _ in }, fileAction: { _ in }))
                .environmentObject(coordinator.standaloneStore)
                .environment(\.workspaceWindowCoordinator, coordinator)
                .frame(width: 300, height: 500)))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        try await settle(controller.view)
        XCTAssertTrue(descendants(of: controller.view, as: NSOutlineView.self).isEmpty)
        XCTAssertGreaterThanOrEqual(descendants(of: controller.view, as: NSControl.self).count
            + descendants(of: controller.view, as: NSView.self).filter { "\(type(of: $0))".contains("Button") }.count, 2,
            "the header and the empty state both offer to open a folder")
    }

    // MARK: - Home window

    /// Where SwiftUI drew its buttons, in window coordinates: each focusable control has a proxy view.
    private func buttonFrames(in view: NSView) -> [NSRect] {
        descendants(of: view, as: NSView.self)
            .filter { "\(type(of: $0))".contains("KeyViewProxy") }
            .map { $0.convert($0.bounds, to: nil) }
    }

    private func click(at point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    func testHomeWindowCreatesTheFirstNoteOfAnEmptyFolderAndOpensItAsATab() async throws {
        let defaults = try makeDefaults()
        let harness = WorkspaceWindowCoordinatorTests.Harness()
        var dependencies = WorkspaceWindowCoordinatorTests.dependencies(harness)
        dependencies.makeHomeContent = WorkspaceWindowCoordinator.Dependencies.live(
            settingsStore: EditorSettingsStore(defaults: defaults, prunesMissingDocuments: false),
            navigation: DocumentLinkNavigation(), layoutActivation: WorkspaceLayoutActivation()).makeHomeContent
        let coordinator = WorkspaceWindowCoordinator(defaults: defaults, dependencies: dependencies)
        let root = base.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let session = coordinator.openFolder(at: root)
        defer {
            session.end()
            harness.windows.forEach { $0.close() }
        }
        await session.openingTask?.value
        let home = session.homeWindow
        let content = try XCTUnwrap(home.contentView)
        XCTAssertTrue(home.isVisible)
        try await waitUntil { session.store.rootURL != nil && !session.store.isRootUnavailable }
        try await settle(content, for: .milliseconds(500))
        XCTAssertNotNil(descendants(of: content, as: NSOutlineView.self).first, "the home window shows the file list")

        // SwiftUI draws the buttons itself; each one has a focus proxy view where it is drawn.
        // The placeholder's only button is in the detail column, right of the sidebar.
        let detailButtons = buttonFrames(in: content).filter { $0.minX > 320 }
        XCTAssertEqual(detailButtons.count, 1, "the placeholder offers to create a document")
        try click(at: NSPoint(x: try XCTUnwrap(detailButtons.first).midX, y: detailButtons[0].midY), in: home)
        try await waitUntil { home.attachedSheet != nil }
        let sheet = try XCTUnwrap(home.attachedSheet, "新規Markdown書類… presents the file sheet")
        try await settle(try XCTUnwrap(sheet.contentView))
        // The default button is the trailing one of the bottom row.
        let sheetFrames = buttonFrames(in: try XCTUnwrap(sheet.contentView))
        let bottom = try XCTUnwrap(sheetFrames.map(\.minY).min())
        let apply = try XCTUnwrap(sheetFrames.filter { abs($0.minY - bottom) < 4 }.max { $0.minX < $1.minX })
        try click(at: NSPoint(x: apply.midX, y: apply.midY), in: sheet)

        let created = root.appendingPathComponent(String(localized: "新規書類.md"))
        try await waitUntil { !session.memberWindows.isEmpty }
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))
        XCTAssertEqual(harness.opened.map { WorkspaceWindowCoordinator.key(for: $0) },
                       [WorkspaceWindowCoordinator.key(for: created)])
        XCTAssertEqual(session.memberWindows.count, 1, "the new note opens as a tab of the folder")
        XCTAssertFalse(home.isVisible)
    }

    func testHomeWindowCannotCreateADocumentInAnUnavailableFolder() async throws {
        let defaults = try makeDefaults()
        let harness = WorkspaceWindowCoordinatorTests.Harness()
        var dependencies = WorkspaceWindowCoordinatorTests.dependencies(harness)
        dependencies.makeHomeContent = WorkspaceWindowCoordinator.Dependencies.live(
            settingsStore: EditorSettingsStore(defaults: defaults, prunesMissingDocuments: false),
            navigation: DocumentLinkNavigation(), layoutActivation: WorkspaceLayoutActivation()).makeHomeContent
        let coordinator = WorkspaceWindowCoordinator(defaults: defaults, dependencies: dependencies)
        let session = coordinator.openFolder(at: base.appendingPathComponent("missing"))
        defer { session.end() }
        await session.openingTask?.value
        try await waitUntil { session.store.isRootUnavailable }
        let content = try XCTUnwrap(session.homeWindow.contentView)
        try await settle(content, for: .milliseconds(500))
        XCTAssertNil(descendants(of: content, as: NSOutlineView.self).first,
                     "an unreadable folder shows why instead of an empty list")
        let create = try XCTUnwrap(buttonFrames(in: content).first { $0.minX > 320 })
        try click(at: NSPoint(x: create.midX, y: create.midY), in: session.homeWindow)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(session.homeWindow.attachedSheet, "新規Markdown書類… is disabled while the folder cannot be read")
    }
}
