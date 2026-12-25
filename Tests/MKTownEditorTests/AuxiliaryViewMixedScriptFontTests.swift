import AppKit
import CoreText
import SwiftUI
import XCTest
@testable import MKTownEditor

/// 編集画面とプレビュー以外で利用者の文章を表示する箇所でも、ハングルの後の日本語に
/// ハングルの代替フォントが付かないことを確かめる（#217）。
@MainActor
final class AuxiliaryViewMixedScriptFontTests: XCTestCase {
    /// 2行目は、範囲がハングルで始まる場合（Core Text も日本語にハングルの代替フォントを選ぶ）。
    private let mixed = "例えば、「다음」（次の）のような接続副詞 abc\n- 다음のような"
    private var window: NSWindow?

    override func tearDown() {
        window?.contentView = nil
        window = nil
        super.tearDown()
    }

    func testGitDiffUsesJapaneseFallbackAfterHangul() throws {
        let diff = " 前の行\n+" + mixed.replacingOccurrences(of: "\n", with: "\n+")
        let view = try hostedTextView(GitDiffTextView(presentation: GitDiffPresentation(diff)))
        try assertFonts(in: view, containing: "例えば")
    }

    func testScriptLogUsesJapaneseFallbackAfterHangul() throws {
        // ログの先頭は英数字にする。先頭が日本語のログを `string` で置き換えると、全文がその代替フォントを
        // 引き継ぐ別の問題がある（docs/editor-fallback-font-inheritance.md と同じ原因）。
        let scroll = ScriptController.textView("$ run\n" + mixed)
        let view = try XCTUnwrap(scroll.documentView as? NSTextView)
        try assertFonts(in: view, containing: "例えば")
        // ログの更新は `string` を置き換える。
        view.string = "- 다음のような\n" + mixed
        try assertFonts(in: view, containing: "例えば")
    }

    func testRecognizedTextEditorUsesJapaneseFallbackAfterHangul() throws {
        let model = MarkdownEditorModel()
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        editor.string = "abc"
        editor.commandModel = model
        model.connect(editor)
        let source = try XCTUnwrap(ImageImportSource(data: ImageImportFixture.scan()))
        let session = ImageImportSession(source: source, target: try XCTUnwrap(ImageImportTarget(editor)),
                                         extractText: false)
        session.transcript = mixed
        let view = try hostedTextView(RecognizedTextEditor(session: session))
        try assertFonts(in: view, containing: "例えば")
        // 認識結果は編集できる。ペーストのように、混在した文字列を1回で挿入する。
        view.insertText("다음（次の）\n", replacementRange: NSRange(location: 0, length: 0))
        try assertFonts(in: view, containing: "例えば")
    }

    func testPDFExportUsesJapaneseFallbackAfterHangul() async throws {
        let line = "例えば、「다음」（次の）のような接続副詞 abc"
        let markdown = "\(line)\n\n- 다음のような abc\n\n# 다음のような abc\n"
        let views = [
            try MarkdownPDFExporter.printableView(markdown, documentURL: nil, printInfo: NSPrintInfo()),
            try await MarkdownPDFExporter.printableViewAsync(markdown, documentURL: nil, printInfo: NSPrintInfo())
        ]
        for view in views {
            let storage = try XCTUnwrap(view.textStorage)
            try assertFonts(in: storage, where: line)
            // 箇条書きと見出し（太字）。それぞれの「abc」のフォントを本文フォントとする。
            let text = storage.string as NSString
            var search = NSRange(location: 0, length: text.length)
            var checked = 0
            while case let range = text.range(of: "다음のような abc", range: search), range.location != NSNotFound {
                try assertFonts(in: storage, range: range)
                checked += 1
                search = NSRange(location: range.upperBound, length: text.length - range.upperBound)
            }
            XCTAssertEqual(checked, 2)
        }
    }

    /// スライドは `NSAttributedString` を直接描く。Core Text は、付いているフォントで表示できる文字のフォントを変えない。
    func testSlidePageContentUsesJapaneseFallbackAfterHangul() async throws {
        let html = MarkdownHTMLExporter.render(mixed, documentURL: nil, dialect: .extended)
        let imported = [
            try NSAttributedString(data: Data(html.utf8), options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue
            ], documentAttributes: nil),
            try await DocumentWork.loadHTML(html)
        ]
        for imported in imported {
            let content = MarkdownSlidePDFExporter.pageContent(imported)
            let text = content.string as NSString
            let first = text.range(of: "例えば、「다음」（次の）のような接続副詞 abc")
            let second = text.range(of: "다음のような")
            XCTAssertNotEqual(first.location, NSNotFound)
            XCTAssertNotEqual(second.location, NSNotFound)
            let base = try XCTUnwrap(content.attribute(.font, at: first.upperBound - 1, effectiveRange: nil) as? NSFont)
            try FallbackFontTestSupport.requireInheritedFallback(base: base)
            try FallbackFontTestSupport.assertFonts(in: content, base: base, range: first)
            try FallbackFontTestSupport.assertFonts(in: content, base: base, range: second)

            // 描画に使われるフォント。行がハングルで始まっても、かなは日本語の代替フォントで描かれる。
            let japanese = try FallbackFontTestSupport.correctedFont(for: "の", base: base)
            let line = CTLineCreateWithAttributedString(content.attributedSubstring(from: second))
            let runs = try XCTUnwrap(CTLineGetGlyphRuns(line) as? [CTRun])
            var drawn: [String] = []
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = try XCTUnwrap(attributes[kCTFontAttributeName as String] as? NSFont)
                if CTRunGetStringRange(run).location >= 2 { drawn.append(CTFontCopyPostScriptName(font) as String) }
            }
            XCTAssertFalse(drawn.isEmpty)
            XCTAssertEqual(Set(drawn), [CTFontCopyPostScriptName(japanese) as String])
        }
    }

    // MARK: - Helpers

    private func hostedTextView(_ content: some View) throws -> NSTextView {
        let host = NSHostingView(rootView: content.frame(width: 500, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        self.window = window
        host.layoutSubtreeIfNeeded()
        return try XCTUnwrap(textView(in: host))
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.textView(in: $0) }.first
    }

    /// `needle` を含むビューの全文を調べる。本文フォントは、英数字に付いているフォントとする。
    private func assertFonts(in view: NSTextView, containing needle: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        if let layoutManager = view.layoutManager, let container = view.textContainer {
            layoutManager.ensureLayout(for: container)
        }
        let storage = try XCTUnwrap(view.textStorage, file: file, line: line)
        XCTAssertTrue(storage.string.contains(needle), file: file, line: line)
        try assertFonts(in: storage, range: NSRange(location: 0, length: storage.length), file: file, line: line)
    }

    private func assertFonts(in storage: NSTextStorage, where needle: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let range = (storage.string as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, file: file, line: line)
        try assertFonts(in: storage, range: range, file: file, line: line)
    }

    /// 範囲の中の「abc」に付いているフォントを本文フォントとして調べる。
    private func assertFonts(in storage: NSTextStorage, range: NSRange,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let ascii = (storage.string as NSString).range(of: "abc", range: range)
        XCTAssertNotEqual(ascii.location, NSNotFound, file: file, line: line)
        let base = try XCTUnwrap(storage.attribute(.font, at: ascii.location, effectiveRange: nil) as? NSFont,
                                 file: file, line: line)
        try FallbackFontTestSupport.requireInheritedFallback(base: base)
        try FallbackFontTestSupport.assertFonts(in: storage, base: base, range: range, file: file, line: line)
    }
}
