import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorSourceSplitTests: XCTestCase {
    func testBothPanesEditOneDocumentAndKeepSeparateSelections() throws {
        let editors = HostedEditors(document: MarkdownDocument(text: "abcd\nefgh"))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        XCTAssertTrue(editors.model.textView === primary)

        let primarySelection = NSRange(location: 1, length: 2)
        let secondarySelection = NSRange(location: 6, length: 2)
        XCTAssertTrue(editors.window.makeFirstResponder(primary))
        primary.setSelectedRange(primarySelection)
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        secondary.setSelectedRange(secondarySelection)
        XCTAssertEqual(editors.model.selectedRange, secondarySelection)
        XCTAssertEqual(primary.selectedRange(), primarySelection)

        editors.undo.event {
            secondary.insertText("XY", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        XCTAssertEqual(editors.document.value.text, "abcd\neXYh")
        XCTAssertEqual(primary.string, "abcd\neXYh")
        XCTAssertEqual(primary.selectedRange(), primarySelection)

        XCTAssertTrue(editors.window.makeFirstResponder(primary))
        XCTAssertEqual(editors.model.selectedRange, primarySelection)
        let secondaryCaret = secondary.selectedRange()
        editors.undo.event {
            primary.insertText("BC", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        XCTAssertEqual(editors.document.value.text, "aBCd\neXYh")
        XCTAssertEqual(secondary.string, "aBCd\neXYh")
        XCTAssertEqual(secondary.selectedRange(), secondaryCaret)
    }

    func testMirroringEditsPreservesAutomaticCloserInTheTypingPane() throws {
        let editors = HostedEditors(document: MarkdownDocument())
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        let insertion = NSRange(location: NSNotFound, length: 0)
        for character in ["(", "x", ")"] {
            editors.undo.event { secondary.insertText(character, replacementRange: insertion) }
        }
        XCTAssertEqual(secondary.string, "(x)")
        XCTAssertEqual(primary.string, "(x)")
        XCTAssertEqual(secondary.selectedRange(), NSRange(location: 3, length: 0))
    }

    func testDisjointEditsKeepTheOtherPanesSelectionOnUnchangedText() throws {
        let editors = HostedEditors(document: MarkdownDocument(text: "abc middle xyz"))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        let selection = NSRange(location: 4, length: 6)
        primary.setSelectedRange(selection)
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        secondary.setEditorSelectedRanges([NSRange(location: 3, length: 0),
                                           NSRange(location: 14, length: 0)])

        editors.undo.event {
            secondary.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        XCTAssertEqual(primary.string, "abc! middle xyz!")
        XCTAssertEqual(primary.selectedRange(), NSRange(location: 5, length: 6))
        editors.undo.manager.undo()
        XCTAssertEqual(primary.string, "abc middle xyz")
        XCTAssertEqual(primary.selectedRange(), selection)
    }

    func testNavigationAndPreviewScrollUseTheFocusedPane() async throws {
        let source = String(repeating: "An editor line for testing navigation\n", count: 120)
        let editors = HostedEditors(document: MarkdownDocument(text: source))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        let primaryScroll = try XCTUnwrap(primary.enclosingScrollView)
        let secondaryScroll = try XCTUnwrap(secondary.enclosingScrollView)
        let primarySelection = NSRange(location: 2, length: 2)
        primary.setSelectedRange(primarySelection)
        let primaryOrigin = primaryScroll.contentView.bounds.origin

        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        let match = NSRange(location: 2_300, length: 4)
        XCTAssertTrue(editors.model.selectDocumentSearchResult(match, expectedSource: source))
        XCTAssertEqual(secondary.selectedRange(), match)
        XCTAssertEqual(primary.selectedRange(), primarySelection)
        XCTAssertEqual(primaryScroll.contentView.bounds.origin, primaryOrigin)

        // The preview scrolls the active editor, and subsequent active-editor scrolling
        // can drive the preview. Scrolling an inactive editor leaves that target alone.
        editors.model.scrollToTop(sourceLocation: 2_900)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThan(secondaryScroll.contentView.bounds.minY, primaryOrigin.y)
        XCTAssertEqual(primaryScroll.contentView.bounds.origin, primaryOrigin)
        XCTAssertTrue(editors.document.previewScrolls.contains(.secondary))
        XCTAssertFalse(editors.document.previewScrolls.contains(.primary))

        let secondaryOrigin = secondaryScroll.contentView.bounds.origin
        let previewScrollCount = editors.document.previewScrolls.count
        primaryScroll.contentView.scroll(to: NSPoint(x: primaryOrigin.x, y: primaryOrigin.y + 80))
        primaryScroll.reflectScrolledClipView(primaryScroll.contentView)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThan(primaryScroll.contentView.bounds.minY, primaryOrigin.y)
        XCTAssertEqual(secondaryScroll.contentView.bounds.origin, secondaryOrigin)
        XCTAssertEqual(editors.document.previewScrolls.count, previewScrollCount)

        XCTAssertTrue(editors.window.makeFirstResponder(primary))
        editors.model.navigate(to: 100)
        XCTAssertEqual(primary.selectedRange(), NSRange(location: 100, length: 0))
        XCTAssertEqual(secondary.selectedRange(), match)
    }

    func testUndoAndRedoShareChronologicalHistoryAfterClosingTheEditingPane() throws {
        let original = "first\r\nsecond\rthird\nfourth"
        let editors = try HostedEditors(document: MarkdownDocument(data: Data(original.utf8), encoding: .utf8),
                                        isSplit: false)
        defer { editors.close() }
        let primary = try XCTUnwrap(editors.textViews().first)
        XCTAssertTrue(editors.window.makeFirstResponder(primary))
        editors.undo.event {
            primary.insertText("!", replacementRange: NSRange(location: primary.string.utf16.count, length: 0))
        }
        editors.document.isSplit = true
        editors.renderChanges()
        let (splitPrimary, secondary) = try editors.panes()
        XCTAssertTrue(splitPrimary.undoManager === secondary.undoManager)
        XCTAssertEqual(secondary.string, "first\nsecond\nthird\nfourth!")
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        editors.undo.event {
            secondary.insertText(" / ", replacementRange: NSRange(location: 12, length: 1))
        }
        XCTAssertEqual(try editors.document.value.encodedData(), Data("first\r\nsecond / third\nfourth!".utf8))

        editors.model.closeSourceSplit()
        editors.document.isSplit = false
        editors.renderChanges()
        let remaining = try XCTUnwrap(editors.textViews().first)
        XCTAssertEqual(editors.textViews().count, 1)
        XCTAssertTrue(editors.model.textView === remaining)
        let manager = try XCTUnwrap(remaining.undoManager)
        manager.undo()
        XCTAssertEqual(remaining.string, "first\nsecond\nthird\nfourth!")
        XCTAssertEqual(try editors.document.value.encodedData(), Data((original + "!").utf8))
        manager.undo()
        XCTAssertEqual(remaining.string, "first\nsecond\nthird\nfourth")
        XCTAssertEqual(try editors.document.value.encodedData(), Data(original.utf8))
        manager.redo()
        XCTAssertEqual(remaining.string, "first\nsecond\nthird\nfourth!")
        manager.redo()
        XCTAssertEqual(remaining.string, "first\nsecond / third\nfourth!")
        XCTAssertEqual(try editors.document.value.encodedData(), Data("first\r\nsecond / third\nfourth!".utf8))

        editors.document.isSplit = true
        editors.renderChanges()
        let (reopenedPrimary, reopenedSecondary) = try editors.panes()
        XCTAssertEqual(reopenedPrimary.string, reopenedSecondary.string)
        XCTAssertEqual(reopenedSecondary.string, "first\nsecond / third\nfourth!")
    }

    func testExternalReplacementPreservesEachPanesScrollAndSelections() throws {
        let body = String(repeating: "1234567890\n", count: 500)
        let editors = HostedEditors(document: MarkdownDocument(text: body))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        let panes = [(primary, 110, CGFloat(260)), (secondary, 550, CGFloat(900))]
        for (view, start, top) in panes {
            view.layoutManager?.ensureLayout(for: try XCTUnwrap(view.textContainer))
            view.setSelectedRange(NSRange(location: start, length: 3))
            let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
            clip.scroll(to: NSPoint(x: 0, y: top))
            XCTAssertEqual(clip.bounds.origin.y, top, accuracy: 1)
        }
        editors.document.value = MarkdownDocument(text: body + "changed")
        editors.renderChanges()
        for (view, start, top) in panes {
            XCTAssertEqual(view.string, body + "changed")
            XCTAssertEqual(view.selectedRange(), NSRange(location: start, length: 3))
            XCTAssertEqual(try XCTUnwrap(view.enclosingScrollView).contentView.bounds.origin.y, top, accuracy: 1)
        }
    }

    func testMarkedTextStaysInTheComposingPaneUntilCommit() throws {
        let editors = HostedEditors(document: MarkdownDocument(text: "本文"))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        secondary.setSelectedRange(NSRange(location: 2, length: 0))
        let selection = NSRange(location: NSNotFound, length: 0)
        secondary.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                                replacementRange: selection)
        editors.document.objectWillChange.send()
        editors.renderChanges()

        XCTAssertTrue(secondary.hasMarkedText())
        XCTAssertTrue(editors.host.rootView.session.hasMarkedText)
        XCTAssertEqual(secondary.string, "本文にほんご")
        XCTAssertFalse(primary.hasMarkedText())
        XCTAssertEqual(primary.string, "本文")
        XCTAssertEqual(editors.document.value.text, "本文")

        editors.undo.event { secondary.insertText("日本語", replacementRange: selection) }
        XCTAssertFalse(secondary.hasMarkedText())
        XCTAssertFalse(editors.host.rootView.session.hasMarkedText)
        XCTAssertEqual(secondary.string, "本文日本語")
        XCTAssertEqual(primary.string, "本文日本語")
        XCTAssertEqual(editors.document.value.text, "本文日本語")
        editors.undo.manager.undo()
        XCTAssertEqual(primary.string, "本文")
        XCTAssertEqual(secondary.string, "本文")
        XCTAssertEqual(editors.document.value.text, "本文")
    }

    func testUndoDiscardsUncommittedTextInTheOtherPane() throws {
        let editors = HostedEditors(document: MarkdownDocument(text: "本文"))
        defer { editors.close() }
        let (primary, secondary) = try editors.panes()
        XCTAssertTrue(editors.window.makeFirstResponder(primary))
        editors.undo.event {
            primary.insertText("!", replacementRange: NSRange(location: 2, length: 0))
        }
        XCTAssertTrue(editors.window.makeFirstResponder(secondary))
        secondary.setSelectedRange(NSRange(location: 3, length: 0))
        secondary.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(secondary.hasMarkedText())
        XCTAssertEqual(primary.string, "本文!")

        editors.undo.manager.undo()
        XCTAssertFalse(secondary.hasMarkedText())
        XCTAssertEqual(primary.string, "本文")
        XCTAssertEqual(secondary.string, "本文")
        XCTAssertEqual(editors.document.value.text, "本文")
        editors.undo.manager.redo()
        XCTAssertEqual(primary.string, "本文!")
        XCTAssertEqual(secondary.string, "本文!")
    }

    private enum Pane { case primary, secondary }

    private final class Document: ObservableObject {
        @Published var value: MarkdownDocument
        @Published var isSplit: Bool
        var previewScrolls: [Pane] = []

        init(_ value: MarkdownDocument, isSplit: Bool) {
            self.value = value
            self.isSplit = isSplit
        }
    }

    private struct Host: View {
        @ObservedObject var document: Document
        let model: MarkdownEditorModel
        let session: MarkdownEditorSession

        var body: some View {
            HStack {
                MarkdownTextEditor(text: $document.value.text, model: model, document: $document.value,
                                   pane: .primary, session: session,
                                   onVisibleSourceChange: { _ in document.previewScrolls.append(.primary) })
                if document.isSplit {
                    MarkdownTextEditor(text: $document.value.text, model: model, document: $document.value,
                                       pane: .secondary, session: session,
                                       onVisibleSourceChange: { _ in document.previewScrolls.append(.secondary) })
                }
            }
        }
    }

    @MainActor
    private final class HostedEditors {
        let document: Document
        let model = MarkdownEditorModel()
        let undo = ExplicitEventUndoProvider()
        let host: NSHostingView<Host>
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 380),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)

        init(document: MarkdownDocument, isSplit: Bool = true) {
            self.document = Document(document, isSplit: isSplit)
            host = NSHostingView(rootView: Host(document: self.document, model: model,
                                               session: MarkdownEditorSession()))
            window.delegate = undo
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        func panes() throws -> (EditorTextView, EditorTextView) {
            let views = textViews()
            XCTAssertEqual(views.count, 2)
            return (try XCTUnwrap(views.first), try XCTUnwrap(views.dropFirst().first))
        }

        func textViews() -> [EditorTextView] {
            host.layoutSubtreeIfNeeded()
            return findTextViews(in: host).sorted {
                $0.convert(NSPoint.zero, to: host).x < $1.convert(NSPoint.zero, to: host).x
            }
        }

        func renderChanges() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
        }

        private func findTextViews(in view: NSView) -> [EditorTextView] {
            if let view = view as? EditorTextView { return [view] }
            return view.subviews.flatMap { findTextViews(in: $0) }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
        }
    }
}
