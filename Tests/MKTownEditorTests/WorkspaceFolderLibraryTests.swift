import Foundation
import XCTest
@testable import MKTownEditor

/// 最近使ったフォルダ、フォルダごとの最後の書類、単一フォルダ時代のブックマークの移行（Issue #157）。
@MainActor
final class WorkspaceFolderLibraryTests: XCTestCase {
    private func makeBase() throws -> URL {
        // A path without symbolic links keeps expected paths equal to the normalized entries.
        let base = URL(fileURLWithPath: "/private/tmp/workspace-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "mktown-workspace-library-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeFolder(_ name: String, in base: URL) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Normalized like the library: an existing path under /private/tmp becomes /tmp.
    private func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private func plainBookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func testRecordDeduplicatesMovesToFrontAndKeepsTheLimit() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let library = WorkspaceFolderLibrary(defaults: defaults)
        XCTAssertTrue(library.entries.isEmpty)
        let first = try makeFolder("first", in: base), second = try makeFolder("second", in: base)
        try library.record(first)
        try library.record(second)
        // The same folder reached through a non-normalized path stays one entry.
        try library.record(second.appendingPathComponent("../first"))
        XCTAssertEqual(library.entries.map(\.path), [path(first), path(second)])
        XCTAssertEqual(path(library.resolve(library.entries[0]).url), path(first))
        XCTAssertFalse(library.resolve(library.entries[0]).isStale)

        for index in 0..<WorkspaceFolderLibrary.maximumCount {
            try library.record(try makeFolder("extra\(index)", in: base))
        }
        XCTAssertEqual(library.entries.count, WorkspaceFolderLibrary.maximumCount)
        XCTAssertEqual(library.entries.first?.path, path(base.appendingPathComponent("extra9")))
        XCTAssertFalse(library.entries.contains { $0.path == path(first) || $0.path == path(second) })

        // Another library on the same defaults reads the saved order.
        XCTAssertEqual(WorkspaceFolderLibrary(defaults: defaults).entries, library.entries)
    }

    func testLastDocumentRoundTripsInsideTheRootOnly() throws {
        let base = try makeBase()
        let library = WorkspaceFolderLibrary(defaults: try makeDefaults())
        let root = try makeFolder("root", in: base)
        let document = root.appendingPathComponent("notes/today.md")
        try FileManager.default.createDirectory(at: document.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "body".write(to: document, atomically: true, encoding: .utf8)
        let outside = base.appendingPathComponent("outside.md")
        try "outside".write(to: outside, atomically: true, encoding: .utf8)

        // Without an entry for the root there is nothing to remember.
        library.setLastDocument(document, for: root)
        XCTAssertNil(library.lastDocumentURL(for: root))

        try library.record(root)
        library.setLastDocument(document, for: root)
        XCTAssertEqual(library.entries.first?.lastDocument, "notes/today.md")
        XCTAssertEqual(library.lastDocumentURL(for: root)?.path, path(document))
        // Recording the folder again keeps the document.
        try library.record(root)
        XCTAssertEqual(library.lastDocumentURL(for: root)?.path, path(document))

        library.setLastDocument(outside, for: root)
        XCTAssertNil(library.entries.first?.lastDocument)
        XCTAssertNil(library.lastDocumentURL(for: root))
        library.setLastDocument(document, for: root)
        library.setLastDocument(nil, for: root)
        XCTAssertNil(library.lastDocumentURL(for: root))

        // A deleted document falls back to the tree instead of opening a missing file.
        library.setLastDocument(document, for: root)
        try FileManager.default.removeItem(at: document)
        XCTAssertNil(library.lastDocumentURL(for: root))
        XCTAssertEqual(library.entries.first?.lastDocument, "notes/today.md")
        // A folder is not a document.
        library.setLastDocument(document.deletingLastPathComponent(), for: root)
        XCTAssertNil(library.lastDocumentURL(for: root))
    }

    func testLastDocumentNeverLeavesTheRoot() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let root = try makeFolder("root", in: base)
        let outside = base.appendingPathComponent("outside.md")
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.md"),
                                                   withDestinationURL: outside)
        // Stored data edited by hand or written by a broken version must not escape the root.
        let entry = WorkspaceFolderLibrary.Entry(bookmark: try plainBookmark(root), path: path(root),
                                                 lastDocument: "../outside.md")
        defaults.set(try JSONEncoder().encode([entry]), forKey: WorkspaceFolderLibrary.storageKey)
        let library = WorkspaceFolderLibrary(defaults: defaults)
        XCTAssertNil(library.lastDocumentURL(for: root))
        library.setLastDocument(root.appendingPathComponent("link.md"), for: root)
        XCTAssertNil(library.lastDocumentURL(for: root), "a symbolic link to a file outside the root is not followed")
    }

    func testRefreshingStaleBookmarkRekeysEntryAndKeepsLastDocument() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let original = try makeFolder("original", in: base)
        let moved = base.appendingPathComponent("moved")
        try "body".write(to: original.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        let entry = WorkspaceFolderLibrary.Entry(bookmark: try plainBookmark(original), path: original.path,
                                                 lastDocument: "note.md")
        defaults.set(try JSONEncoder().encode([entry]), forKey: WorkspaceFolderLibrary.storageKey)
        try FileManager.default.moveItem(at: original, to: moved)
        let library = WorkspaceFolderLibrary(defaults: defaults)
        let resolved = library.resolve(try XCTUnwrap(library.entries.first))
        XCTAssertTrue(resolved.isStale)
        XCTAssertEqual(path(resolved.url), path(moved))

        try library.refreshBookmark(for: try XCTUnwrap(library.entries.first), resolvedURL: resolved.url)
        XCTAssertEqual(library.entries.map(\.path), [path(moved)])
        XCTAssertEqual(library.entries.first?.lastDocument, "note.md")
        XCTAssertFalse(library.resolve(try XCTUnwrap(library.entries.first)).isStale)
        XCTAssertEqual(library.lastDocumentURL(for: moved)?.lastPathComponent, "note.md")
    }

    func testRemovingEntries() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let library = WorkspaceFolderLibrary(defaults: defaults)
        let first = try makeFolder("first", in: base), second = try makeFolder("second", in: base)
        try library.record(first)
        try library.record(second)
        library.remove(try XCTUnwrap(library.entries.first))
        XCTAssertEqual(library.entries.map(\.path), [path(first)])
        library.removeAll()
        XCTAssertTrue(library.entries.isEmpty)
        XCTAssertTrue(WorkspaceFolderLibrary(defaults: defaults).entries.isEmpty)
    }

    func testUnreadableEntriesAreSkippedWithoutLosingTheRest() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let root = try makeFolder("root", in: base)
        let valid = WorkspaceFolderLibrary.Entry(bookmark: try plainBookmark(root), path: root.path,
                                                 lastDocument: nil)
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([valid])) as? [Any])
        list.insert(["path": 42, "futureField": true], at: 0)
        defaults.set(try JSONSerialization.data(withJSONObject: list), forKey: WorkspaceFolderLibrary.storageKey)
        XCTAssertEqual(WorkspaceFolderLibrary(defaults: defaults).entries, [valid])
    }

    // MARK: - Migration from the single workspace bookmark

    func testLegacyBookmarkBecomesTheFirstEntryOnce() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let folder = try makeFolder("legacy", in: base)
        let bookmark = try plainBookmark(folder)
        defaults.set(bookmark, forKey: WorkspaceFolderLibrary.legacyBookmarkKey)

        let library = WorkspaceFolderLibrary(defaults: defaults)
        XCTAssertEqual(library.entries.map(\.path), [path(folder)])
        XCTAssertEqual(library.entries.first?.bookmark, bookmark, "a fresh bookmark is kept as it is")
        XCTAssertNil(library.entries.first?.lastDocument)
        XCTAssertEqual(defaults.data(forKey: WorkspaceFolderLibrary.legacyBookmarkKey), bookmark,
                       "an older version still reads the legacy key")

        // Removing the migrated entry must not bring it back from the legacy key.
        library.remove(try XCTUnwrap(library.entries.first))
        XCTAssertTrue(WorkspaceFolderLibrary(defaults: defaults).entries.isEmpty)
    }

    func testNoMigrationWhenRecentFoldersAlreadyExist() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let current = try makeFolder("current", in: base), legacy = try makeFolder("legacy", in: base)
        let library = WorkspaceFolderLibrary(defaults: defaults)
        try library.record(current)
        defaults.set(try plainBookmark(legacy), forKey: WorkspaceFolderLibrary.legacyBookmarkKey)
        XCTAssertEqual(WorkspaceFolderLibrary(defaults: defaults).entries.map(\.path), [path(current)])
    }

    func testLegacyBookmarkOfMovedFolderIsMigratedWithRefreshedBookmark() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let original = try makeFolder("original", in: base)
        let moved = base.appendingPathComponent("moved")
        let bookmark = try plainBookmark(original)
        try FileManager.default.moveItem(at: original, to: moved)
        defaults.set(bookmark, forKey: WorkspaceFolderLibrary.legacyBookmarkKey)

        let library = WorkspaceFolderLibrary(defaults: defaults)
        let entry = try XCTUnwrap(library.entries.first)
        XCTAssertEqual(entry.path, path(moved))
        XCTAssertNotEqual(entry.bookmark, bookmark)
        let resolved = library.resolve(entry)
        XCTAssertFalse(resolved.isStale)
        XCTAssertEqual(path(resolved.url), path(moved))
        XCTAssertEqual(defaults.data(forKey: WorkspaceFolderLibrary.legacyBookmarkKey), bookmark)
    }

    func testLegacyBookmarkOfDeletedFolderKeepsPathAndBookmarkBytes() throws {
        let base = try makeBase()
        let defaults = try makeDefaults()
        let folder = try makeFolder("removed", in: base)
        let bookmark = try plainBookmark(folder)
        try FileManager.default.removeItem(at: folder)
        defaults.set(bookmark, forKey: WorkspaceFolderLibrary.legacyBookmarkKey)

        let library = WorkspaceFolderLibrary(defaults: defaults)
        let entry = try XCTUnwrap(library.entries.first)
        XCTAssertEqual(entry.path, path(folder))
        XCTAssertEqual(entry.bookmark, bookmark,
                       "rewriting would lose the data needed when the disk comes back")
        let resolved = library.resolve(entry)
        XCTAssertFalse(resolved.isStale)
        XCTAssertEqual(path(resolved.url), path(folder))

        // When the folder returns, the kept bookmark resolves again.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(path(library.resolve(entry).url), path(folder))
    }
}
