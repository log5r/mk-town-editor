import Combine
import Foundation
import XCTest
@testable import MKTownEditor

/// フォルダごとの `WorkspaceStore` が登録簿を共有しても、ルートの状態は混ざらないことを確かめる（Issue #157）。
@MainActor
final class WorkspaceMultipleRootsTests: XCTestCase {
    /// A fresh folder per test, removed after it. Expected URLs are normalized like the stores' roots.
    private lazy var base: URL = {
        let base = URL(fileURLWithPath: "/private/tmp/workspace-roots-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }()

    private func makeDefaults() throws -> UserDefaults {
        let suite = "mktown-workspace-roots-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeStore(root: URL?, registry: WorkspaceOpenDocumentRegistry? = nil) throws -> WorkspaceStore {
        let store = WorkspaceStore(defaults: try makeDefaults(),
                                   openDocuments: registry ?? WorkspaceOpenDocumentRegistry())
        if let root { store.setRoot(root) }
        addTeardownBlock { store.close() }
        return store
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testStoresSharingRegistrySeeEachOthersUnsavedBuffersUnderTheirRoots() throws {
        let parent = base.appendingPathComponent("parent")
        let child = parent.appendingPathComponent("child")
        let sibling = base.appendingPathComponent("sibling")
        let childDocument = child.appendingPathComponent("note.md")
        let parentDocument = parent.appendingPathComponent("top.md")
        try write("saved", to: childDocument)
        try write("saved", to: parentDocument)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let registry = WorkspaceOpenDocumentRegistry()
        let parentStore = try makeStore(root: parent, registry: registry)
        let childStore = try makeStore(root: child, registry: registry)
        let siblingStore = try makeStore(root: sibling, registry: registry)
        XCTAssertTrue(parentStore.contentRevisions === childStore.contentRevisions,
                      "stores sharing a registry must expose its single revisions instance")

        let childID = UUID(), parentID = UUID()
        parentStore.registerOpenBuffer(id: childID, url: childDocument,
                                       document: { MarkdownDocument(text: "unsaved child") }, updateText: { _ in })
        childStore.registerOpenBuffer(id: parentID, url: parentDocument,
                                      document: { MarkdownDocument(text: "unsaved top") }, updateText: { _ in })
        let childKey = childDocument.resolvingSymlinksInPath().standardizedFileURL
        let parentKey = parentDocument.resolvingSymlinksInPath().standardizedFileURL

        let seenByChild = try childStore.openBufferSnapshots(under: childStore.rootURL)
        XCTAssertEqual(Set(seenByChild.keys), [childKey], "a buffer outside the child root must not leak in")
        XCTAssertEqual(try MarkdownDocument.decode(XCTUnwrap(seenByChild[childKey])), "unsaved child")
        let seenByParent = try parentStore.openBufferSnapshots(under: parentStore.rootURL)
        XCTAssertEqual(Set(seenByParent.keys), [childKey, parentKey])
        XCTAssertTrue(try siblingStore.openBufferSnapshots(under: siblingStore.rootURL).isEmpty)
        XCTAssertEqual(childStore.openBufferRevisions[childKey], parentStore.openBufferRevisions[childKey])

        parentStore.registerOpenDocument(childDocument)
        XCTAssertEqual(siblingStore.openDocumentURLs, [childKey])
        siblingStore.unregisterOpenDocument(childDocument)
        XCTAssertTrue(parentStore.openDocumentURLs.isEmpty)

        childStore.unregisterOpenBuffer(id: childID, url: childDocument)
        parentStore.unregisterOpenBuffer(id: parentID, url: parentDocument)
        XCTAssertTrue(try parentStore.openBufferSnapshots().isEmpty)
        XCTAssertTrue(try childStore.openBufferSnapshots().isEmpty)
    }

    func testReadOnlyStateAndLocksAreSharedAndRepublishedThroughEveryStore() throws {
        let parent = base.appendingPathComponent("parent")
        let child = parent.appendingPathComponent("child")
        let source = child.appendingPathComponent("source.md")
        let reference = child.appendingPathComponent("reference.md")
        try write("source", to: source)
        try write("[link](source.md)", to: reference)
        let registry = WorkspaceOpenDocumentRegistry()
        let parentStore = try makeStore(root: parent, registry: registry)
        let childStore = try makeStore(root: child, registry: registry)
        var isReadOnly = true
        let bufferID = UUID()
        parentStore.registerOpenBuffer(id: bufferID, url: reference,
                                       document: { MarkdownDocument(text: "[link](source.md)") },
                                       isReadOnly: { isReadOnly }, updateText: { _ in })
        XCTAssertTrue(childStore.isDocumentReadOnly(reference))

        let plan = try WorkspaceFileOperations.planMove(
            source: source, destination: child.appendingPathComponent("renamed.md"), root: child,
            openDocuments: childStore.openBufferDocuments(under: child))
        XCTAssertThrowsError(try childStore.validateOpenBuffers(in: plan)) { error in
            guard case WorkspaceOpenBufferError.readOnly = error else {
                return XCTFail("Expected a read-only buffer error, received \(error)")
            }
        }
        isReadOnly = false
        try childStore.validateOpenBuffers(in: plan)

        var childNotifications = 0
        let observation = childStore.objectWillChange.sink { childNotifications += 1 }
        defer { observation.cancel() }
        let lock = parentStore.lockOpenDocuments(in: plan)
        XCTAssertTrue(childStore.isDocumentLocked(reference))
        XCTAssertTrue(parentStore.isDocumentLocked(reference))
        XCTAssertEqual(childStore.lockedDocumentPaths, parentStore.lockedDocumentPaths)
        XCTAssertEqual(childNotifications, 1, "a lock taken through another store must re-evaluate this store's views")
        childStore.unlockOpenDocuments(lock)
        XCTAssertFalse(parentStore.isDocumentLocked(reference))
        XCTAssertFalse(childStore.isDocumentLocked(reference))
        XCTAssertEqual(childNotifications, 2)

        // Typing bumps the shared revisions without publishing through the stores.
        childNotifications = 0
        let revision = registry.openBufferRevisions[reference.resolvingSymlinksInPath().standardizedFileURL]
        parentStore.openBufferDidChange(for: reference)
        XCTAssertEqual(childStore.openBufferRevisions[reference.resolvingSymlinksInPath().standardizedFileURL],
                       revision.map { $0 + 1 })
        XCTAssertEqual(childNotifications, 0)

        childStore.unregisterOpenBuffer(id: bufferID, url: reference)
        XCTAssertFalse(parentStore.isDocumentReadOnly(reference))
        XCTAssertTrue(try parentStore.openBufferDocuments().isEmpty)
    }

    func testStoresWithoutExplicitRegistryStayIsolated() throws {
        let document = base.appendingPathComponent("note.md")
        try write("saved", to: document)
        let first = try makeStore(root: nil)
        let second = try makeStore(root: nil)
        XCTAssertFalse(first.openDocumentRegistry === second.openDocumentRegistry)
        first.registerOpenBuffer(id: UUID(), url: document, document: { MarkdownDocument(text: "unsaved") },
                                 isReadOnly: { true }, updateText: { _ in })
        first.registerOpenDocument(document)
        XCTAssertEqual(try first.openBufferSnapshots().count, 1)
        XCTAssertTrue(try second.openBufferSnapshots().isEmpty)
        XCTAssertFalse(second.isDocumentReadOnly(document))
        XCTAssertTrue(second.openDocumentURLs.isEmpty)
    }

    func testNamedLayoutKeepsOnlyDocumentsUnderItsRootFromSharedRegistry() throws {
        let first = base.appendingPathComponent("first"), second = base.appendingPathComponent("second")
        let inside = first.appendingPathComponent("inside.md"), outside = second.appendingPathComponent("outside.md")
        try write("inside", to: inside)
        try write("outside", to: outside)
        let registry = WorkspaceOpenDocumentRegistry()
        let firstStore = try makeStore(root: first, registry: registry)
        let secondStore = try makeStore(root: second, registry: registry)
        secondStore.registerOpenDocument(outside)
        firstStore.registerOpenDocument(inside)
        XCTAssertEqual(Set(firstStore.openDocumentURLs.map(\.lastPathComponent)), ["inside.md", "outside.md"])
        let layout = WorkspaceNamedLayout.capture(name: "", root: first,
            openDocuments: firstStore.openDocumentURLs, activeDocument: inside, mode: .editor,
            sidebarTab: "files", sidebarVisible: true, splitRatio: 0.5,
            splitOrientation: .sideBySide, previewFirst: false)
        XCTAssertEqual(layout.documentPaths, ["inside.md"])
    }

    func testStoresOnDifferentFoldersListOnlyTheirOwnFiles() async throws {
        let first = base.appendingPathComponent("first"), second = base.appendingPathComponent("second")
        try write("shared word", to: first.appendingPathComponent("first.md"))
        try write("shared word", to: second.appendingPathComponent("second.md"))
        let registry = WorkspaceOpenDocumentRegistry()
        let firstStore = try makeStore(root: first, registry: registry)
        let secondStore = try makeStore(root: second, registry: registry)
        for _ in 0..<300 where firstStore.documentURLs.isEmpty || secondStore.documentURLs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(firstStore.nodes.map(\.name), ["first.md"])
        XCTAssertEqual(secondStore.nodes.map(\.name), ["second.md"])
        XCTAssertEqual(firstStore.documentURLs.map(\.lastPathComponent), ["first.md"])
        XCTAssertEqual(secondStore.documentURLs.map(\.lastPathComponent), ["second.md"])
        XCTAssertEqual(firstStore.quickOpenIndex.rankedDocumentURLs.map(\.lastPathComponent), ["first.md"])
        XCTAssertEqual(secondStore.quickOpenIndex.rankedDocumentURLs.map(\.lastPathComponent), ["second.md"])
        let report = try WorkspaceSearch.report(root: try XCTUnwrap(firstStore.rootURL),
                                                options: WorkspaceSearchOptions(query: "shared"))
        XCTAssertEqual(report.results.map(\.relativePath), ["first.md"])
    }

    func testClosedStorePublishesNothingWhileOtherStoreKeepsMonitoring() async throws {
        let first = base.appendingPathComponent("first"), second = base.appendingPathComponent("second")
        try write("a", to: first.appendingPathComponent("a.md"))
        try write("b", to: second.appendingPathComponent("b.md"))
        let registry = WorkspaceOpenDocumentRegistry()
        let firstStore = try makeStore(root: first, registry: registry)
        let secondStore = try makeStore(root: second, registry: registry)
        for _ in 0..<300 where firstStore.documentURLs.isEmpty || secondStore.documentURLs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(secondStore.nodes.map(\.name), ["b.md"])

        secondStore.close()
        secondStore.close()
        var secondNotifications = 0
        let observation = secondStore.objectWillChange.sink { secondNotifications += 1 }
        defer { observation.cancel() }
        try write("new", to: first.appendingPathComponent("new.md"))
        try write("new", to: second.appendingPathComponent("new.md"))
        secondStore.refresh(force: true)
        secondStore.refreshIfRootUnavailable()
        for _ in 0..<600 where firstStore.nodes.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(firstStore.nodes.map(\.name), ["a.md", "new.md"], "the open store must keep monitoring")
        // Give a queued event for the closed root time to arrive.
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(secondNotifications, 0, "a closed store must not publish")
        XCTAssertEqual(secondStore.nodes.map(\.name), ["b.md"])
        XCTAssertEqual(secondStore.rootURL?.lastPathComponent, "second")
    }

    func testClosingDuringInitialScanDiscardsTheResult() async throws {
        let root = base.appendingPathComponent("root")
        try write("a", to: root.appendingPathComponent("a.md"))
        let store = try makeStore(root: root)
        store.close()
        var notifications = 0
        let observation = store.objectWillChange.sink { notifications += 1 }
        defer { observation.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(store.nodes.isEmpty)
        XCTAssertTrue(store.documentURLs.isEmpty)
        XCTAssertEqual(notifications, 0)
    }

    func testStoreNoLongerRestoresTheLegacyBookmark() throws {
        // The library migrates the single-folder bookmark into the recent folders; a store that
        // restored it would open the same folder in every standalone window.
        let folder = base.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let defaults = try makeDefaults()
        defaults.set(bookmark, forKey: "workspaceFolderBookmark")
        let store = WorkspaceStore(defaults: defaults)
        XCTAssertNil(store.rootURL)
        XCTAssertEqual(defaults.data(forKey: "workspaceFolderBookmark"), bookmark)
    }
}
