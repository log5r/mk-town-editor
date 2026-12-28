import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class ExternalDocumentChangesTests: XCTestCase {
    #if !SWIFT_PACKAGE
    /// Exercise the actual SwiftUI DocumentGroup, including the preview-only opening mode.
    func testOpenWindowFollowsAtomicReplacementAndInPlaceWrite() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("first".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (owner, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        defer { owner.close() }
        func source() -> String? {
            ScriptEditor.ordered.first { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }?.text
        }
        for _ in 0..<100 where source() == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(source(), "first")
        try await Task.sleep(for: .milliseconds(400))
        for (text, options) in [("other", Data.WritingOptions.atomic), ("third", [])] {
            try Data(text.utf8).write(to: url, options: options)
            for _ in 0..<100 where source() != text { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(source(), text)
            XCTAssertFalse(owner.isDocumentEdited)
            XCTAssertFalse(owner.hasUnautosavedChanges)
        }
        let editor = try XCTUnwrap(ScriptEditor.ordered.first {
            $0.fileURL?.standardizedFileURL == url.standardizedFileURL
        })
        XCTAssertTrue(editor.replace(NSRange(location: 0, length: 5), with: "unsaved"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(source(), "unsaved")
        XCTAssertEqual(try Data(contentsOf: url), Data("third".utf8))
        try Data("outside".utf8).write(to: url, options: .atomic)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(source(), "unsaved")
        XCTAssertEqual(try Data(contentsOf: url), Data("outside".utf8))
    }
    #endif

    private final class Owner: NSDocument {
        var reloaded: [Data] = []
        var beforeRead: (() throws -> Void)?

        override func revert(toContentsOf url: URL, ofType typeName: String) throws {
            try beforeRead?()
            reloaded.append(try Data(contentsOf: url))
        }

        override nonisolated func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
            try MainActor.assumeIsolated { try beforeRead?() }
            let bytes = try XCTUnwrap(fileWrapper.regularFileContents)
            MainActor.assumeIsolated { reloaded.append(bytes) }
        }
    }

    @MainActor
    private final class Fixture {
        let owner = Owner()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let changes = ExternalDocumentChanges()
        let session = MarkdownEditorSession()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        var document: MarkdownDocument
        var locked = false

        init() throws {
            let data = Data("first".utf8)
            document = try MarkdownDocument(data: data)
            try data.write(to: url)
            owner.fileURL = url
            owner.fileType = "public.plain-text"
            owner.addWindowController(NSWindowController(window: window))
            changes.window = window
        }

        func check(reload: ExternalDocumentChanges.Conflict? = nil) -> Task<Void, Never> {
            changes.check(url: url, document: Binding(get: { self.document }, set: { self.document = $0 }),
                          session: session, locked: { self.locked }, reload: reload)
        }

        func close() {
            changes.stop()
            owner.close()
            try? FileManager.default.removeItem(at: url)
        }
    }

    func testCleanReloadEvenWhenSizeAndTimestampAreUnchanged() async throws {
        let f = try Fixture()
        defer { f.close() }
        let date = try XCTUnwrap(f.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let other = Data("other".utf8)
        try other.write(to: f.url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f.url.path)
        await f.check().value
        XCTAssertEqual(f.owner.reloaded, [other])
        XCTAssertNil(f.changes.conflict)
    }

    func testKeepAcknowledgesOnlyOneVersionAndReloadRechecksTheDisk() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.document.text = "my edits"
        try Data("outside".utf8).write(to: f.url)
        await f.check().value
        let first = try XCTUnwrap(f.changes.conflict)
        f.changes.keep(first, in: f.document)
        await f.check().value
        XCTAssertNil(f.changes.conflict)
        XCTAssertEqual(try Data(contentsOf: f.url), first.data)
        XCTAssertEqual(f.document.text, "my edits")
        try Data("again".utf8).write(to: f.url)
        await f.check().value
        let second = try XCTUnwrap(f.changes.conflict)
        let latest = Data("third".utf8)
        try latest.write(to: f.url)
        await f.check(reload: second).value
        XCTAssertTrue(f.owner.reloaded.isEmpty)
        let updated = try XCTUnwrap(f.changes.conflict)
        XCTAssertEqual(updated.data, latest)
        await f.check(reload: updated).value
        XCTAssertEqual(f.owner.reloaded, [latest])
        XCTAssertNil(f.changes.conflict)
    }

    func testConfirmedReloadUsesValidatedBytesWhenFileChangesAtApplyTime() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.document.text = "unsaved"
        let reviewed = Data("reviewed".utf8), replacement = Data("unreviewed".utf8)
        try reviewed.write(to: f.url)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f.url.path)
        f.owner.updateChangeCount(.changeDone)
        await f.check().value
        let change = try XCTUnwrap(f.changes.conflict)
        let url = f.url
        f.owner.beforeRead = { try replacement.write(to: url, options: .atomic) }
        await f.check(reload: change).value
        XCTAssertEqual(f.owner.reloaded, [reviewed])
        XCTAssertEqual(try Data(contentsOf: url), replacement)
        XCTAssertEqual(f.owner.fileURL, url)
        XCTAssertEqual(f.owner.fileModificationDate, date)
        XCTAssertFalse(f.owner.isDocumentEdited)
        XCTAssertFalse(f.owner.hasUnautosavedChanges)
    }

    func testFailedReadDoesNotClearEdits() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.document.text = "unsaved"
        f.owner.updateChangeCount(.changeDone)
        try Data("reviewed".utf8).write(to: f.url)
        await f.check().value
        let change = try XCTUnwrap(f.changes.conflict)
        f.owner.beforeRead = { throw CocoaError(.fileReadUnknown) }
        await f.check(reload: change).value
        XCTAssertNotNil(f.changes.failure)
        XCTAssertEqual(f.document.text, "unsaved")
        XCTAssertTrue(f.owner.isDocumentEdited)
        XCTAssertTrue(f.owner.reloaded.isEmpty)
    }

    func testSelfSaveDoesNotReloadOrLoseNewerEdits() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.document.text = "saved   "
        f.document.saveWhitespaceConfiguration.update(.init(includingWhitespaceOnlyLines: true, dialect: .extended))
        let copy = f.document
        let saved = try copy.dataForSave()
        XCTAssertEqual(saved, Data("saved".utf8))
        copy.diskHistory.serialized(saved, contents: copy.contents)
        XCTAssertEqual(f.document.saveRevision, 1)
        f.document.text = "next"
        f.owner.updateChangeCount(.changeDone)
        await f.check().value
        XCTAssertNil(f.changes.conflict, "Serialization alone must not replace the last known disk version")
        try saved.write(to: f.url)
        await f.check().value
        XCTAssertNil(f.changes.conflict)
        XCTAssertTrue(f.owner.reloaded.isEmpty)
        try Data("first".utf8).write(to: f.url)
        await f.check().value
        XCTAssertNotNil(f.changes.conflict)
    }

    func testDelayedReloadProtectsEditsAndStopsWhenClosed() async throws {
        let f = try Fixture()
        defer { f.close() }
        try Data("outside".utf8).write(to: f.url)
        f.locked = true
        let pending = f.check()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(f.owner.reloaded.isEmpty)
        f.document.text = "new edit"
        f.locked = false
        await pending.value
        XCTAssertNotNil(f.changes.conflict)
        let reload = f.check(reload: f.changes.conflict)
        f.changes.stop()
        await reload.value
        XCTAssertTrue(f.owner.reloaded.isEmpty)
    }

    func testComparisonShowsExactChangedLines() {
        let diff = ExternalDocumentComparison.comparison("start\nが\nend", "start\nか\u{3099}\nend")
        XCTAssertEqual(diff, "@@ -2 +2 @@\n- が\n+ か\u{3099}\n")
        XCTAssertEqual(ExternalDocumentComparison.comparison("ok", "ok"), "")
    }

    func testLargeComparisonExcludesUnchangedLinesAndKeepsLineNumbers() {
        let repeated = String(repeating: "same\n", count: 6_000)
        let diff = ExternalDocumentComparison.comparison(repeated + "old\n" + repeated, repeated + "new\n" + repeated)
        XCTAssertEqual(diff, "@@ -6001 +6001 @@\n- old\n+ new\n")
    }

    func testEditsDuringConfirmationCancelTheReload() async throws {
        let f = try Fixture()
        defer { f.close() }
        f.owner.updateChangeCount(.changeDone)
        try Data("outside".utf8).write(to: f.url)
        await f.check().value
        let change = try XCTUnwrap(f.changes.conflict)
        let pending = f.check(reload: change)
        f.document.text = "new edit"
        await pending.value
        XCTAssertNotNil(f.changes.conflict)
        XCTAssertTrue(f.owner.reloaded.isEmpty)
    }

    func testInvalidExternalDataPreservesOpenDocument() async throws {
        let f = try Fixture()
        defer { f.close() }
        try Data([0xFF, 0xFE, 0x41]).write(to: f.url)
        await f.check().value
        XCTAssertNotNil(f.changes.failure)
        XCTAssertEqual(f.document.text, "first")
        XCTAssertTrue(f.owner.reloaded.isEmpty)
    }
}
