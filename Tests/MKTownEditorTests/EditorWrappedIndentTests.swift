import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorWrappedIndentTests: XCTestCase {
    func testWrappedIndentFollowsEachLineAndDisplaySettings() throws {
        let source = " \t  " + String(repeating: "list 項目 ", count: 30) + "\n" +
            String(repeating: "another line ", count: 30)
        let model = MarkdownEditorModel()
        func view(wraps: Bool = true, indents: Bool = true, extraColumns: Int = 2,
                  fontSize: Double = 13, tabWidth: Int = 4) -> MarkdownTextEditor {
            MarkdownTextEditor(text: .constant(source), model: model,
                textStyle: EditorTextStyle(fontSize: fontSize, tabWidth: tabWidth),
                layoutOptions: EditorLayoutOptions(wrapsLines: wraps, indentsWrappedLines: indents,
                                                   wrappedLineIndent: extraColumns))
        }
        let host = NSHostingView(rootView: view())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 320),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(model.textView as? EditorTextView)
        let secondLineStart = NSMaxRange((source as NSString).range(of: "\n"))

        func check(firstLineColumns: Int, secondLineColumns: Int) throws {
            host.layoutSubtreeIfNeeded()
            let font = try XCTUnwrap(editor.appliedBodyFont)
            let space = (" " as NSString).size(withAttributes: [.font: font]).width
            try assertIndent(CGFloat(firstLineColumns) * space, in: editor)
            try assertIndent(CGFloat(secondLineColumns) * space, in: editor, at: secondLineStart)
            XCTAssertEqual(editor.string, source)
            let labels = MarkdownLineNumberLayout.labels(in: editor, visibleRect: editor.bounds)
            XCTAssertEqual(labels.map(\.number), [1, 2])
        }

        try check(firstLineColumns: 8, secondLineColumns: 2)
        host.rootView = view(extraColumns: 3, fontSize: 15, tabWidth: 6)
        try check(firstLineColumns: 11, secondLineColumns: 3)
        host.rootView = view(wraps: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try fragments(in: editor).count, 1)
        host.rootView = view(indents: false)
        try check(firstLineColumns: 0, secondLineColumns: 0)
        host.rootView = view()
        try check(firstLineColumns: 8, secondLineColumns: 2)
    }

    func testEditingIndentReflowsWithoutAffectingUndoOrComposition() throws {
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 350))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered,
                              defer: false)
        window.contentView = editor
        defer { window.orderOut(nil); window.contentView = nil }
        window.makeFirstResponder(editor)
        editor.isRichText = false
        editor.allowsUndo = true
        let source = "  " + String(repeating: "word ", count: 28)
        editor.string = source
        EditorTextStyle().apply(to: editor)
        editor.configureWrappedLineIndent(active: true, extraColumns: 0)
        let font = try XCTUnwrap(editor.appliedBodyFont)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        try assertIndent(2 * space, in: editor)

        editor.insertText(" ", replacementRange: NSRange(location: 0, length: 0))
        try assertIndent(3 * space, in: editor)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(editor.string, source)
        try assertIndent(2 * space, in: editor)
        XCTAssertFalse(undo.canUndo)

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let markedRange = editor.markedRange()
        XCTAssertTrue(editor.hasMarkedText())
        editor.configureWrappedLineIndent(active: true, extraColumns: 2)
        try assertIndent(4 * space, in: editor)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.markedRange(), markedRange)
        editor.insertText("日本語", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, "  日本語" + String(source.dropFirst(2)))
    }

    func testNarrowPaneReservesRoomForWrappedText() throws {
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 155, height: 600))
        editor.string = "    " + String(repeating: "word ", count: 20)
        EditorTextStyle().apply(to: editor)
        editor.configureWrappedLineIndent(active: true, extraColumns: 16)
        let container = try XCTUnwrap(editor.textContainer)
        let limit = (container.size.width - 2 * container.lineFragmentPadding) / 2
        try assertIndent(limit, in: editor)
    }

    private func assertIndent(_ expected: CGFloat, in editor: EditorTextView, at location: Int = 0,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let rectangles = try fragments(in: editor, at: location)
        let first = try XCTUnwrap(rectangles.first, file: file, line: line)
        XCTAssertEqual(first.minX, 0, accuracy: 0.5, file: file, line: line)
        XCTAssertGreaterThan(rectangles.count, 1, file: file, line: line)
        for rect in rectangles.dropFirst() {
            XCTAssertEqual(rect.minX - first.minX, expected, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(rect.maxX, first.maxX, accuracy: 0.5, file: file, line: line)
        }
    }

    private func fragments(in editor: EditorTextView, at location: Int = 0) throws -> [NSRect] {
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        manager.ensureLayout(for: container)
        let line = (editor.string as NSString).lineRange(for: NSRange(location: location, length: 0))
        let glyphs = manager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        var rectangles: [NSRect] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, _, _ in
            XCTAssertLessThanOrEqual(used.maxX, container.size.width + 0.5)
            rectangles.append(rect)
        }
        return rectangles
    }
}
