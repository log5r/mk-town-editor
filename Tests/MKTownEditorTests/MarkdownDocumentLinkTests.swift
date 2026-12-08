import Foundation
import XCTest
@testable import MKTownEditor

final class MarkdownDocumentLinkTests: XCTestCase {
    @MainActor
    func testSearchPositionIsDeliveredOnlyToMatchingDocument() {
        let navigation = DocumentLinkNavigation()
        let target = URL(fileURLWithPath: "/tmp/result.md")
        let other = URL(fileURLWithPath: "/tmp/other.md")
        let range = NSRange(location: 12, length: 4)
        navigation.requestPosition(in: target, range: range)
        XCTAssertNil(navigation.takePosition(for: other))
        XCTAssertEqual(navigation.takePosition(for: target.resolvingSymlinksInPath()), range)
        XCTAssertNil(navigation.takePosition(for: target))
    }

    func testWikiLinkFailuresPreserveTheSourceAndNeverCreateNotes() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("Index.md")
        let contents = Data("[[ Note ]]".utf8)
        try contents.write(to: source)
        let a = root.appendingPathComponent("a/Note.md")
        let b = root.appendingPathComponent("b/Note.md")
        for note in [a, b] {
            try manager.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: note)
        }
        let index = WorkspaceDocumentIndex(documents: [source, a, b], root: root)
        func check(_ target: String, sourceURL: URL?, error: PreviewWikiLinkError) {
            XCTAssertThrowsError(try PreviewWikiLinkDestination.resolve(target, from: sourceURL,
                workspaceIndex: index, root: root)) { XCTAssertEqual($0 as? PreviewWikiLinkError, error) }
        }
        check("Note", sourceURL: nil, error: .unsaved)
        check("Note", sourceURL: source, error: .ambiguous("Note", ["a/Note.md", "b/Note.md"]))
        try manager.removeItem(at: a)
        check("a/Note", sourceURL: source, error: .missing("a/Note"))
        check("../Outside", sourceURL: source, error: .missing("../Outside"))
        XCTAssertFalse(manager.fileExists(atPath: a.path))
        try manager.createSymbolicLink(at: a, withDestinationURL: b)
        check("a/Note", sourceURL: source, error: .missing("a/Note"))
        XCTAssertEqual(try Data(contentsOf: source), contents)
    }

    func testRelativeMarkdownLinkResolvesAgainstCurrentDocument() {
        let context = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/book/chapters/current.md"))
        let link = MarkdownDocumentLink(url: URL(string: "../intro/first%20draft.md#%E6%A6%82%E8%A6%81")!,
                                        context: context)
        XCTAssertEqual(link?.fileURL.path, "/tmp/book/intro/first draft.md")
        XCTAssertEqual(link?.fragment, "概要")
    }

    func testOnlyRelativeMarkdownDocumentsAreHandled() {
        let context = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/current.md"))
        for value in ["https://example.com/doc.md", "#heading", "image.png", "/tmp/doc.md",
                      "file:///tmp/doc.md"] {
            XCTAssertNil(MarkdownDocumentLink(url: URL(string: value)!, context: context), value)
        }
        XCTAssertEqual(MarkdownDocumentLink(url: URL(string: "README.MARKDOWN")!, context: context)?
            .fileURL.path, "/tmp/README.MARKDOWN")
        XCTAssertNil(MarkdownDocumentLink(url: URL(string: "README.md")!,
                                          context: DocumentContext(fileURL: nil)))
    }

    @MainActor
    func testRenderedRelativeLinkCanBeResolved() {
        let rendered = MarkdownRenderer.render("[next](next.md#section)")
        let url = rendered.attribute(.link, at: 0, effectiveRange: nil) as? URL
        let context = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/current.md"))
        XCTAssertEqual(url.flatMap { MarkdownDocumentLink(url: $0, context: context) }?.fileURL.path,
                       "/tmp/next.md")
    }
}

@MainActor
final class DocumentLinkNavigationTests: XCTestCase {
    func testPendingFragmentIsConsumedOnlyByTargetDocument() {
        let context = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/source.md"))
        let link = MarkdownDocumentLink(url: URL(string: "target.md#heading")!, context: context)!
        let navigation = DocumentLinkNavigation()
        navigation.request(link)

        XCTAssertNil(navigation.take(for: URL(fileURLWithPath: "/tmp/source.md")))
        XCTAssertEqual(navigation.take(for: link.fileURL), "heading")
        XCTAssertNil(navigation.pending)
        XCTAssertNil(navigation.take(for: link.fileURL))
    }

    func testFailedOpenCancelsOnlyMatchingRequest() {
        let context = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/source.md"))
        let link = MarkdownDocumentLink(url: URL(string: "target.md#heading")!, context: context)!
        let navigation = DocumentLinkNavigation()
        navigation.request(link)
        navigation.cancel(for: URL(fileURLWithPath: "/tmp/other.md"))
        XCTAssertNotNil(navigation.pending)
        navigation.cancel(for: link.fileURL)
        XCTAssertNil(navigation.pending)
    }
}
