import Foundation
import XCTest
@testable import MKTownEditor

final class UserScriptTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ name: String, _ text: String = "#!/bin/sh\ncat", executable: Bool = true) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: url.path)
        return url
    }

    private func scripts(overrides: [String: ShortcutChord] = [:]) throws -> [UserScript] {
        try UserScript.discover(in: root, overrides: overrides).compactMap {
            guard case .script(let script) = $0 else { return nil }
            return script
        }
    }

    func testDiscoversOnlyVisibleRunnableSourcesInFilenameOrder() throws {
        try write("10) 最後.py")
        try write("2) 整形/大文字 [ctrl+opt+u].sh")
        try write("3) 変換.applescript", "\u{FEFF}-- @input document\nreturn 1", executable: false)
        try write("4) 追加.scpt", "-- @output append\nreturn 2", executable: false)
        try write(".hidden")
        try write(".hiddenFolder/run")
        try write("Ignored.app/Contents/MacOS/run")
        try write("空/readme", executable: false)
        try write("compiled.scpt", "FasdUAS\0binary", executable: false)
        try Data([0xff]).write(to: write("invalid.py"))
        try write("huge", String(repeating: "x", count: 1_048_577))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        let menu = try UserScript.discover(in: root)
        XCTAssertEqual(menu.map { $0.id.lastPathComponent }, ["2) 整形", "3) 変換.applescript", "4) 追加.scpt", "10) 最後.py"])
        guard case let .folder(title, _, children) = menu.first,
              case let .script(child) = children.first else { return XCTFail("Missing submenu") }
        XCTAssertEqual(title, "整形")
        XCTAssertEqual(child.title, "大文字")
        XCTAssertEqual(child.shortcut?.key.character, "u")
        XCTAssertEqual(child.shortcut?.modifiers, [.control, .option])
        let scripts = try scripts()
        XCTAssertEqual(scripts.map(\.isAppleScript), [true, true, false])
        XCTAssertEqual(try scripts.first?.load().input, .document)
        XCTAssertEqual(try scripts.dropFirst().first?.load().output, .append)
    }

    func testShortcutsRespectMenuCommandsOverridesAndEarlierScripts() throws {
        for name in ["a [cmd+q]", "b [cmd+b]", "c [ctrl+y]", "d [opt+j]", "e [Ctrl+Shift+T]", "f [shift+ctrl+t]"] {
            try write(name + ".rb")
        }
        let menu = try scripts(overrides: ["italic": ShortcutChord(key: "y", command: false, control: true)])
        XCTAssertEqual(menu.filter { $0.shortcut != nil }.map(\.title), ["e"])
    }

    func testAllDirectivePairsAndDefaults() throws {
        try write("run")
        let script = try XCTUnwrap(scripts().first)
        for input in UserScript.Input.allCases {
            for output in UserScript.Output.allCases {
                try write("run", "#!/bin/sh\r\n\r\n  # @input \(input.rawValue)\r\n# @output \(output.rawValue)\r\ncat")
                let source = try script.load()
                XCTAssertEqual(source.input, input)
                XCTAssertEqual(source.output, output)
            }
        }
        try write("run", "#!/bin/sh\ncat <<'EOF'\n# @input document\n# @output append\nEOF")
        XCTAssertEqual(try script.load().input, .selection)
        XCTAssertEqual(try script.load().output, .replace)
        for invalid in ["# @input", "# @output unknown", "# @input none document", "# @output append\n# @output discard",
                        "# @event open", "# @event save\n# @output append", "# @event edit\n# @output discard",
                        "# @event open\n# @event save\n# @output discard"] {
            try write("run", invalid)
            XCTAssertThrowsError(try script.load())
        }
    }

    func testApprovalOnlyCoversReviewedBytesAtSamePath() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try write("one")
        try write("two")
        let menu = try scripts()
        let first = try XCTUnwrap(menu.first)
        let reviewed = try first.load()
        XCTAssertFalse(reviewed.isApproved(in: defaults))
        reviewed.approve(in: defaults)
        XCTAssertTrue(try first.load().isApproved(in: defaults))
        XCTAssertFalse(try XCTUnwrap(menu.last).load().isApproved(in: defaults))
        try write("one", "#!/bin/sh\n# @input document\ncat")
        XCTAssertEqual(reviewed.data, Data("#!/bin/sh\ncat".utf8))
        XCTAssertFalse(try first.load().isApproved(in: defaults))
    }

    func testAutomaticExecutionNeedsAnEventAndSeparateApprovalOfTheSameSource() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try write("auto", "#!/bin/sh\n# @event open\n# @output discard\ncat")
        try write("manual")
        let menu = try scripts()
        let script = try XCTUnwrap(menu.first)
        let manual = try XCTUnwrap(menu.last).load()
        manual.approve(in: defaults)
        manual.approveAutomaticExecution(in: defaults)
        let opened = try script.load()
        XCTAssertEqual(opened.event, .open)
        opened.approveAutomaticExecution(in: defaults)
        XCTAssertTrue(UserScript.automaticallyApprovedPaths(in: defaults).isEmpty)
        opened.approve(in: defaults)
        XCTAssertFalse(opened.isAutomaticallyApproved(in: defaults))
        opened.approveAutomaticExecution(in: defaults)
        XCTAssertTrue(try script.load().isAutomaticallyApproved(in: defaults))
        XCTAssertEqual(UserScript.automaticallyApprovedPaths(in: defaults), [script.url.path])
        try write("auto", "#!/bin/sh\n# @event save\n# @output discard\ncat")
        let saved = try script.load()
        XCTAssertEqual(saved.event, .save)
        XCTAssertFalse(saved.isAutomaticallyApproved(in: defaults))
        saved.approve(in: defaults)
        XCTAssertTrue(UserScript.automaticallyApprovedPaths(in: defaults).isEmpty)
        saved.approveAutomaticExecution(in: defaults)
        UserScript.disableAutomaticExecution(in: defaults)
        XCTAssertFalse(saved.isAutomaticallyApproved(in: defaults))
        XCTAssertFalse(saved.isApproved(in: defaults))
        XCTAssertTrue(manual.isApproved(in: defaults))
    }

    func testRechecksPermissionsAndRejectsFileOrFolderReplacedByLink() throws {
        let url = try write("run")
        let target = try write("other/run")
        let script = try XCTUnwrap(scripts().first)
        try write("run", executable: false)
        XCTAssertThrowsError(try script.load())
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertThrowsError(try script.load())
        XCTAssertTrue(try scripts().isEmpty)

        let directory = root.appendingPathComponent("folder")
        try write("folder/run")
        guard case let .folder(_, _, items) = try UserScript.discover(in: root).first,
              case let .script(child) = items.first else { return XCTFail("Missing submenu") }
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: target.deletingLastPathComponent())
        XCTAssertThrowsError(try child.load())
        XCTAssertTrue(try UserScript.discover(in: directory).isEmpty)
    }
}
