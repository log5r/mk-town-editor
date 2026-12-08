import Foundation
import XCTest
@testable import MKTownEditor

final class WorkspaceWikiLinksTests: XCTestCase {
    func testIndexedResolutionCanonicalizesDocumentsOnceAndPreservesAmbiguity() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki")
        let documents = [root.appendingPathComponent("a/Note.md"), root.appendingPathComponent("b/Note.md"),
                         root.appendingPathComponent("Unique.md")]
        var calls = 0
        let index = WorkspaceDocumentIndex(documents: documents) { url in
            calls += 1
            return url.standardizedFileURL
        }
        for _ in 0..<100 {
            XCTAssertEqual(WorkspaceWikiLinks.resolve("Note", from: documents[0], index: index), documents[0])
            XCTAssertNil(WorkspaceWikiLinks.resolve("Note", from: root.appendingPathComponent("other.md"), index: index))
            XCTAssertEqual(WorkspaceWikiLinks.resolve("../Unique", from: documents[0], index: index), documents[2])
            XCTAssertEqual(WorkspaceWikiLinks.target(for: documents[2], from: documents[0], index: index), "Unique")
        }
        XCTAssertEqual(calls, documents.count)
    }

    func testParsingExcludesCodeFrontMatterAndEscapes() {
        let source = "---\ntitle: [[hidden]]\n---\n[[ノート|表示]] `[[code]]`\\[[escaped]]\n```\n[[block]]\n```"
        let links = WorkspaceWikiLinks.links(in: source)
        XCTAssertEqual(links.map(\.target), ["ノート"])
        XCTAssertEqual(links.first?.alias, "表示")
        XCTAssertEqual((source as NSString).substring(with: links[0].range), "[[ノート|表示]]")
    }

    func testTableAliasEscapeBelongsToTheSeparator() throws {
        let table = #"""
        | Link |
        | --- |
        | [[Note\|Alias]] |

        [[Note\|Alias]]
        """#
        let links = WorkspaceWikiLinks.links(in: table)
        XCTAssertEqual(links.map(\.target), ["Note", #"Note\"#])
        let link = try XCTUnwrap(links.first)
        XCTAssertEqual(link.alias, "Alias")
        XCTAssertEqual((table as NSString).substring(with: link.targetRange), "Note")
        XCTAssertEqual((table as NSString).substring(with: link.range), #"[[Note\|Alias]]"#)
    }

    func testSameNameResolutionRequiresUniqueTitleUnlessRelativePathMatches() {
        let root = URL(fileURLWithPath: "/tmp/wiki-resolution")
        let current = root.appendingPathComponent("index.md")
        let one = root.appendingPathComponent("one/Note.md")
        let two = root.appendingPathComponent("two/Note.md")
        XCTAssertNil(WorkspaceWikiLinks.resolve("Note", from: current, documents: [one, two]))
        XCTAssertEqual(WorkspaceWikiLinks.resolve("one/Note", from: current,
            documents: [one, two]), one)
        XCTAssertEqual(WorkspaceWikiLinks.resolve("Note", from: one,
            documents: [one, two]), one)
        XCTAssertNil(WorkspaceWikiLinks.resolve("https://example.com", from: current,
            documents: [one]))
    }

    func testExactMatchesAnywhereTakePriorityOverCaseInsensitiveMatchesNearby() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki-priority")
        let current = root.appendingPathComponent("local/Index.md")
        let local = root.appendingPathComponent("local/Mynote.md")
        let remote = root.appendingPathComponent("other/MyNote.md")
        let index = WorkspaceDocumentIndex(documents: [current, local, remote], root: root)

        XCTAssertEqual(index.resolveWikiLink(" MyNote ", from: current), .resolved(remote))
        XCTAssertEqual(index.resolveWikiLink("MyNote.md", from: current), .resolved(remote))
        XCTAssertEqual(index.resolveWikiLink("MYNOTE", from: current), .resolved(local))
        XCTAssertEqual(index.resolveWikiLink("myNote.MD", from: current), .resolved(local))
    }

    func testReportsAmbiguityAtTheBestMatchingPriority() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki-ambiguity")
        let current = root.appendingPathComponent("Index.md")
        let a = root.appendingPathComponent("a/Note.md")
        let b = root.appendingPathComponent("b/Note.md")
        let c = root.appendingPathComponent("c/NOTE.md")
        let index = WorkspaceDocumentIndex(documents: [c, b, a], root: root)

        XCTAssertEqual(index.resolveWikiLink("Note", from: current), .ambiguous([a, b]))
        XCTAssertEqual(index.resolveWikiLink("note", from: current), .ambiguous([a, b, c]))
        XCTAssertEqual(index.resolveWikiLink("Note", from: a), .resolved(a))
        XCTAssertEqual(index.resolveWikiLink("note", from: c), .resolved(c))
    }

    func testDottedTitlesAndExplicitDocumentExtensions() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki-extensions")
        let current = root.appendingPathComponent("Index.md")
        let md = root.appendingPathComponent("会議 分科.1.md")
        let text = root.appendingPathComponent("会議 分科.1.txt")
        let index = WorkspaceDocumentIndex(documents: [text, md], root: root)

        XCTAssertEqual(index.resolveWikiLink("会議 分科.1", from: current), .ambiguous([md, text]))
        XCTAssertEqual(index.resolveWikiLink("会議 分科.1.md", from: current), .resolved(md))
        XCTAssertEqual(index.resolveWikiLink("会議 分科.1.TXT", from: current), .resolved(text))
        let target = WorkspaceWikiLinks.target(for: md, from: current, index: index)
        XCTAssertEqual(target, "./会議 分科.1.md")
        XCTAssertEqual(index.resolveWikiLink(target, from: current), .resolved(md))
    }

    func testRelativePathUsesOnlyTheRequestedDirectoryInScope() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki-relative")
        let current = root.appendingPathComponent("sub/Index.md")
        let parentNote = root.appendingPathComponent("Note.md")
        let nestedNote = root.appendingPathComponent("sub/Other/Note.md")
        let outside = root.deletingLastPathComponent().appendingPathComponent("Outside.md")
        let index = WorkspaceDocumentIndex(documents: [parentNote, nestedNote, outside], root: root)

        XCTAssertEqual(index.resolveWikiLink("../Note", from: current), .resolved(parentNote))
        XCTAssertEqual(index.resolveWikiLink("other/note", from: current), .resolved(nestedNote))
        XCTAssertEqual(index.resolveWikiLink("./Note", from: current), .missing)
        XCTAssertEqual(index.resolveWikiLink("../../Outside", from: current), .missing)
        XCTAssertEqual(index.resolveWikiLink("Outside", from: current), .missing)
    }

    func testStandaloneLookupIndexesSiblingsAndOnlyExplicitSubfolders() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let directory = root.appendingPathComponent("documents")
        let nested = directory.appendingPathComponent("Sub")
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("Index.md")
        let sibling = directory.appendingPathComponent("Mynote.md")
        let nestedNote = nested.appendingPathComponent("Note.md")
        let outside = root.appendingPathComponent("Outside.md")
        for document in [source, sibling, nestedNote, outside] {
            try Data().write(to: document)
        }
        try manager.createSymbolicLink(at: directory.appendingPathComponent("Shortcut.md"),
                                       withDestinationURL: outside)
        try manager.createSymbolicLink(at: directory.appendingPathComponent("Shortcut"),
                                       withDestinationURL: root)

        let index = try WorkspaceDocumentIndex(siblingsOf: source)
        XCTAssertEqual(index.resolveWikiLink(" MyNote ", from: source),
            .resolved(sibling.resolvingSymlinksInPath().standardizedFileURL))
        XCTAssertEqual(index.resolveWikiLink("Note", from: source), .missing)
        XCTAssertEqual(index.resolveWikiLink("Shortcut", from: source), .missing)
        for target in ["../Outside", "Shortcut/Outside", "Missing/Note"] {
            let scoped = try WorkspaceDocumentIndex(siblingsOf: source, target: target)
            XCTAssertEqual(scoped.resolveWikiLink(target, from: source), .missing)
        }
        let target = "sub/note"
        let scoped = try WorkspaceDocumentIndex(siblingsOf: source, target: target)
        XCTAssertEqual(scoped.resolveWikiLink(target, from: source),
            .resolved(nestedNote.resolvingSymlinksInPath().standardizedFileURL))
        try manager.removeItem(at: sibling)
        XCTAssertEqual(try WorkspaceDocumentIndex(siblingsOf: source)
            .resolveWikiLink("MyNote", from: source), .missing)
    }

    func testInsertCompletesExistingAndConvertsToMarkdown() throws {
        let root = URL(fileURLWithPath: "/tmp/wiki-convert")
        let current = root.appendingPathComponent("index.md")
        let target = root.appendingPathComponent("note file.md")
        let source = "[[draft|表示]]"
        let edit = try XCTUnwrap(WorkspaceWikiLinks.insertion(in: source,
            selection: NSRange(location: 4, length: 0), target: "note file"))
        XCTAssertEqual(edit.applying(to: source), "[[note file|表示]]")
        let converted = try XCTUnwrap(WorkspaceWikiLinks.conversion(in: edit.applying(to: source),
            selection: NSRange(location: 4, length: 0), documentURL: current,
            documents: [current, target]))
        XCTAssertEqual(converted.applying(to: edit.applying(to: source)),
            "[表示](note%20file.md)")
        XCTAssertNil(WorkspaceWikiLinks.insertion(in: "bad|alias",
            selection: NSRange(location: 0, length: 9), target: "note"))
    }

    func testRenameRewritesOnlyResolvedWikiLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("before.md")
        let new = root.appendingPathComponent("after.md")
        let referring = root.appendingPathComponent("index.md")
        try "body".write(to: old, atomically: true, encoding: .utf8)
        let protected = #"`[[before]]` \[[before]] $[[before]]$"# + "\n\n$$\n[[before]]\n$$"
        try "[[Before|label]] \(protected)".write(to: referring, atomically: true, encoding: .utf8)
        let plan = try WorkspaceFileOperations.planMove(source: old, destination: new, root: root)
        XCTAssertEqual(plan.changedLinks, 1)
        try plan.apply()
        XCTAssertEqual(try String(contentsOf: referring, encoding: .utf8), "[[after|label]] \(protected)")
    }

    func testRenameKeepsEscapedSeparatorAndAliasInTable() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("before.md")
        let new = root.appendingPathComponent("after.md")
        let referring = root.appendingPathComponent("index.md")
        try Data().write(to: old)
        let original = #"""
        | Link |
        | --- |
        | [[Before\|Alias]] |
        """#
        try original.write(to: referring, atomically: true, encoding: .utf8)

        let plan = try WorkspaceFileOperations.planMove(source: old, destination: new, root: root)
        XCTAssertEqual(plan.changedLinks, 1)
        try plan.apply()
        XCTAssertEqual(try String(contentsOf: referring, encoding: .utf8),
            original.replacingOccurrences(of: "Before", with: "after"))
    }

    func testWikiLinkAppearsInBacklinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("note.md")
        let source = root.appendingPathComponent("index.md")
        try "note".write(to: target, atomically: true, encoding: .utf8)
        try "[[Note]]\n`[[note]]`".write(to: source, atomically: true, encoding: .utf8)
        let index = try WorkspaceFileIndex.scan(root: root)
        let backlinks = try WorkspaceBacklinkIndex.scan(root: root, targetURL: target,
            nodes: index.nodes, openBuffers: [:])
        XCTAssertEqual(backlinks.backlinks.count, 1)
        XCTAssertEqual(backlinks.backlinks.first?.excerpt, "[[Note]]")
    }

    @MainActor
    func testSheetLinkTargetIgnoresIndexBuiltFromAnOlderDocumentList() {
        let root = URL(fileURLWithPath: "/private/tmp/wiki-sheet-index")
        let current = root.appendingPathComponent("doc.md")
        let plan = root.appendingPathComponent("notes/plan.md")
        let added = root.appendingPathComponent("other/plan.md")
        let before = [current, plan], after = [current, plan, added]
        let stale = WorkspaceDocumentIndex(documents: before)
        XCTAssertEqual(WorkspaceWikiLinkSheet.linkTarget(for: plan, from: current, documents: before,
            cachedIndex: stale, indexedDocuments: before), "plan")
        let target = WorkspaceWikiLinkSheet.linkTarget(for: plan, from: current, documents: after,
            cachedIndex: stale, indexedDocuments: before)
        XCTAssertEqual(target, "notes/plan", "a second plan.md appeared, so the bare title is ambiguous")
        XCTAssertEqual(WorkspaceWikiLinks.resolve(target, from: current,
            index: WorkspaceDocumentIndex(documents: after)), plan)
    }
}
