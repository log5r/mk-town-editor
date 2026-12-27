import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorMultiCursorEditingTests: XCTestCase {
    func testTypingReplacesAllRangesAndOneUndoRestoresTheDocument() throws {
        let (view, window) = makeEditor("one and two")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges([NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])

        view.insertText("🙂", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertEqual(view.string, "🙂 and 🙂")
        XCTAssertEqual(view.editorSelectedRanges, carets(2, 9))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, "one and two")
        manager.redo()
        XCTAssertEqual(view.string, "🙂 and 🙂")
    }

    func testTypingReplacesEachAdjacentOccurrenceAndRoundTripsUndo() throws {
        let (view, window) = makeEditor("aaaa")
        defer { window.contentView = nil }
        let model = MarkdownEditorModel()
        model.connect(view)
        let ranges = (0..<4).map { NSRange(location: $0, length: 1) }
        view.setSelectedRange(ranges[0])

        for count in 2...ranges.count {
            XCTAssertTrue(EditorCommand.selectNextOccurrence.canExecute(in: model))
            EditorCommand.selectNextOccurrence.perform(on: model)
            XCTAssertEqual(view.editorSelectedRanges, Array(ranges.prefix(count)))
        }
        XCTAssertFalse(EditorCommand.selectNextOccurrence.canExecute(in: model))

        view.insertText("XY", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertEqual(view.string, "XYXYXYXY")
        XCTAssertEqual(view.editorSelectedRanges, carets(2, 4, 6, 8))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, "aaaa")
        assertSelectionsInBounds(in: view)
        manager.redo()
        XCTAssertEqual(view.string, "XYXYXYXY")
        assertSelectionsInBounds(in: view)
    }

    func testSuccessiveTypingAtCaretsHasSeparateUndoAndRedoWithValidRanges() {
        let (view, window) = makeEditor("a\nb")
        defer { window.contentView = nil }
        let undo = ExplicitEventUndoProvider()
        window.delegate = undo
        XCTAssertTrue(view.undoManager === undo.manager)
        view.setEditorSelectedRanges(carets(1, 3))
        let replacement = NSRange(location: NSNotFound, length: 0)

        undo.event { view.insertText("🙂", replacementRange: replacement) }
        XCTAssertEqual(view.string, "a🙂\nb🙂")
        XCTAssertEqual(view.editorSelectedRanges, carets(3, 7))
        undo.event { view.insertText("z", replacementRange: replacement) }
        XCTAssertEqual(view.string, "a🙂z\nb🙂z")
        XCTAssertEqual(view.editorSelectedRanges, carets(4, 9))

        for expected in ["a🙂\nb🙂", "a\nb"] {
            undo.manager.undo()
            XCTAssertEqual(view.string, expected)
            assertSelectionsInBounds(in: view)
        }
        for expected in ["a🙂\nb🙂", "a🙂z\nb🙂z"] {
            undo.manager.redo()
            XCTAssertEqual(view.string, expected)
            assertSelectionsInBounds(in: view)
        }
    }

    func testAlternateTypingCommandsInsertTheirCharactersAtEachCaret() {
        let cases: [(Selector, String)] = [
            (#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), "\n"),
            (#selector(NSResponder.insertLineBreak(_:)), "\u{2028}"),
            (#selector(NSResponder.insertTabIgnoringFieldEditor(_:)), "\t"),
            (#selector(NSResponder.insertSingleQuoteIgnoringSubstitution(_:)), "'"),
            (#selector(NSResponder.insertDoubleQuoteIgnoringSubstitution(_:)), "\""),
        ]
        for (command, value) in cases {
            let (view, window) = makeEditor("ab\ncd")
            defer { window.contentView = nil }
            view.setEditorSelectedRanges(carets(1, 4))

            view.doCommand(by: command)

            XCTAssertEqual(view.string, "a\(value)b\nc\(value)d")
            XCTAssertEqual(view.editorSelectedRanges, carets(2, 6))
        }
    }

    func testBackwardDeletionUsesGraphemesAndKeepsCaretsAtBoundaries() throws {
        let source = "🙂x\ne\u{301}y"
        let (view, window) = makeEditor(source)
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(0, 2, 6))

        view.deleteBackward(nil)

        XCTAssertEqual(view.string, "x\ny")
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 2))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string.utf16.map { $0 }, source.utf16.map { $0 })
    }

    func testDecomposingBackspaceAppliesEachReplacementAndPreservesMixedNewlines() throws {
        let original = Data("ば\r\n\n한\r\n".utf8)
        var document = try MarkdownDocument(data: original)
        let binding = Binding(get: { document }, set: { document = $0 })
        let (view, window) = makeEditor(document.text)
        defer { window.contentView = nil }
        let coordinator = MarkdownTextEditor.Coordinator(text: binding.text, model: MarkdownEditorModel(),
                                                         document: binding)
        coordinator.textView = view
        view.delegate = coordinator
        view.setEditorSelectedRanges(carets(1, 2, 4))

        view.doCommand(by: #selector(NSResponder.deleteBackwardByDecomposingPreviousCharacter(_:)))

        let edited = Data("は\n\u{1112}\u{1161}\r\n".utf8)
        XCTAssertEqual(Data(view.string.utf8), Data("は\n\u{1112}\u{1161}\n".utf8))
        XCTAssertEqual(try document.encodedData(), edited)
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 4))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(try document.encodedData(), original)
        manager.redo()
        XCTAssertEqual(try document.encodedData(), edited)
        withExtendedLifetime(coordinator) {}
    }

    func testForwardDeletionCoalescesAdjacentRanges() throws {
        let (view, window) = makeEditor("abcd ef")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges([NSRange(location: 0, length: 2), NSRange(location: 2, length: 0),
                                      NSRange(location: 6, length: 0)])

        view.deleteForward(nil)

        XCTAssertEqual(view.string, "d e")
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 3))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, "abcd ef")
        manager.redo()
        XCTAssertEqual(view.string, "d e")
        assertSelectionsInBounds(in: view)
    }

    func testDeleteToEndOfParagraphKeepsOrDeletesTerminatorsDependingOnCaretLocation() throws {
        let source = "abcd\nxy\nlast"
        let (view, window) = makeEditor(source)
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(2, 7, 9))

        view.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:)))

        XCTAssertEqual(view.string, "ab\nxyl")
        XCTAssertEqual(view.editorSelectedRanges, carets(2, 5, 6))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, source)
    }

    func testCompositionUsesOnlyTheFirstCaret() {
        let (view, window) = makeEditor("ab\ncd")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(1, 4))
        let defaultReplacement = NSRange(location: NSNotFound, length: 0)

        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: defaultReplacement)

        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.string, "aにほb\ncd")
        XCTAssertEqual(view.editorSelectedRanges, carets(3))

        view.insertText("日本", replacementRange: defaultReplacement)

        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.string, "a日本b\ncd")
        XCTAssertEqual(view.editorSelectedRanges, carets(3))
    }

    func testArrowMovementKeepsCaretsOnTheirOwnRowsAndRespectsGraphemes() {
        let (view, window) = makeEditor("ab\ncd\nef\n🙂y\n🙂z")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(1, 4))

        view.moveDown(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(4, 7))
        view.moveUp(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 4))

        view.moveToEndOfLine(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(2, 5))
        view.moveToLeftEndOfLine(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 3))

        view.setEditorSelectedRanges(carets(1, 4))
        view.doCommand(by: #selector(NSResponder.moveToEndOfParagraph(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(2, 5))
        view.doCommand(by: #selector(NSResponder.moveToBeginningOfParagraph(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 3))

        view.setEditorSelectedRanges(carets(9, 13))
        view.moveRight(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(11, 15))
        view.moveLeft(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(9, 13))
    }

    func testVisualLineEndMovementRespectsEachRowsWritingDirection() {
        let (view, window) = makeEditor("abcd\nהוזח")
        defer { window.contentView = nil }
        let initial = carets(2, 7)
        view.setEditorSelectedRanges(initial)

        view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLine(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 9))
        view.doCommand(by: #selector(NSResponder.moveToRightEndOfLine(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(4, 5))

        view.setEditorSelectedRanges(initial)
        view.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 5))
        view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
        XCTAssertEqual(view.editorSelectedRanges, carets(4, 9))
    }

    func testVisualLineEndExtensionUsesEachRowsWritingDirection() {
        let (view, window) = makeEditor("abcd\nהוזח")
        defer { window.contentView = nil }
        let initial = carets(2, 7)
        view.setEditorSelectedRanges(initial)

        view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 0, length: 2), NSRange(location: 7, length: 2)])

        view.setEditorSelectedRanges(initial)
        view.doCommand(by: #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 2, length: 2), NSRange(location: 5, length: 2)])
    }

    func testArrowMovementRestoresEachCaretsColumnAfterShortRows() {
        let (view, window) = makeEditor("abcdef\nx\nabcdef\nabcdef\ny\nabcdef")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(4, 18))

        view.moveDown(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(8, 24))
        view.moveDown(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(13, 27))
        view.moveUp(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(8, 24))
        view.moveUp(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(4, 18))

        view.moveDown(nil)
        view.moveLeft(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(7, 23))
        view.moveDown(nil)
        XCTAssertEqual(view.editorSelectedRanges, carets(9, 25))
    }

    func testShiftArrowsExtendAndShrinkFromEachCaretAnchor() throws {
        let source = "abcd\nxyzw"
        let (view, window) = makeEditor(source)
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(1, 6))
        let right = #selector(NSResponder.moveRightAndModifySelection(_:))
        let left = #selector(NSResponder.moveLeftAndModifySelection(_:))

        view.doCommand(by: right)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 1), NSRange(location: 6, length: 1)])
        view.doCommand(by: right)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 2), NSRange(location: 6, length: 2)])
        view.doCommand(by: left)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 1), NSRange(location: 6, length: 1)])
        view.doCommand(by: left)
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 6))
        view.doCommand(by: left)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 0, length: 1), NSRange(location: 5, length: 1)])

        view.insertText("#", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertEqual(view.string, "#bcd\n#yzw")
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 6))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, source)
    }

    func testOptionShiftWordExtensionKeepsEachAnchorWhenReversing() {
        let (view, window) = makeEditor("one two\nsix ten")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(0, 8))

        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 0, length: 2), NSRange(location: 8, length: 2)])

        view.setEditorSelectedRanges(carets(3, 11))
        view.doCommand(by: #selector(NSResponder.moveWordLeftAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 2), NSRange(location: 9, length: 2)])
    }

    func testShiftUpShrinksEverySelectionExtendedByShiftDown() {
        let (view, window) = makeEditor("abcd\nefgh\nijkl\nmnop\nqrst\nuvwx")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(1, 16))
        let down = #selector(NSResponder.moveDownAndModifySelection(_:))
        let up = #selector(NSResponder.moveUpAndModifySelection(_:))
        let firstStep = [NSRange(location: 1, length: 5), NSRange(location: 16, length: 5)]

        view.doCommand(by: down)
        XCTAssertEqual(view.editorSelectedRanges, firstStep)
        view.doCommand(by: down)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 10), NSRange(location: 16, length: 10)])
        view.doCommand(by: up)
        XCTAssertEqual(view.editorSelectedRanges, firstStep)
        view.doCommand(by: up)
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 16))
    }

    func testReversingShiftDirectionRecoversSelectionsAfterAnOverlap() {
        let (view, window) = makeEditor("abcde")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges(carets(1, 2))
        let right = #selector(NSResponder.moveRightAndModifySelection(_:))
        let left = #selector(NSResponder.moveLeftAndModifySelection(_:))
        let firstStep = [NSRange(location: 1, length: 1), NSRange(location: 2, length: 1)]

        view.doCommand(by: right)
        XCTAssertEqual(view.editorSelectedRanges, firstStep)
        view.doCommand(by: right)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 3)])
        view.doCommand(by: left)
        XCTAssertEqual(view.editorSelectedRanges, firstStep)
        view.doCommand(by: left)
        XCTAssertEqual(view.editorSelectedRanges, carets(1, 2))

        view.doCommand(by: right)
        view.doCommand(by: right)
        view.cancelOperation(nil)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 2)])
    }

    func testPageSelectionExtensionRetainsBothAnchors() {
        let source = Array(repeating: "abcdef", count: 40).joined(separator: "\n")
        let (view, window) = makeEditor(source)
        let scroll = NSScrollView(frame: view.frame)
        window.contentView = scroll
        scroll.documentView = view
        view.setFrameSize(NSSize(width: scroll.contentSize.width, height: 900))
        window.makeFirstResponder(view)
        defer { window.contentView = nil }
        let anchors = carets(15, 155)
        view.setEditorSelectedRanges(anchors)

        view.doCommand(by: #selector(NSResponder.pageDownAndModifySelection(_:)))
        let selections = view.editorSelectedRanges
        XCTAssertEqual(selections.map(\.location), anchors.map(\.location))
        XCTAssertEqual(Set(selections.map(\.length)).count, 1)
        XCTAssertGreaterThan(selections.first?.length ?? 0, 7)

        view.doCommand(by: #selector(NSResponder.pageUpAndModifySelection(_:)))
        XCTAssertEqual(view.editorSelectedRanges, anchors)
    }

    func testPasteReplacesSelectedTextAndInsertsAtCaretsWithOneUndo() throws {
        let source = "one\r\nmid\ntwo\r\n"
        var document = try MarkdownDocument(data: Data(source.utf8))
        let binding = Binding(get: { document }, set: { document = $0 })
        let (view, window) = makeEditor(document.text)
        defer { window.contentView = nil }
        let coordinator = MarkdownTextEditor.Coordinator(text: binding.text, model: MarkdownEditorModel(),
                                                         document: binding)
        coordinator.textView = view
        view.delegate = coordinator
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("A\r\nB", forType: .string))
        view.imagePasteboard = board
        view.setEditorSelectedRanges([NSRange(location: 0, length: 3), NSRange(location: 11, length: 0)])

        view.paste(nil)

        let expected = "A\r\nB\r\nmid\ntwoA\r\nB\r\n"
        XCTAssertEqual(view.string, MarkdownTextFormat.normalizedText(expected))
        XCTAssertEqual(try document.encodedData(), Data(expected.utf8))
        XCTAssertEqual(view.editorSelectedRanges, carets(3, 14))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(try document.encodedData(), Data(source.utf8))
        manager.redo()
        XCTAssertEqual(try document.encodedData(), Data(expected.utf8))
        withExtendedLifetime(coordinator) {}
    }

    func testWhitespacePasteReplacesAllSelectionsAndMovesCaretsInOneUndo() throws {
        let (view, window) = makeEditor("one\ntwo")
        defer { window.contentView = nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("🙂\ttext\t", forType: .string))
        view.imagePasteboard = board
        view.setEditorSelectedRanges([NSRange(location: 0, length: 3), NSRange(location: 7, length: 0)])

        view.pasteNormalizingWhitespace()

        XCTAssertEqual(view.string, "🙂 text\ntwo🙂 text")
        XCTAssertEqual(view.editorSelectedRanges, carets(7, 18))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, "one\ntwo")
        manager.redo()
        XCTAssertEqual(view.string, "🙂 text\ntwo🙂 text")
    }

    func testWhitespacePasteDoesNotInterruptComposition() {
        let (view, window) = makeEditor("ab")
        defer { window.contentView = nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("one\ttwo", forType: .string))
        view.imagePasteboard = board
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))

        view.pasteNormalizingWhitespace()

        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.string, "aにほb")
        XCTAssertEqual(view.editorSelectedRanges, carets(3))
    }

    func testCopyUsesEverySelectedRangeWhenThePrimarySelectionIsACaret() {
        let (view, window) = makeEditor("a12bc34d")
        defer { window.contentView = nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.imagePasteboard = board
        let ranges = [NSRange(location: 0, length: 0), NSRange(location: 1, length: 2),
                      NSRange(location: 4, length: 0), NSRange(location: 5, length: 2)]
        view.setEditorSelectedRanges(ranges)
        XCTAssertEqual(view.selectedRange(), ranges[0])
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let cut = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")

        XCTAssertTrue(view.validateMenuItem(copy))
        XCTAssertTrue(view.validateUserInterfaceItem(cut))
        view.copy(nil)
        XCTAssertEqual(board.string(forType: .string), "1234")
        XCTAssertEqual(view.string, "a12bc34d")
        XCTAssertEqual(view.editorSelectedRanges, ranges)

        view.isEditable = false
        XCTAssertTrue(view.validateUserInterfaceItem(copy))
        XCTAssertFalse(view.validateMenuItem(cut))
        board.clearContents()
        XCTAssertTrue(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        XCTAssertEqual(board.string(forType: .string), "1234")

        view.setEditorSelectedRanges(carets(0, 4))
        XCTAssertFalse(view.validateMenuItem(copy))
        XCTAssertFalse(view.validateUserInterfaceItem(cut))
        view.copy(nil)
        XCTAssertEqual(board.string(forType: .string), "1234")
    }

    func testCutRemovesOnlySelectedRangesAndUsesOneUndo() throws {
        let source = "a12bc34d"
        let (view, window) = makeEditor(source)
        defer { window.contentView = nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.imagePasteboard = board
        view.setEditorSelectedRanges([NSRange(location: 0, length: 0), NSRange(location: 1, length: 2),
                                      NSRange(location: 4, length: 0), NSRange(location: 5, length: 2)])

        view.cut(nil)

        XCTAssertEqual(board.string(forType: .string), "1234")
        XCTAssertEqual(view.string, "abcd")
        XCTAssertEqual(view.editorSelectedRanges, carets(0, 1, 2, 3))
        let manager = try XCTUnwrap(view.undoManager)
        manager.undo()
        XCTAssertEqual(view.string, source)
    }

    private func makeEditor(_ source: String) -> (EditorTextView, NSWindow) {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 160))
        view.isRichText = false
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.string = source
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        return (view, window)
    }

    private func carets(_ locations: Int...) -> [NSRange] {
        locations.map { NSRange(location: $0, length: 0) }
    }

    private func assertSelectionsInBounds(in view: EditorTextView,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let length = view.string.utf16.count
        XCTAssertFalse(view.editorSelectedRanges.isEmpty, file: file, line: line)
        for range in view.editorSelectedRanges {
            XCTAssertTrue((0...length).contains(range.location) && range.length >= 0 &&
                          range.length <= length - range.location, file: file, line: line)
        }
    }
}
