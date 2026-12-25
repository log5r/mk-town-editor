import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

/// ハングルの後の日本語にハングルの代替フォントが付き、文字が小さく見えた不具合（#217）の回帰テスト。
@MainActor
final class EditorMixedScriptFontTests: XCTestCase {
    /// 2行目は、範囲がハングルで始まる場合（`CTLine` では日本語にもハングルの代替フォントが選ばれる）。
    private let mixed = "例えば、「다음」（次の）のような接続副詞 abc\n- 다음のような"
    private var window: NSWindow?
    /// `EditorTextView.commandModel` は弱参照のため、テスト中はここで保持する。
    private var model: MarkdownEditorModel?

    override func tearDown() {
        window = nil
        model = nil
        super.tearDown()
    }

    func testReplacingWholeTextUsesJapaneseFallbackAfterHangul() throws {
        for choice in [EditorFontChoice.monospacedSystem, .system, .menlo] {
            var style = EditorTextStyle()
            style.font = .builtIn(choice)
            let view = makeEditor(style: style)
            let font = try bodyFont(of: view)
            try FallbackFontTestSupport.requireInheritedFallback(base: font)

            view.replaceEditorText(with: "のような\n" + mixed)
            layOut(view)

            try assertFonts(in: view)
            let source = view.string as NSString
            let reference = source.range(of: "のような")
            let afterHangul = source.range(of: "のような", options: .backwards)
            XCTAssertNotEqual(reference, afterHangul)
            // 行末の文字の後には、幅を比べられる次の文字がない。
            for offset in 0..<reference.length - 1 {
                XCTAssertEqual(advance(in: view, at: afterHangul.location + offset),
                               advance(in: view, at: reference.location + offset), accuracy: 0.01)
            }
        }
    }

    func testChangingFontSizeAfterTypingKeepsJapaneseFallback() throws {
        let view = makeEditor()
        try FallbackFontTestSupport.requireInheritedFallback(base: bodyFont(of: view))
        for character in mixed { compose(String(character), into: view) }
        try assertFonts(in: view)

        var style = EditorTextStyle()
        for size in [19.0, 11.0] {
            style.fontSize = size
            style.apply(to: view)
            layOut(view)
            XCTAssertEqual(try bodyFont(of: view).pointSize, CGFloat(size))
            try assertFonts(in: view)
        }
    }

    func testInsertingMixedTextAtOnceUsesJapaneseFallback() throws {
        let view = makeEditor()
        try FallbackFontTestSupport.requireInheritedFallback(base: bodyFont(of: view))
        view.insertText(mixed, replacementRange: NSRange(location: NSNotFound, length: 0))
        layOut(view)
        try assertFonts(in: view)
    }

    func testMarkedTextUsesJapaneseFallbackAfterHangul() throws {
        let view = makeEditor()
        try FallbackFontTestSupport.requireInheritedFallback(base: bodyFont(of: view))
        view.setMarkedText("다음のような", selectedRange: NSRange(location: 6, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        layOut(view)
        XCTAssertTrue(view.hasMarkedText())
        try assertFonts(in: view)
    }

    func testReplacingCharactersUsesJapaneseFallback() throws {
        let view = makeEditor()
        try FallbackFontTestSupport.requireInheritedFallback(base: bodyFont(of: view))
        view.replaceEditorText(with: "前の行\n\n次の行")
        layOut(view)
        view.replaceEditorCharacters(in: NSRange(location: 4, length: 0), with: mixed)
        layOut(view)
        try assertFonts(in: view)
        // ハングルの直後に、レイアウトを待たずに続けて挿入する。
        view.replaceEditorText(with: "다음")
        view.replaceEditorCharacters(in: NSRange(location: 2, length: 0), with: "のような")
        view.replaceEditorCharacters(in: NSRange(location: 2, length: 0), with: "（次の）")
        layOut(view)
        try assertFonts(in: view)
    }

    func testHostedEditorUsesJapaneseFallbackOnOpenAndExternalChange() async throws {
        let box = TextBox(text: mixed)
        let host = NSHostingView(rootView: Host(box: box, model: MarkdownEditorModel()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        self.window = window
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(findEditor(in: host))
        try FallbackFontTestSupport.requireInheritedFallback(base: bodyFont(of: view))
        layOut(view)
        XCTAssertEqual(view.string, mixed)
        try assertFonts(in: view)

        let changed = "- 1\n" + mixed
        box.text = changed
        for _ in 0..<50 where view.string != changed {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(view.string, changed)
        layOut(view)
        try assertFonts(in: view)
        window.contentView = nil
    }

    func testFontContainingJapaneseIsKept() throws {
        var style = EditorTextStyle()
        style.font = .family("Hiragino Sans")
        let view = makeEditor(style: style)
        let font = try bodyFont(of: view)
        try XCTSkipIf(font.familyName != "Hiragino Sans", "ヒラギノ角ゴシックがない環境")
        view.replaceEditorText(with: mixed)
        layOut(view)
        let names = FallbackFontTestSupport.fontNames(in: try XCTUnwrap(view.textStorage))
        for (index, character) in mixed.utf16.enumerated() where !(0xAC00...0xD7A3).contains(character) {
            XCTAssertEqual(names[index], font.fontName, "\(index)")
        }
    }

    // MARK: - Preview

    /// プレビューの文字列は `NSTextView` で描くため、編集画面と同じ補正を受ける。
    /// 全体を1つのビューで描くプレビューと、ブロックごとに描く構造化プレビューの両方を確かめる。
    func testPreviewUsesJapaneseFallbackAfterHangul() throws {
        let source = "例えば、「다음」（次の）のような接続副詞 abc"
        for (onRevealSource, viewCount) in [(nil, 1), ({ _ in }, 2)] as [(((NSRange) -> Void)?, Int)] {
            let preview = PreviewLayoutTestSupport.preview("\(source)\n\n- \(source)\n", onRevealSource: onRevealSource)
            try PreviewLayoutTestSupport.hosted(preview) { host in
                let views = PreviewLayoutTestSupport.textViews(in: host).filter { $0.string.contains(source) }
                XCTAssertEqual(views.count, viewCount)
                var checked = 0
                for view in views {
                    let storage = try XCTUnwrap(view.textStorage)
                    let text = storage.string as NSString
                    var range = text.range(of: source)
                    while range.location != NSNotFound {
                        // 英数字には代替フォントが付かないので、行末の「abc」が本文フォントになる。
                        let base = try XCTUnwrap(storage.attribute(.font, at: range.upperBound - 1,
                                                                   effectiveRange: nil) as? NSFont)
                        try FallbackFontTestSupport.requireInheritedFallback(base: base)
                        try FallbackFontTestSupport.assertFonts(in: storage, base: base, range: range)
                        checked += 1
                        range = text.range(of: source, range: NSRange(location: range.upperBound,
                                                                      length: text.length - range.upperBound))
                    }
                }
                XCTAssertEqual(checked, 2)
            }
        }
    }

    /// 代替フォントを付ける処理は `layoutManager` に触れず、TextKit 2 のまま描く。
    func testPreviewTextViewKeepsTextKit2() throws {
        let base = NSFont.systemFont(ofSize: 13)
        try FallbackFontTestSupport.requireInheritedFallback(base: base)
        let source = "例えば、「다음」（次の）のような接続副詞"
        let view = HoverPreviewTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.textStorage?.setAttributedString(NSAttributedString(string: source, attributes: [.font: base]))
        try FallbackFontTestSupport.assertFonts(in: XCTUnwrap(view.textStorage), base: base)
        XCTAssertNotNil(view.textLayoutManager)
    }

    // MARK: - Helpers

    private final class TextBox: ObservableObject {
        @Published var text: String
        init(text: String) { self.text = text }
    }

    private struct Host: View {
        @ObservedObject var box: TextBox
        let model: MarkdownEditorModel

        var body: some View { MarkdownTextEditor(text: $box.text, model: model) }
    }

    private func findEditor(in view: NSView) -> EditorTextView? {
        if let editor = view as? EditorTextView { return editor }
        return view.subviews.lazy.compactMap { self.findEditor(in: $0) }.first
    }

    /// 編集画面（`MarkdownTextEditor`）と同じく、プレーンテキストで本文フォントを設定した編集ビュー。
    private func makeEditor(style: EditorTextStyle = EditorTextStyle()) -> EditorTextView {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.layoutManager?.delegate = view
        view.isRichText = false
        view.allowsUndo = true
        style.apply(to: view)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        self.window = window
        let model = MarkdownEditorModel()
        self.model = model
        model.connect(view)
        view.commandModel = model
        return view
    }

    private func bodyFont(of view: EditorTextView) throws -> NSFont { try XCTUnwrap(view.appliedBodyFont) }

    private func assertFonts(in view: EditorTextView, file: StaticString = #filePath, line: UInt = #line) throws {
        try FallbackFontTestSupport.assertFonts(in: XCTUnwrap(view.textStorage), base: bodyFont(of: view),
                                                file: file, line: line)
    }

    /// IME と同じく、マーク付きテキストで変換してから確定する。
    private func compose(_ text: String, into view: NSTextView) {
        view.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        layOut(view)
    }

    /// レイアウトで `NSTextStorage` の属性補正を確定させる。
    private func layOut(_ view: NSTextView) {
        guard let layoutManager = view.layoutManager, let container = view.textContainer else { return }
        layoutManager.ensureLayout(for: container)
    }

    /// 次の文字までの横の距離。
    private func advance(in view: NSTextView, at location: Int) -> CGFloat {
        guard let layoutManager = view.layoutManager else { return 0 }
        let glyph = layoutManager.glyphIndexForCharacter(at: location)
        return layoutManager.location(forGlyphAt: glyph + 1).x - layoutManager.location(forGlyphAt: glyph).x
    }
}
