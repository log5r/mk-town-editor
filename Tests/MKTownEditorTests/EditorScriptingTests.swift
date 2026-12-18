import AppKit
import OSAKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorScriptingTests: XCTestCase {
    #if !SWIFT_PACKAGE
    /// The Xcode test host has the application's Info.plist and scripting dictionary.
    /// Address only our own process and our own temporary editor, even if another copy is running.
    func testAppDictionaryReceivesAppleScriptAndJavaScriptCommands() throws {
        let model = MarkdownEditorModel()
        let view = NSTextView()
        model.connect(view)
        let registration = ScriptEditorRegistration.RegistrationView(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = registration
        defer {
            window.contentView = nil
            model.disconnect(view)
        }
        let id = registration.editor.id.uuidString
        let appleScript = try XCTUnwrap(NSAppleScript(source: """
            using terms from application "\(Bundle.main.bundlePath)"
                tell current application
                    set d to document id "\(id)"
                    set text of d to "Hello" & linefeed & "World"
                    set selection range of d to {0, 5}
                    set selection of d to "こんにちは"
                    go to line d at 2
                    get line text of d
                end tell
            end using terms from
            """))
        var error: NSDictionary?
        let line = appleScript.executeAndReturnError(&error)
        XCTAssertNil(error)
        XCTAssertEqual(line.stringValue, "World")
        XCTAssertEqual(view.string, "こんにちは\nWorld")

        let javaScript = OSAScript(source: """
            const d = Application.currentApplication().documents.byId("\(id)");
            d.findText({matching: "World"});
            d.replaceText({matching: d.selection(), using: "世界"});
            d.text();
            """, language: try XCTUnwrap(OSALanguage(forName: "JavaScript")))
        let result = javaScript.executeAndReturnError(&error)
        XCTAssertNil(error)
        XCTAssertEqual(result?.stringValue, "こんにちは\n世界")
        XCTAssertEqual(view.string, result?.stringValue)
    }
    #endif

    private func command(_ arguments: [String: Any]) throws -> NSScriptCommand {
        let description = try XCTUnwrap(NSScriptCommandDescription(
            suiteName: "EditorScriptingTests", commandName: "TestCommand",
            dictionary: ["AppleEventClassCode": "MKts", "AppleEventCode": "Test", "CommandClass": "NSScriptCommand"]
        ))
        let command = NSScriptCommand(commandDescription: description)
        command.arguments = arguments
        return command
    }

    func testPropertiesEditTheConnectedDocumentAndRespectUTF16Boundaries() {
        let url = URL(fileURLWithPath: "/tmp/note.md")
        let editor = ScriptEditor(model: MarkdownEditorModel(), fileURL: url)
        let view = NSTextView()
        defer { editor.model.disconnect(view) }
        editor.model.connect(view)
        let document = EditorScriptingDocument(editor)
        XCTAssertEqual(document.name, "note.md")
        XCTAssertEqual(document.path, url.path)
        XCTAssertEqual(document.uniqueID, EditorScriptingDocument(editor).uniqueID)
        document.text = "a😀b"
        XCTAssertEqual(view.string, document.text)
        document.selectionRange = [1, 2]
        XCTAssertEqual(document.selection, "😀")
        for invalid in [[2, 0], [1, 1], [2, 1], [-1, 0], [0], [0, Int.max], [Int.max, 1], [2, 1, 4]] {
            document.selectionRange = invalid
            XCTAssertEqual(document.selectionRange as? [Int], [1, 2], "\(invalid)")
        }
        document.selection = "変更"
        XCTAssertEqual(view.string, "a変更b")
        document.selection = "!"
        XCTAssertEqual(document.text, "a変更!b")
    }

    func testCurrentLineAndNavigationPreserveLineEndingsAndFinalBlankLine() throws {
        let editor = ScriptEditor(model: MarkdownEditorModel())
        let view = NSTextView()
        defer { editor.model.disconnect(view) }
        view.string = "😀\r\n二行目\n"
        editor.model.connect(view)
        let document = EditorScriptingDocument(editor)
        XCTAssertEqual(document.path, "")
        XCTAssertEqual(document.lineText, "😀")
        document.goToLine(try command(["number": 2]))
        XCTAssertEqual(document.lineNumber, 2)
        XCTAssertEqual(document.lineText, "二行目")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        document.lineText = "second"
        XCTAssertEqual(view.string, "😀\r\nsecond\n")
        document.lineNumber = 3
        XCTAssertEqual(document.lineText, "")
        document.lineNumber = 4
        XCTAssertEqual(document.lineNumber, 3)
        document.lineText = "last"
        XCTAssertEqual(view.string, "😀\r\nsecond\nlast")
    }

    func testLiteralFindAndReplaceAllSupportOneUndoAndRejectReadOnlyWrites() throws {
        let editor = ScriptEditor(model: MarkdownEditorModel())
        let original = "😀 .* abc .*"
        var source = original
        editor.source = Binding(get: { source }, set: { source = $0 })
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        let document = EditorScriptingDocument(editor)
        XCTAssertEqual(document.findText(try command(["match": ".*"])), true)
        XCTAssertEqual(document.selectionRange as? [Int], [3, 2])
        XCTAssertEqual(document.findText(try command(["match": "ABC"])), false)
        XCTAssertEqual(document.selection, ".*")
        let empty = try command(["match": ""])
        XCTAssertNil(document.findText(empty))
        XCTAssertNotEqual(empty.scriptErrorNumber, 0)

        let replace = try command(["match": ".*", "replacement": "$1"])
        undo.beginUndoGrouping()
        XCTAssertEqual(document.replaceText(replace), 2)
        undo.endUndoGrouping()
        XCTAssertEqual(source, "😀 $1 abc $1")
        undo.undo()
        XCTAssertEqual(source, original)
        XCTAssertFalse(undo.canUndo)

        editor.canEdit = { false }
        document.text = "new"
        document.selection = "new"
        document.lineText = "new"
        XCTAssertNil(document.replaceText(replace))
        XCTAssertNotEqual(replace.scriptErrorNumber, 0)
        XCTAssertEqual(source, original)
        XCTAssertFalse(undo.canUndo)
    }

    func testExportUsesUnsavedSourceAndNeverOverwrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = ScriptEditor(model: MarkdownEditorModel())
        editor.source = .constant("# Heading")
        let document = EditorScriptingDocument(editor)
        let markdown = folder.appendingPathComponent("output.md")
        let plain = folder.appendingPathComponent("output.txt")
        let html = folder.appendingPathComponent("output.html")
        try document.export(to: markdown.path)
        try document.export(to: plain.path)
        try document.export(to: html.path)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "# Heading")
        XCTAssertEqual(try String(contentsOf: plain, encoding: .utf8), "Heading")
        XCTAssertTrue(try String(contentsOf: html, encoding: .utf8).contains("<h1"))
        editor.source = .constant("Replacement")
        let overwrite = try command(["destination": markdown.path])
        document.exportDocument(overwrite)
        XCTAssertNotEqual(overwrite.scriptErrorNumber, 0)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "# Heading")
        XCTAssertThrowsError(try document.export(to: "relative.md"))
        XCTAssertThrowsError(try document.export(to: folder.appendingPathComponent("bad.sh").path))
    }

    private final class SaveAsDocument: NSDocument {
        var fail = false

        override func data(ofType typeName: String) throws -> Data {
            if fail { throw CocoaError(.fileWriteUnknown) }
            return Data("updated".utf8)
        }
    }

    func testSettingPathUsesSaveAsAndCleansUpOnlyItsOwnReservation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("original.md")
        let destination = folder.appendingPathComponent("new.md")
        try Data("original".utf8).write(to: original)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = SaveAsDocument()
        host.fileURL = original
        host.fileType = MarkdownDocument.markdownType.identifier
        host.addWindowController(NSWindowController(window: window))
        let registration = ScriptEditorRegistration.RegistrationView(model: MarkdownEditorModel())
        registration.editor.source = .constant("updated")
        var revision = 0
        var events: [UserScript.Event] = []
        let identifier = ObjectIdentifier(host)
        registration.saveRevision = { ScriptSaveRevision(document: identifier, count: revision) }
        registration.receive = { event, _ in events.append(event) }
        window.contentView = registration
        defer {
            window.contentView = nil
            host.close()
        }
        let document = EditorScriptingDocument(registration.editor)
        XCTAssertEqual(document.path, original.path)
        for _ in 0..<100 where events.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(events, [.open])
        func expectFailure(_ url: URL) async {
            do {
                try await document.saveAs(url.path)
                XCTFail("Unexpectedly saved \(url.path)")
            } catch {
                XCTAssertEqual(document.path, original.path)
            }
        }
        await expectFailure(original)
        await expectFailure(folder.appendingPathComponent("bad.txt"))
        registration.editor.canEdit = { false }
        await expectFailure(destination)
        registration.editor.canEdit = { true }
        host.fail = true
        revision += 1
        await expectFailure(destination)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(events, [.open])
        host.fail = false
        revision += 1
        try await document.saveAs(destination.path)
        for _ in 0..<100 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(events, [.open, .save])
        XCTAssertEqual(document.path, destination.path)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "original")
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "updated")
    }
}
