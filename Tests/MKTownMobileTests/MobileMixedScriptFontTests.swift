import CoreText
import SwiftUI
import UIKit
import XCTest
@testable import MKTownEditorMobile

/// ハングルの後の日本語がハングルの代替フォントで小さく描かれた不具合（#217）の、iPhone版の回帰テスト。
///
/// `UITextView` はテキストストレージのフォントを補正せず、レイアウトのときに Core Text が代替フォントを選ぶ。
/// そのため、表示する段落（`NSTextParagraph`）に付いたフォントと、レイアウトした文字の幅を調べる。
@MainActor
final class MobileMixedScriptFontTests: XCTestCase {
    /// 3行目と4行目は、Core Text が日本語にハングルの代替フォントを選ぶ場合（行頭と空白の後のハングル）。
    private let mixed = "のような\n例えば、「다음」（次の）のような接続副詞 abc\n- 다음のような\n日本語 다음のような"

    private final class EditorBox: ObservableObject {
        @Published var text = ""
        @Published var focused = false
        @Published var findShown = false
        @Published var dynamicTypeSize = DynamicTypeSize.large
        @Published var font = MobileEditorFont.default
        let selection = MobileTextSelection()
    }

    private struct EditorContainer: View {
        @ObservedObject var model: EditorBox
        var body: some View {
            MobileMarkdownTextView(text: $model.text, selection: model.selection, isFocused: $model.focused,
                                   isFindNavigatorPresented: $model.findShown, font: model.font)
                .environment(\.dynamicTypeSize, model.dynamicTypeSize)
        }
    }

    func testSettingTextUsesJapaneseFallbackAfterHangul() async throws {
        for choice in [MobileEditorFont.monospacedSystem, .system, .menlo, .serifSystem] {
            let model = EditorBox()
            model.text = mixed
            model.font = choice
            let (window, editor) = try await showEditor(model)
            defer { window.isHidden = true }
            let base = MobileMarkdownTextView.font(for: .large, choice: choice)
            try requireInheritedFallback(base: base)
            try assertDisplayedFonts(in: editor, base: base, "\(choice)")
            assertKanaWidthsMatch(in: editor, "\(choice)")
        }
    }

    func testChangingFontAndTextSizeKeepsJapaneseFallback() async throws {
        let model = EditorBox()
        model.text = mixed
        let (window, editor) = try await showEditor(model)
        defer { window.isHidden = true }
        try requireInheritedFallback(base: MobileMarkdownTextView.font(for: .large))
        for (choice, size) in [(MobileEditorFont.menlo, DynamicTypeSize.large), (.serifSystem, .large),
                               (.monospacedSystem, .accessibility2), (.monospacedSystem, .xSmall)] {
            model.font = choice
            model.dynamicTypeSize = size
            let base = MobileMarkdownTextView.font(for: size, choice: choice)
            for _ in 0..<50 where editor.font != base { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(editor.font, base, "\(choice) \(size)")
            try assertDisplayedFonts(in: editor, base: base, "\(choice) \(size)")
            assertKanaWidthsMatch(in: editor, "\(choice) \(size)")
        }
    }

    /// 1文字ずつ入力しても、Core Text はレイアウトのたびに代替フォントを選び直す。
    func testTypingAndOutsideChangesUseJapaneseFallbackAndKeepBodyFontForLaterInput() async throws {
        let model = EditorBox()
        let (window, editor) = try await showEditor(model)
        defer { window.isHidden = true }
        let base = MobileMarkdownTextView.font(for: .large)
        try requireInheritedFallback(base: base)
        for character in mixed { editor.insertText(String(character)) }
        XCTAssertEqual(editor.text, mixed)
        try assertDisplayedFonts(in: editor, base: base, "typed")
        assertKanaWidthsMatch(in: editor, "typed")

        // 日本語の直後に入力した英数字は本文フォントのままになる。
        editor.insertText(" abc")
        editor.insertText("다음（次の）")
        try assertDisplayedFonts(in: editor, base: base, "typed after Japanese")

        let changed = "- 다음のような abc\n" + mixed
        model.text = changed
        for _ in 0..<50 where editor.text != changed { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(editor.text, changed)
        try assertDisplayedFonts(in: editor, base: base, "outside change")
        assertKanaWidthsMatch(in: editor, "outside change")
    }

    /// 日本語を収録する本文フォントでは、日本語のフォントを変えない。
    func testFontContainingJapaneseIsKept() async throws {
        let model = EditorBox()
        model.text = mixed
        model.font = .hiraginoSans
        let (window, editor) = try await showEditor(model)
        defer { window.isHidden = true }
        let base = MobileMarkdownTextView.font(for: .large, choice: .hiraginoSans)
        try XCTSkipIf(base.fontName != "HiraginoSans-W3", "ヒラギノ角ゴシックがない環境")
        let displayed = try displayedText(in: editor)
        for (index, character) in mixed.utf16.enumerated() where !(0xAC00...0xD7A3).contains(character) {
            XCTAssertEqual((displayed.attribute(.font, at: index, effectiveRange: nil) as? UIFont)?.fontName,
                           base.fontName, "\(index)")
        }
    }

    // MARK: - Helpers

    private func showEditor(_ model: EditorBox) async throws -> (UIWindow, UITextView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: EditorContainer(model: model))
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<100 where textViews(in: host.view).first?.window == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        return (window, try XCTUnwrap(textViews(in: host.view).first))
    }

    private func textViews(in view: UIView) -> [UITextView] {
        (view as? UITextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    /// `text` だけを補正したときに、先頭の文字へ付くフォント。フォント名は OS で変わるため、実行した環境で求める。
    private func correctedFont(for text: String, base: UIFont) throws -> UIFont {
        let storage = NSTextStorage(string: text, attributes: [.font: base])
        storage.fixAttributes(in: NSRange(location: 0, length: storage.length))
        return try XCTUnwrap(storage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
    }

    /// 前提の確認。Core Text だけでは、行頭のハングルの代替フォントが直後の日本語にも付くこと。
    /// 付かない環境では不具合を再現できないため、テストを省く。
    private func requireInheritedFallback(base: UIFont) throws {
        let japanese = try correctedFont(for: "の", base: base)
        let hangul = try correctedFont(for: "다", base: base)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "다の", attributes: [.font: base]))
        let runs = try XCTUnwrap(CTLineGetGlyphRuns(line) as? [CTRun])
        let inherited = try XCTUnwrap(runs.last.map { CTRunGetAttributes($0) as NSDictionary }?[kCTFontAttributeName as String])
        try XCTSkipIf(japanese.fontName == hangul.fontName || japanese.fontName == base.fontName
                      || (inherited as? UIFont)?.fontName != hangul.fontName,
                      "ハングルの代替フォントが日本語に続かない環境")
    }

    /// レイアウトに使われる段落の文字列をつないだもの。`UITextView` は TextKit 2 のままであること。
    private func displayedText(in editor: UITextView) throws -> NSAttributedString {
        let manager = try XCTUnwrap(editor.textLayoutManager)
        editor.layoutIfNeeded()
        let result = NSMutableAttributedString()
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let paragraph = fragment.textElement as? NSTextParagraph { result.append(paragraph.attributedString) }
            return true
        }
        XCTAssertEqual(result.string, editor.text)
        return result
    }

    /// 表示では、ハングルと日本語が続く部分で、ハングルが韓国語の、かな・漢字・全角の記号が日本語の代替フォントになる。
    /// 英数字は本文フォントになる。テキストストレージ、`font`、入力属性は本文フォントのままになる。
    private func assertDisplayedFonts(in editor: UITextView, base: UIFont, _ message: String,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let japanese = try correctedFont(for: "の", base: base)
        let hangul = try correctedFont(for: "다", base: base)
        let displayed = try displayedText(in: editor)
        let source = displayed.string as NSString
        func isHangul(_ index: Int) -> Bool { (0xAC00...0xD7A3).contains(source.character(at: index)) }
        func fontDescription(at index: Int) -> String {
            let font = displayed.attribute(.font, at: index, effectiveRange: nil) as? UIFont
            return "\(font?.fontName ?? "nil") \(font?.pointSize ?? 0)"
        }
        var failures: [String] = []
        var mixedRuns = 0
        var index = 0
        while index < source.length {
            guard source.character(at: index) >= 0x80 else {
                if fontDescription(at: index) != "\(base.fontName) \(base.pointSize)" {
                    failures.append("\(index): \(fontDescription(at: index)), expected the body font")
                }
                index += 1
                continue
            }
            // 本文フォントにない文字が続く範囲。代替フォントが1種類の範囲は差し替えず、Core Text に選ばせる。
            var end = index
            while end < source.length, source.character(at: end) >= 0x80 { end += 1 }
            let run = index..<end
            index = end
            guard run.contains(where: isHangul), !run.allSatisfy(isHangul) else { continue }
            mixedRuns += 1
            for position in run {
                let expected = isHangul(position) ? hangul : japanese
                if fontDescription(at: position) != "\(expected.fontName) \(base.pointSize)" {
                    failures.append("\(position) \(source.substring(with: NSRange(location: position, length: 1))): "
                        + "\(fontDescription(at: position)), expected \(expected.fontName) \(base.pointSize)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(mixedRuns, 3, message, file: file, line: line)
        XCTAssertTrue(failures.isEmpty, message + "\n" + failures.joined(separator: "\n"), file: file, line: line)

        var stored: Set<String> = []
        editor.textStorage.enumerateAttribute(.font, in: NSRange(location: 0, length: editor.textStorage.length)) { value, _, _ in
            stored.insert((value as? UIFont)?.fontName ?? "nil")
        }
        XCTAssertEqual(stored, [base.fontName], message, file: file, line: line)
        XCTAssertEqual(editor.font, base, message, file: file, line: line)
        XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, base, message, file: file, line: line)
        XCTAssertNotNil(editor.textLayoutManager, message, file: file, line: line)
    }

    /// ハングルの後の「のような」の幅が、ハングルを含まない1行目の「のような」と同じであること。
    /// 修正前は、17pt の等幅のシステムフォントで約64ptに対して約59ptだった。
    private func assertKanaWidthsMatch(in editor: UITextView, _ message: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let source = editor.text as NSString
        // 行頭から始まる「のような」を基準にする。
        let lineStart = source.range(of: "\nのような\n")
        let reference = width(of: lineStart.location == NSNotFound ? source.range(of: "のような")
                              : NSRange(location: lineStart.location + 1, length: 4), in: editor)
        XCTAssertGreaterThan(reference, 0, message, file: file, line: line)
        var search = NSRange(location: 0, length: source.length)
        var checked = 0
        while case let range = source.range(of: "다음のような", range: search), range.location != NSNotFound {
            let kana = NSRange(location: range.location + 2, length: 4)
            XCTAssertEqual(width(of: kana, in: editor), reference, accuracy: 1, "\(message) \(range.location)",
                           file: file, line: line)
            checked += 1
            search = NSRange(location: range.upperBound, length: source.length - range.upperBound)
        }
        XCTAssertGreaterThanOrEqual(checked, 2, message, file: file, line: line)
    }

    private func width(of range: NSRange, in editor: UITextView) -> CGFloat {
        editor.layoutIfNeeded()
        guard let start = editor.position(from: editor.beginningOfDocument, offset: range.location),
              let end = editor.position(from: start, offset: range.length),
              let textRange = editor.textRange(from: start, to: end) else { return 0 }
        return editor.firstRect(for: textRange).width
    }
}
