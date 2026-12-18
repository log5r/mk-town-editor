import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorDisplayLayoutTests: XCTestCase {
    func testReadOnlyEditorDoesNotLayOutEntireDocumentBeforeReceivingWidth() throws {
        let source = String(repeating: "## 節 日本語の本文を折り返す。[[ノート]]\n", count: 600)
        let model = MarkdownEditorModel()
        // 表示幅が決まるとレイアウトは無効になるので、作成中の進捗を記録する。
        var laidOutBeforeSizing: [ObjectIdentifier: Int] = [:]
        let observation = NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification)
            .sink { notification in
                guard let view = notification.object as? EditorTextView,
                      let manager = view.layoutManager else { return }
                let id = ObjectIdentifier(view)
                let offset = view.frame.width == 0 ? manager.firstUnlaidCharacterIndex() : 0
                laidOutBeforeSizing[id] = max(laidOutBeforeSizing[id, default: 0], offset)
            }
        defer { observation.cancel() }
        let host = NSHostingView(rootView: MarkdownTextEditor(text: .constant(source), model: model,
            usesSharedAnalysis: true, isEditable: false))
        let window = makeWindow(host)
        defer { window.contentView = nil }
        let editor = try XCTUnwrap(model.textView as? EditorTextView)
        let offset = try XCTUnwrap(laidOutBeforeSizing[ObjectIdentifier(editor)])
        XCTAssertLessThan(offset, source.utf16.count)
        XCTAssertEqual(editor.string, source)
        XCTAssertFalse(editor.isEditable)
        XCTAssertTrue(editor.isSelectable)
        let end = NSRange(location: source.utf16.count - 4, length: 3)
        model.selectAndReveal(end)
        XCTAssertEqual(editor.selectedRange(), end)
        XCTAssertGreaterThan(editor.visibleRect.minY, 0)
    }

    func testReopeningEditorRestoresScrollBeyondInitialViewport() throws {
        let source = String(repeating: "日本語の本文\n", count: 600)
        let model = MarkdownEditorModel()
        model.restorePosition(selection: NSRange(location: 0, length: 0), scrollY: 1_200)
        let host = NSHostingView(rootView: MarkdownTextEditor(text: .constant(source), model: model,
            usesSharedAnalysis: true, isEditable: false))
        let window = makeWindow(host)
        defer { window.contentView = nil }
        let scroll = try XCTUnwrap(model.textView?.enclosingScrollView)
        XCTAssertEqual(scroll.contentView.bounds.minY, 1_200, accuracy: 1)
    }

    func testPageGuideFollowsBodyFontAndRemainsReachableWithoutWrapping() throws {
        let source = "全角と ASCII"
        let model = MarkdownEditorModel()
        func view(enabled: Bool, wrapsLines: Bool = false, size: Double = 16) -> MarkdownTextEditor {
            MarkdownTextEditor(text: .constant(source), model: model,
                textStyle: EditorTextStyle(fontSize: size),
                layoutOptions: EditorLayoutOptions(wrapsLines: wrapsLines,
                    showsPageGuide: enabled, pageGuideColumn: 80))
        }
        let host = NSHostingView(rootView: view(enabled: true))
        let window = makeWindow(host)
        defer { window.contentView = nil }
        let editor = try XCTUnwrap(model.textView as? EditorTextView)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let font = try XCTUnwrap(editor.appliedBodyFont)
        let columnWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let container = try XCTUnwrap(editor.textContainer)
        let start = editor.textContainerOrigin.x + container.lineFragmentPadding
        let guide = try XCTUnwrap(editor.pageGuideX)
        XCTAssertEqual(guide, start + 80 * columnWidth, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(editor.frame.width, guide + editor.textContainerInset.width)
        XCTAssertGreaterThan(editor.frame.width, scroll.contentSize.width)
        // AppKit can apply a second resize after the scroll view's layout pass.
        editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: editor.frame.height))
        editor.frame.size.width = scroll.contentSize.width
        XCTAssertGreaterThanOrEqual(editor.frame.width, guide + editor.textContainerInset.width)
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.x = guide
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        let visible = editor.convert(clip.bounds, from: clip)
        XCTAssertLessThan(visible.minX, guide)
        XCTAssertGreaterThan(visible.maxX, guide)

        host.rootView = view(enabled: true, wrapsLines: true, size: 20)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(try XCTUnwrap(editor.pageGuideX), guide)
        XCTAssertLessThanOrEqual(editor.frame.width, scroll.contentSize.width + 0.5)

        host.rootView = view(enabled: false, wrapsLines: true, size: 20)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(editor.pageGuideX)
        XCTAssertEqual(editor.string, source)
    }

    func testScrollPastEndExtendsScrollRangeAndClampsWhenDisabled() throws {
        let source = String(repeating: "編集する行です。\n", count: 60)
        let model = MarkdownEditorModel()
        func view(percentage: Int?) -> MarkdownTextEditor {
            MarkdownTextEditor(text: .constant(source), model: model,
                layoutOptions: EditorLayoutOptions(scrollsPastEnd: percentage != nil,
                    scrollPastEndPercentage: percentage ?? 50))
        }
        let host = NSHostingView(rootView: view(percentage: nil))
        let window = makeWindow(host)
        defer { window.contentView = nil }
        let editor = try XCTUnwrap(model.textView as? EditorTextView)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let clip = scroll.contentView
        let manager = try XCTUnwrap(editor.layoutManager)
        manager.ensureLayout(for: try XCTUnwrap(editor.textContainer))
        let normalHeight = clip.documentRect.height
        let normalLimit = bottomOrigin(of: clip).y

        host.rootView = view(percentage: 50)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(clip.documentRect.height - normalHeight, clip.bounds.height / 2, accuracy: 1)
        XCTAssertEqual(bottomOrigin(of: clip).y - normalLimit, clip.bounds.height / 2, accuracy: 1)

        host.rootView = view(percentage: 100)
        host.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: 450, height: 360))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(clip.documentRect.height - normalHeight, clip.bounds.height, accuracy: 1)
        clip.scroll(to: bottomOrigin(of: clip))
        scroll.reflectScrolledClipView(clip)
        XCTAssertGreaterThan(clip.bounds.minY, normalLimit)
        XCTAssertEqual(editor.firstVisibleSourceLocation(in: scroll), source.utf16.count)
        let visible = editor.convert(clip.bounds, from: clip)
        XCTAssertTrue(MarkdownLineNumberLayout.labels(in: editor, visibleRect: visible).isEmpty)

        host.rootView = view(percentage: nil)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(clip.documentRect.height, normalHeight, accuracy: 1)
        XCTAssertLessThanOrEqual(clip.bounds.minY, bottomOrigin(of: clip).y + 0.5)
        XCTAssertEqual(editor.string, source)
    }

    func testVisibleSourceUsesStartOfIndentedVisualFragment() throws {
        let source = "前の行\n    " + String(repeating: "長い行の続きです。", count: 100)
        let model = MarkdownEditorModel()
        let host = NSHostingView(rootView: MarkdownTextEditor(text: .constant(source), model: model,
            layoutOptions: EditorLayoutOptions(indentsWrappedLines: true, wrappedLineIndent: 3)))
        let window = makeWindow(host)
        defer { window.contentView = nil }
        let editor = try XCTUnwrap(model.textView as? EditorTextView)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(for: container)
        var fragments: [(NSRect, NSRange)] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            fragments.append((rect, range))
        }
        XCTAssertGreaterThan(fragments.count, 3)
        let (rect, range) = try XCTUnwrap(fragments.dropFirst(2).first)
        XCTAssertGreaterThan(rect.minX, 0)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX,
            y: rect.minY + editor.textContainerOrigin.y + 1))
        let expected = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil).location
        XCTAssertEqual(editor.firstVisibleSourceLocation(in: scroll), expected)
        let locations = try XCTUnwrap(editor.visibleSourceLocations(in: scroll))
        XCTAssertEqual(locations.lowerBound, expected)
        XCTAssertGreaterThan(locations.upperBound, expected)
    }

    private func makeWindow(_ content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 300),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        return window
    }

    private func bottomOrigin(of clip: NSClipView) -> NSPoint {
        let proposed = NSRect(origin: NSPoint(x: clip.bounds.minX, y: clip.documentRect.maxY),
                             size: clip.bounds.size)
        return clip.constrainBoundsRect(proposed).origin
    }
}
