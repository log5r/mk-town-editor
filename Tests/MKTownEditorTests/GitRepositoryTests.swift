import Foundation
import SwiftUI
import XCTest
@testable import MKTownEditor

final class GitRepositoryTests: XCTestCase {
    func testReadsStatusDiffHistoryAndOldVersionWithoutShell() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        let document = folder.appendingPathComponent("note; touch should-not-exist.md")
        try "old\n".write(to: document, atomically: true, encoding: .utf8)
        try git(["add", "--", document.lastPathComponent], in: folder)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "commit", "--quiet", "-m", "Initial"], in: folder)
        try "new\n".write(to: document, atomically: true, encoding: .utf8)

        let snapshot = try GitRepository.load(for: document)
        XCTAssertEqual(snapshot.rootURL, folder.standardizedFileURL)
        XCTAssertEqual(snapshot.relativePath, document.lastPathComponent)
        XCTAssertTrue(snapshot.status.contains("note; touch should-not-exist.md"))
        XCTAssertTrue(snapshot.diff.contains("-old"))
        XCTAssertTrue(snapshot.diff.contains("+new"))
        XCTAssertEqual(snapshot.history.count, 1)
        XCTAssertEqual(snapshot.history[0].subject, "Initial")
        XCTAssertEqual(try GitRepository.content(of: snapshot.history[0], in: snapshot), "old\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("should-not-exist.md").path))
    }

    func testRejectsFilesOutsideGitAndUnlistedRevisions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertThrowsError(try GitRepository.load(for: folder.appendingPathComponent("note.md")))
        try git(["init", "--quiet"], in: folder)
        let document = folder.appendingPathComponent("note.md")
        try "body".write(to: document, atomically: true, encoding: .utf8)
        let snapshot = try GitRepository.load(for: document)
        XCTAssertTrue(snapshot.history.isEmpty)
        XCTAssertThrowsError(try GitRepository.content(of:
            GitRevision(hash: String(repeating: "a", count: 40), shortHash: "aaaa", subject: "Fake"),
            in: snapshot))
    }

    func testDocumentsReachedThroughSymbolicLinksAreFoundInTheirRepository() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("repository")
        let chapters = folder.appendingPathComponent("book/chapters")
        try FileManager.default.createDirectory(at: chapters, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        try "body\n".write(to: chapters.appendingPathComponent("one.md"), atomically: true, encoding: .utf8)
        try git(["add", "--", "book/chapters/one.md"], in: folder)
        try git(["commit", "--quiet", "-m", "Add chapter"], in: folder)
        let link = base.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let linkedChapters = base.appendingPathComponent("chapters-link")
        try FileManager.default.createSymbolicLink(at: linkedChapters, withDestinationURL: chapters)

        for document in [link.appendingPathComponent("book/chapters/one.md"),
                         linkedChapters.appendingPathComponent("one.md")] {
            let snapshot = try GitRepository.load(for: document)
            XCTAssertEqual(snapshot.relativePath, "book/chapters/one.md")
            XCTAssertEqual(snapshot.history.first?.subject, "Add chapter")
            XCTAssertEqual(try GitRepository.content(of: snapshot.history[0], in: snapshot), "body\n")
        }
    }

    func testHistoricalFileUsesSameEncodingDetectionAsTheEditor() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        let file = folder.appendingPathComponent("legacy.md")
        try XCTUnwrap("旧版の日本語\r\n".data(using: .shiftJIS)).write(to: file)
        try git(["add", "--", "legacy.md"], in: folder)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "commit", "--quiet", "-m", "Initial"], in: folder)
        let snapshot = try GitRepository.load(for: file)
        XCTAssertEqual(try GitRepository.content(of: XCTUnwrap(snapshot.history.first), in: snapshot), "旧版の日本語\n")
    }

    func testOversizedDocumentDiffDoesNotBlockAnotherCommit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        let document = folder.appendingPathComponent("large.md")
        let other = folder.appendingPathComponent("small.md")
        try "old".write(to: document, atomically: true, encoding: .utf8)
        try "old".write(to: other, atomically: true, encoding: .utf8)
        try git(["add", "--", "large.md", "small.md"], in: folder)
        try git(["commit", "--quiet", "-m", "Base"], in: folder)
        try Data(repeating: 65, count: 4_000_000).write(to: document)
        try "new".write(to: other, atomically: true, encoding: .utf8)

        let status = try GitRepository.commitStatus(for: document)
        let root = status.rootURL
        let entries = status.entries
        XCTAssertEqual(entries.map(\.path), ["large.md", "small.md"])
        XCTAssertThrowsError(try GitRepository.diff(for: "large.md", in: root, staged: false)) { error in
            guard case GitRepositoryError.tooLarge = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(try GitRepository.diff(for: "small.md", in: root, staged: false).contains("+new"))
        try GitRepository.stage(["small.md"], in: root)
        XCTAssertTrue(try GitRepository.diff(for: "small.md", in: root, staged: true).contains("+new"))
        try GitRepository.commit(message: "Update small", reviewed: GitRepository.commitStatus(for: document))
        XCTAssertEqual(try GitRepository.commitStatus(for: document).entries.map(\.path), ["large.md"])
    }

    func testStagesUnstagesAndCommitsOnlyReviewedIndex() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        let first = folder.appendingPathComponent("first.md")
        let second = folder.appendingPathComponent("second.md")
        try "old".write(to: first, atomically: true, encoding: .utf8)
        try "old".write(to: second, atomically: true, encoding: .utf8)
        try git(["add", "--", "first.md", "second.md"], in: folder)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "commit", "--quiet", "-m", "Base"], in: folder)
        try "new".write(to: first, atomically: true, encoding: .utf8)
        try "new".write(to: second, atomically: true, encoding: .utf8)
        try GitRepository.stage(["first.md"], in: folder)
        XCTAssertTrue(try GitRepository.diff(for: "first.md", in: folder, staged: true).contains("+new"))
        XCTAssertTrue(try GitRepository.diff(for: "second.md", in: folder, staged: true).isEmpty)
        try GitRepository.unstage(["first.md"], in: folder)
        XCTAssertFalse(try GitRepository.statusEntries(in: folder).contains(where: \.isStaged))
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        try GitRepository.stage(["first.md"], in: folder)
        try GitRepository.commit(message: "Update first", reviewed: GitRepository.commitStatus(for: first))
        let entries = try GitRepository.statusEntries(in: folder)
        XCTAssertEqual(entries.map(\.path), ["second.md"])
        XCTAssertFalse(entries[0].isStaged)
        XCTAssertEqual(try GitRepository.load(for: first).history.first?.subject, "Update first")
    }

    func testCommitRequiresReviewAfterExternalIndexChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        let first = folder.appendingPathComponent("first.md")
        let second = folder.appendingPathComponent("second.md")
        try "one".write(to: first, atomically: true, encoding: .utf8)
        try "two".write(to: second, atomically: true, encoding: .utf8)
        try git(["add", "first.md"], in: folder)

        func assertStale(_ reviewed: GitCommitStatus) throws {
            XCTAssertThrowsError(try GitRepository.commit(message: "Unexpected", reviewed: reviewed)) { error in
                guard case GitRepositoryError.staleIndex = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertTrue(try GitRepository.load(for: first).history.isEmpty)
        }

        let oneFile = try GitRepository.commitStatus(for: first)
        try git(["add", "second.md"], in: folder)
        try assertStale(oneFile)

        let both = try GitRepository.commitStatus(for: first)
        try git(["rm", "--cached", "second.md"], in: folder)
        try assertStale(both)

        let before = try GitRepository.commitStatus(for: first)
        try "new".write(to: first, atomically: true, encoding: .utf8)
        try git(["add", "first.md"], in: folder)
        let after = try GitRepository.commitStatus(for: first)
        XCTAssertEqual(before.entries, after.entries)
        XCTAssertThrowsError(try GitRepository.diff(for: "first.md", reviewing: before, staged: true)) { error in
            guard case GitRepositoryError.staleIndex = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(try GitRepository.diff(for: "first.md", reviewing: after, staged: true).contains("+new"))
        try assertStale(before)

        try "unstaged".write(to: first, atomically: true, encoding: .utf8)
        try GitRepository.commit(message: "Reviewed", reviewed: after)
        let snapshot = try GitRepository.load(for: first)
        XCTAssertEqual(try GitRepository.content(of: XCTUnwrap(snapshot.history.first), in: snapshot), "new")
    }

    func testBracketedPathSelectsOnlyTheNamedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        let selected = "note[1].md"
        let other = "note1.md"
        let document = folder.appendingPathComponent(selected)
        let sibling = folder.appendingPathComponent(other)
        try "base\n".write(to: document, atomically: true, encoding: .utf8)
        try "base\n".write(to: sibling, atomically: true, encoding: .utf8)
        try git(["add", "."], in: folder)
        try GitRepository.unstage([selected], in: folder)
        XCTAssertEqual(try GitRepository.statusEntries(in: folder).filter(\.isStaged).map(\.path), [other])
        try git(["add", "."], in: folder)
        try git(["commit", "--quiet", "-m", "Base"], in: folder)
        try "sibling\n".write(to: sibling, atomically: true, encoding: .utf8)
        try git(["commit", "--quiet", "-am", "Sibling only"], in: folder)
        try "selected edit\n".write(to: document, atomically: true, encoding: .utf8)
        try "other edit\n".write(to: sibling, atomically: true, encoding: .utf8)

        let snapshot = try GitRepository.load(for: document)
        XCTAssertEqual(snapshot.history.map(\.subject), ["Base"])
        XCTAssertTrue(snapshot.diff.contains("+selected edit"))
        XCTAssertFalse(snapshot.diff.contains("+other edit"))
        XCTAssertEqual(try GitRepository.diff(for: selected, in: folder, staged: false), snapshot.diff)

        try GitRepository.stage([selected], in: folder)
        XCTAssertEqual(try GitRepository.statusEntries(in: folder).filter(\.isStaged).map(\.path), [selected])
        try GitRepository.stage([other], in: folder)
        XCTAssertEqual(try GitRepository.diff(for: selected, in: folder, staged: true), snapshot.diff)
        try GitRepository.unstage([selected], in: folder)
        XCTAssertEqual(try GitRepository.statusEntries(in: folder).filter(\.isStaged).map(\.path), [other])
    }

    func testCommitRunsRepositoryHooksAndReportsTheirRejection() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        let note = folder.appendingPathComponent("note.md")
        let hook = folder.appendingPathComponent(".git/hooks/pre-commit")
        // Long output on standard error must not hide the hook's verdict.
        try """
        #!/bin/sh
        cat > /dev/null
        yes noise | head -n 5000 >&2
        if [ -e "$(git rev-parse --show-toplevel)/allow" ]; then exit 0; fi
        echo "pre-commit: lint failed" >&2
        exit 1
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try "body".write(to: folder.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try GitRepository.stage(["note.md"], in: folder)

        XCTAssertThrowsError(try GitRepository.commit(message: "Add note", reviewed: GitRepository.commitStatus(for: note))) { error in
            XCTAssertTrue(error.localizedDescription.contains("pre-commit: lint failed"), "\(error)")
        }
        XCTAssertTrue(try GitRepository.statusEntries(in: folder).contains(where: \.isStaged))

        try GitRepository.commit(message: "Skip hooks", reviewed: GitRepository.commitStatus(for: note), runsHooks: false)
        XCTAssertEqual(try GitRepository.load(for: folder.appendingPathComponent("note.md")).history.first?.subject,
                       "Skip hooks")
        try "changed".write(to: folder.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try GitRepository.stage(["note.md"], in: folder)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("allow").path, contents: nil)
        try GitRepository.stage(["allow"], in: folder)
        try GitRepository.commit(message: "Add note", reviewed: GitRepository.commitStatus(for: note))
        XCTAssertEqual(try GitRepository.load(for: folder.appendingPathComponent("note.md")).history.first?.subject,
                       "Add note")
    }

    func testCommitSkipsAllHooksWithoutChangingConfiguredHooksPath() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hooks = folder.appendingPathComponent(".git/custom-hooks")
        let log = folder.appendingPathComponent(".git/hook-log")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: false)
        try git(["config", "core.hooksPath", hooks.path], in: folder)
        let names = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"]
        for name in names {
            let hook = hooks.appendingPathComponent(name)
            try "#!/bin/sh\necho \(name) >> .git/hook-log\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }

        let note = folder.appendingPathComponent("note.md")
        for enabled in [false, true] {
            let message = enabled ? "Run hooks" : "Skip hooks"
            try message.write(to: folder.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
            try GitRepository.stage(["note.md"], in: folder)
            try GitRepository.commit(message: message, reviewed: GitRepository.commitStatus(for: note), runsHooks: enabled)
            if enabled {
                let recorded = try String(contentsOf: log, encoding: .utf8)
                XCTAssertEqual(recorded.split(separator: "\n").map(String.init), names)
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
            }
        }
    }

    func testHooksFindHomebrewToolsWhenOpenedFromFinder() {
        let environment = GitRepository.environment(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/x"])
        XCTAssertEqual(environment["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin")
        XCTAssertEqual(environment["GIT_TERMINAL_PROMPT"], "0")
        XCTAssertEqual(environment["HOME"], "/Users/x")
        XCTAssertEqual(GitRepository.environment(["PATH": "/opt/homebrew/bin:/usr/bin"])["PATH"],
                       "/opt/homebrew/bin:/usr/bin:/opt/homebrew/sbin:/usr/local/bin")
    }

    func testStagedChangesCanBeCommittedWithoutSelectingThemAgain() {
        let staged = GitStatusEntry(path: "a.md", indexStatus: "M", worktreeStatus: " ")
        let unstaged = GitStatusEntry(path: "b.md", indexStatus: " ", worktreeStatus: "M")
        let conflict = GitStatusEntry(path: "c.md", indexStatus: "U", worktreeStatus: "U")
        XCTAssertTrue(GitCommitSheet.canCommit(entries: [staged, unstaged], message: "Update"))
        XCTAssertFalse(GitCommitSheet.canCommit(entries: [staged], message: " \n"))
        XCTAssertFalse(GitCommitSheet.canCommit(entries: [unstaged], message: "Update"))
        XCTAssertFalse(GitCommitSheet.canCommit(entries: [staged, conflict], message: "Update"))
    }

    func testConflictStatusIsSeparatedFromOrdinaryStage() {
        let entries = GitRepository.parseStatus("UU conflict.md\0 M normal.md\0")
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries[0].isConflicted)
        XCTAssertFalse(entries[0].isStaged)
        XCTAssertFalse(entries[1].isConflicted)
        XCTAssertFalse(entries[1].isStaged)
    }

    func testConflictRequiresSavedResolutionBeforeStaging() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try git(["init", "--quiet"], in: folder)
        try git(["config", "user.name", "Test"], in: folder)
        try git(["config", "user.email", "test@example.invalid"], in: folder)
        let path = "note[1].md"
        let file = folder.appendingPathComponent(path)
        let sibling = folder.appendingPathComponent("note1.md")
        try "base\n".write(to: sibling, atomically: true, encoding: .utf8)
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "."], in: folder)
        try git(["commit", "--quiet", "-m", "Base"], in: folder)
        try git(["checkout", "--quiet", "-b", "side"], in: folder)
        try "side\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["commit", "--quiet", "-am", "Side"], in: folder)
        try git(["checkout", "--quiet", "-"], in: folder)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["commit", "--quiet", "-am", "Main"], in: folder)
        try git(["merge", "side"], in: folder, expectedStatus: 1)
        XCTAssertTrue(try GitRepository.statusEntries(in: folder)[0].isConflicted)
        XCTAssertThrowsError(try GitRepository.stage([path], in: folder))
        XCTAssertThrowsError(try GitRepository.stageResolvedConflict(path, in: folder))
        try "other edit\n".write(to: sibling, atomically: true, encoding: .utf8)
        try XCTUnwrap("解決済み\n".data(using: .shiftJIS)).write(to: file)
        try GitRepository.stageResolvedConflict(path, in: folder)
        let entries = try GitRepository.statusEntries(in: folder)
        XCTAssertFalse(entries.contains(where: \.isConflicted))
        XCTAssertEqual(entries.filter(\.isStaged).map(\.path), [path])
    }

    private func git(_ arguments: [String], in folder: URL, expectedStatus: Int32 = 0) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, expectedStatus, "git \(arguments) failed")
    }

    func testDiffPresentationColorsChangedLinesWithoutPerLineViews() {
        let diff = "diff --git a/a.md b/a.md\n--- a/a.md\n+++ b/a.md\n@@ -1,2 +1,2 @@\n-古い行\n+新しい行🙂\n 文脈\n"
        let presentation = GitDiffPresentation(diff)
        let text = presentation.text as NSString
        XCTAssertEqual(presentation.text, diff)
        XCTAssertEqual(presentation.totalLines, 7)
        XCTAssertFalse(presentation.isTruncated)
        XCTAssertEqual(presentation.deletions.map(text.substring(with:)), ["-古い行"])
        XCTAssertEqual(presentation.additions.map(text.substring(with:)), ["+新しい行🙂"])
        let plain = GitDiffPresentation("- list item\n+ plus", highlightsChanges: false)
        XCTAssertTrue(plain.additions.isEmpty && plain.deletions.isEmpty)
        XCTAssertEqual(GitDiffPresentation("").totalLines, 0)
    }

    func testLargeDiffIsTruncatedUntilFullDisplayIsRequested() {
        let diff = (0..<60_000).map { $0.isMultiple(of: 2) ? "+added \($0)" : "-removed \($0)" }
            .joined(separator: "\n")
        let start = Date()
        let truncated = GitDiffPresentation(diff)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(truncated.isTruncated)
        XCTAssertEqual(truncated.totalLines, 60_000)
        XCTAssertEqual(truncated.shownLines, GitDiffPresentation.defaultLineLimit)
        XCTAssertEqual(truncated.additions.count + truncated.deletions.count, GitDiffPresentation.defaultLineLimit)
        XCTAssertTrue(truncated.text.hasSuffix("-removed \(GitDiffPresentation.defaultLineLimit - 1)\n"))
        let full = GitDiffPresentation(diff, lineLimit: nil)
        XCTAssertFalse(full.isTruncated)
        XCTAssertEqual(full.text, diff)
        XCTAssertEqual(full.additions.count, 30_000)
    }
}


@MainActor
final class GitDiffViewTests: XCTestCase {
    func testLargeDiffLaysOutWithoutBuildingRowViews() throws {
        let diff = (0..<60_000).map { "+line \($0) " + String(repeating: "x", count: 40) }.joined(separator: "\n")
        let host = NSHostingView(rootView: GitDiffView(diff: diff, placeholder: "")
            .frame(width: 600, height: 400))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let start = Date()
        host.layoutSubtreeIfNeeded()
        host.display()
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        let textView = try XCTUnwrap(Self.textView(in: host))
        XCTAssertEqual(textView.string.split(separator: "\n").count, GitDiffPresentation.defaultLineLimit)
        XCTAssertEqual(textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       .systemGreen)
    }

    private static func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }
}
