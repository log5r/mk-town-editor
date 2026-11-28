import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorMultiCursorGestureTests: XCTestCase {
    func testCommandClickAddsAndRemovesCaretsAndEscapeKeepsFirst() throws {
        let (view, window) = editor("abcdef")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let point = point(at: 4, in: view, window: window)
        try drag(in: view, window: window, from: point, to: point, modifiers: .command)
        XCTAssertEqual(view.editorSelectedRanges, [caret(1), caret(4)])
        try drag(in: view, window: window, from: point, to: point, modifiers: .command)
        XCTAssertEqual(view.editorSelectedRanges, [caret(1)])

        try drag(in: view, window: window, from: point, to: point, modifiers: .command)
        view.keyDown(with: try key("\u{1B}", code: 53, modifiers: [], window: window))
        XCTAssertEqual(view.editorSelectedRanges, [caret(1)])
    }

    func testCommandDragAddsSelectionBesideExistingCaret() throws {
        let (view, window) = editor("abcdef")
        view.setSelectedRange(caret(1))
        try drag(in: view, window: window, from: point(at: 5, in: view, window: window),
                 to: point(at: 3, in: view, window: window), modifiers: .command)
        XCTAssertEqual(view.editorSelectedRanges, [caret(1), NSRange(location: 3, length: 2)])
        XCTAssertEqual(view.selectedRange(), caret(1))
    }

    func testShiftAfterReverseCommandDragShrinksFromTheDragEnd() throws {
        let (view, window) = editor("abcdefghij")
        view.setSelectedRange(caret(8))
        try drag(in: view, window: window, from: point(at: 3, in: view, window: window),
                 to: point(at: 1, in: view, window: window), modifiers: .command)
        let additionalCaret = point(at: 5, in: view, window: window)
        try drag(in: view, window: window, from: additionalCaret, to: additionalCaret, modifiers: .command)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 2), caret(5), caret(8)])

        view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))

        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 2, length: 1),
            NSRange(location: 5, length: 1), NSRange(location: 8, length: 1)])
    }

    func testShiftAfterReverseRectangleShrinksEveryRowFromTheDragEnd() throws {
        let (view, window) = editor("abcdef\nabcdef")
        try drag(in: view, window: window, from: point(at: 10, in: view, window: window),
                 to: point(at: 1, in: view, window: window), modifiers: .option)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 1, length: 2), NSRange(location: 8, length: 2)])

        view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))

        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 2, length: 1), NSRange(location: 9, length: 1)])
    }

    func testPlainClickReplacesMultipleCarets() throws {
        let (view, window) = editor("abcdef")
        view.setEditorSelectedRanges([caret(1), caret(3)])
        let point = point(at: 4, in: view, window: window)
        let up = try mouseEvent(.leftMouseUp, at: point, window: window, modifiers: [])
        NSApplication.shared.postEvent(up, atStart: true)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, window: window, modifiers: []))
        XCTAssertEqual(view.editorSelectedRanges, [caret(4)])
    }

    func testAdditionalCaretPublishesSelectionWithoutMovingNativePrimary() {
        let (view, _) = editor("abcdef")
        let model = MarkdownEditorModel()
        let coordinator = MarkdownTextEditor.Coordinator(text: .constant(view.string), model: model)
        coordinator.textView = view
        view.delegate = coordinator
        model.connect(view)
        view.setSelectedRange(caret(1))
        let observer = SelectionObserver()
        let center = NotificationCenter.default
        center.addObserver(observer, selector: #selector(SelectionObserver.selectionChanged(_:)),
                           name: NSTextView.didChangeSelectionNotification, object: view)
        defer { center.removeObserver(observer) }

        view.setEditorSelectedRanges([caret(1), caret(4)])

        XCTAssertEqual(view.selectedRange(), caret(1))
        XCTAssertEqual(model.selectedRanges, [caret(1), caret(4)])
        XCTAssertEqual(observer.count, 1)
    }

    func testOptionDragClampsShortLinesAndIncludesTrailingEmptyLine() throws {
        let (view, window) = editor("abcdef\nx\nabcdef\n")
        let start = point(at: 2, in: view, window: window)
        let right = point(at: 4, in: view, window: window)
        let bottom = point(at: 16, in: view, window: window)
        try drag(in: view, window: window, from: NSPoint(x: right.x, y: bottom.y),
                 to: start, modifiers: .option)
        XCTAssertEqual(view.editorSelectedRanges, [NSRange(location: 2, length: 2), caret(8),
            NSRange(location: 11, length: 2), caret(16)])
    }

    func testControlShiftArrowKeepsOriginalColumnAcrossShortLine() throws {
        let (view, window) = editor("abcdef\nx\nabcdef")
        view.setSelectedRange(caret(4))
        view.keyDown(with: try arrow("\u{F701}", keyCode: 125, window: window))
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(8)])
        view.keyDown(with: try arrow("\u{F701}", keyCode: 125, window: window))
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(8), caret(13)])

        view.setSelectedRange(caret(13))
        view.keyDown(with: try arrow("\u{F700}", keyCode: 126, window: window))
        XCTAssertEqual(view.editorSelectedRanges, [caret(8), caret(13)])
        view.keyDown(with: try arrow("\u{F700}", keyCode: 126, window: window))
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(8), caret(13)])
    }

    func testControlShiftDownAddsOneCaretPerWrappedRow() throws {
        let (view, window) = editor("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", width: 100)
        let manager = try XCTUnwrap(view.layoutManager)
        var ends: [Int] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
            _, _, _, glyphs, _ in
            ends.append(NSMaxRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        XCTAssertGreaterThan(ends.count, 3)
        guard ends.count > 3 else { return }
        view.setSelectedRange(caret(ends[0]), affinity: .upstream, stillSelecting: false)
        view.keyDown(with: try arrow("\u{F701}", keyCode: 125, window: window))
        view.keyDown(with: try arrow("\u{F701}", keyCode: 125, window: window))
        XCTAssertEqual(view.editorSelectedRanges, ends.prefix(3).map(caret))
    }

    func testHorizontalMovementUsesVisualOrderForRightToLeftText() {
        let (view, window) = editor("abc אבגד def\nאבגד")
        defer { window.contentView = nil }
        view.setEditorSelectedRanges([caret(4), caret(15)])

        view.moveRight(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(7), caret(14)])
        view.moveLeft(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(15)])

        view.moveWordRight(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(8), caret(13)])
        view.moveWordLeft(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(17)])

        view.setEditorSelectedRanges([caret(4), caret(15)])
        view.moveForward(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(5), caret(16)])
        view.moveBackward(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(4), caret(15)])
    }

    func testHorizontalMovementCollapsesMixedDirectionSelectionAtItsPaintedEdge() {
        let (view, window) = editor("abc אבגד def\nאבגד")
        defer { window.contentView = nil }
        let selections = [NSRange(location: 4, length: 3), caret(15)]

        view.setEditorSelectedRanges(selections)
        view.moveRight(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(8), caret(14)])

        view.setEditorSelectedRanges(selections)
        view.moveLeft(nil)
        XCTAssertEqual(view.editorSelectedRanges, [caret(7), caret(16)])
    }

    private func caret(_ location: Int) -> NSRange { NSRange(location: location, length: 0) }

    private func editor(_ source: String, width: CGFloat = 400) -> (EditorTextView, NSWindow) {
        let frame = NSRect(x: 0, y: 0, width: width, height: 200)
        let view = EditorTextView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.string = source
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        return (view, window)
    }

    private func point(at location: Int, in view: EditorTextView, window: NSWindow) -> NSPoint {
        let rect = window.convertFromScreen(view.firstRect(forCharacterRange: caret(location), actualRange: nil))
        return NSPoint(x: rect.minX, y: rect.midY)
    }

    private func drag(in view: EditorTextView, window: NSWindow, from start: NSPoint, to end: NSPoint,
                      modifiers: NSEvent.ModifierFlags) throws {
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, window: window, modifiers: modifiers))
        if start != end {
            view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, window: window, modifiers: modifiers))
        }
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, window: window, modifiers: modifiers))
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow,
                            modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func arrow(_ character: String, keyCode: UInt16, window: NSWindow) throws -> NSEvent {
        try key(character, code: keyCode, modifiers: [.control, .shift], window: window)
    }

    private func key(_ character: String, code: UInt16, modifiers: NSEvent.ModifierFlags,
                     window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }

    private final class SelectionObserver: NSObject {
        private(set) var count = 0
        @objc func selectionChanged(_ notification: Notification) { count += 1 }
    }
}
