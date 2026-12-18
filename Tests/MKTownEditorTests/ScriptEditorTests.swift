import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class ScriptEditorTests: XCTestCase {
    private let original = "a😀猫b"
    private let range = NSRange(location: 1, length: 3)
    private let success = UserScriptResult(stdout: "結果", stderr: "", status: 0, outcome: .exited)

    func testFirstSaveAfterReopeningWithDifferentEncodingCanReuseThePreviousCount() {
        let first = MarkdownDocument()
        let reopened = MarkdownDocument()
        let previous = ScriptSaveRevision(document: ObjectIdentifier(first.saveWhitespaceConfiguration), count: 1)
        let id = ObjectIdentifier(reopened.saveWhitespaceConfiguration)
        XCTAssertFalse(ScriptSaveRevision(document: id, count: 0).isSave(after: previous))
        let saved = ScriptSaveRevision(document: id, count: 1)
        XCTAssertTrue(saved.isSave(after: previous))
        XCTAssertFalse(saved.isSave(after: saved))
    }

    func testAllInputAndOutputCombinationsAndSingleUndo() throws {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 180))
        view.allowsUndo = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        let undo = ExplicitEventUndoProvider()
        window.delegate = undo
        window.contentView = view
        window.makeFirstResponder(view)
        defer { window.orderOut(nil) }
        let editor = ScriptEditor(model: MarkdownEditorModel())
        editor.model.connect(view)
        for (input, expected) in [(UserScript.Input.none, ""), (.selection, "😀猫"), (.document, original)] {
            for output in UserScript.Output.allCases {
                view.string = original
                view.setSelectedRange(range)
                undo.manager.removeAllActions()
                let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: input, output: output))
                XCTAssertEqual(invocation.input, expected)
                let result = UserScriptResult(stdout: "[\(invocation.input)]", stderr: "", status: 0, outcome: .exited)
                var documents: [String] = []
                if output == .newDocument || output == .discard {
                    // Opening an empty undo group would itself add an undo action.
                    XCTAssertTrue(invocation.apply(result) { documents.append($0) })
                } else {
                    undo.event {
                        XCTAssertTrue(invocation.apply(result) { documents.append($0) })
                    }
                }
                XCTAssertEqual(documents, output == .newDocument ? ["[\(expected)]"] : [])
                switch output {
                case .replace: XCTAssertEqual(view.string, "a[\(expected)]b")
                case .insert: XCTAssertEqual(view.string, "a[\(expected)]😀猫b")
                case .append: XCTAssertEqual(view.string, original + "[\(expected)]")
                case .newDocument, .discard:
                    XCTAssertEqual(view.string, original)
                    XCTAssertFalse(undo.manager.canUndo)
                    continue
                }
                XCTAssertTrue(undo.manager.canUndo)
                undo.manager.undo()
                XCTAssertEqual(view.string, original)
                XCTAssertFalse(undo.manager.canUndo)
            }
        }
    }

    func testDiscardAndNewDocumentCanRunWithNoEditorWhenThereIsNoInput() throws {
        XCTAssertNil(ScriptInvocation(editor: nil, input: .document, output: .newDocument))
        XCTAssertNil(ScriptInvocation(editor: nil, input: .none, output: .insert))
        let invocation = try XCTUnwrap(ScriptInvocation(editor: nil, input: .none, output: .newDocument))
        var newText: String?
        XCTAssertTrue(invocation.apply(success) { newText = $0 })
        XCTAssertEqual(newText, "結果")
        let discard = try XCTUnwrap(ScriptInvocation(editor: nil, input: .none, output: .discard))
        XCTAssertTrue(discard.apply(success) { _ in XCTFail() })
    }

    func testFailureCancellationAndTimeoutNeverPublishPartialOutput() throws {
        let editor = ScriptEditor(model: MarkdownEditorModel())
        var text = original
        editor.source = Binding(get: { text }, set: { text = $0 })
        for output in UserScript.Output.allCases {
            let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: .document, output: output))
            for outcome in [UserScriptResult.Outcome.exited, .cancelled, .timedOut, .invalidOutput, .outputTooLarge] {
                let result = UserScriptResult(stdout: "partial", stderr: "error",
                                              status: outcome == .exited ? 1 : 0, outcome: outcome)
                XCTAssertFalse(invocation.apply(result) { _ in XCTFail() })
                XCTAssertEqual(text, original)
            }
        }
    }

    func testRefusesStaleOutputAndChangesInEditability() throws {
        let view = NSTextView()
        view.string = "é猫"
        let editor = ScriptEditor(model: MarkdownEditorModel())
        editor.model.connect(view)
        let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: .selection, output: .replace))
        view.string = "e\u{301}猫"
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        XCTAssertEqual(view.string.utf16.count, 3)
        view.string = "é猫"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.isEditable = false
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        XCTAssertNil(ScriptInvocation(editor: editor, input: .document, output: .append))
        XCTAssertNotNil(ScriptInvocation(editor: editor, input: .document, output: .newDocument))
        view.isEditable = true
        editor.canEdit = { false }
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        XCTAssertEqual(view.string, "é猫")
    }

    func testAppendRejectsAnAdditionalSelectionEvenWhenTheFirstHasNotMoved() throws {
        let editor = ScriptEditor(model: MarkdownEditorModel())
        var text = original
        editor.source = Binding(get: { text }, set: { text = $0 })
        editor.model.selectionDidChange(range)
        let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: .selection, output: .append))
        editor.model.selectionDidChange([range, NSRange(location: original.utf16.count, length: 0)])
        XCTAssertEqual(editor.selection, range)
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        XCTAssertEqual(text, original)
    }

    func testPreviewSelectionAndUndoAndClosedDocument() throws {
        var text = original
        let undo = ExplicitEventUndoProvider()
        var editor: ScriptEditor? = ScriptEditor(model: MarkdownEditorModel())
        editor?.source = Binding(get: { text }, set: { text = $0 })
        editor?.undoManager = undo.manager
        XCTAssertTrue(editor?.select(range) == true)
        let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: .selection, output: .replace))
        undo.event { XCTAssertTrue(invocation.apply(success) { _ in XCTFail() }) }
        XCTAssertEqual(text, "a結果b")
        undo.manager.undo()
        XCTAssertEqual(text, original)
        let pending = try XCTUnwrap(ScriptInvocation(editor: editor, input: .document, output: .append))
        editor = nil
        XCTAssertFalse(pending.apply(success) { _ in XCTFail() })
        XCTAssertEqual(text, original)
    }

    func testClosingWindowRejectsResultsEvenWhenTheViewIsRetained() throws {
        let registration = ScriptEditorRegistration.RegistrationView(model: MarkdownEditorModel())
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = registration
        let editor = registration.editor
        var text = original
        editor.source = Binding(get: { text }, set: { text = $0 })
        let invocation = try XCTUnwrap(ScriptInvocation(editor: editor, input: .document, output: .append))
        window.close()
        XCTAssertFalse(invocation.apply(success) { _ in XCTFail() })
        XCTAssertEqual(text, original)
        XCTAssertFalse(ScriptEditor.ordered.contains { $0 === editor })
    }

    func testEventsExecuteOnlyApprovedSourceAndReportDiagnostics() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = directory.appendingPathComponent("test.sh")
        let body = "#!/bin/sh\n# @input document\n# @output discard\n# @event save\ncat >&2\nprintf ignored"
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        guard case let .script(script) = try UserScript.discover(in: directory).first else { return XCTFail() }
        let source = try script.load()
        source.approve(in: defaults)
        source.approveAutomaticExecution(in: defaults)
        let controller = ScriptController(directory: directory, defaults: defaults)
        let editor = ScriptEditor(model: MarkdownEditorModel(), fileURL: directory.appendingPathComponent("note.md"))
        editor.source = .constant(original)
        controller.receive(.open, for: editor)
        XCTAssertFalse(controller.isRunning)
        controller.receive(.save, for: editor)
        XCTAssertTrue(controller.isRunning)
        await controller.task?.value
        XCTAssertTrue(controller.logText.hasSuffix(original))
        XCTAssertFalse(controller.isRunning)
        try Data((body + "\nexit 1").utf8).write(to: url)
        controller.receive(.save, for: editor)
        XCTAssertFalse(controller.isRunning)
        try Data(body.utf8).write(to: url)
        controller.disableAutomaticExecution()
        controller.receive(.save, for: editor)
        XCTAssertFalse(controller.isRunning)
        XCTAssertFalse(source.isAutomaticallyApproved(in: defaults))
    }
}
