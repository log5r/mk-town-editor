import AppKit
import XCTest
@testable import MKTownEditor

/// 代替フォントを先に付ける処理そのものを、`NSMutableAttributedString` に対して確かめる（#217）。
@MainActor
final class FallbackFontAssignerTests: XCTestCase {
    private let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private func assigned(_ text: String, font: NSFont) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font])
        FallbackFontAssigner().assignFonts(in: result, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// 処理の結果を `NSTextStorage` に入れ、AppKit の補正まで済ませたもの。
    private func corrected(_ text: NSAttributedString) -> NSTextStorage {
        let storage = NSTextStorage(attributedString: text)
        storage.fixAttributes(in: NSRange(location: 0, length: storage.length))
        return storage
    }

    func testTextWithSingleFallbackFontIsUnchanged() {
        for text in ["", "plain ASCII\n- 1\n", "日本語と English の段落。「引用」と（括弧）\n次の行", "다음 문장"] {
            XCTAssertEqual(assigned(text, font: mono),
                           NSMutableAttributedString(string: text, attributes: [.font: mono]), text)
        }
    }

    func testJapaneseAfterHangulUsesJapaneseFallback() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        // ハングルで始まる範囲では、`CTLine` もハングルの代替フォントを日本語に選ぶ。
        for text in ["例えば、「다음」（次の）のような接続副詞 abc", "다음のような", "- 다음、（次の）", "のような다음のような"] {
            try FallbackFontTestSupport.assertFonts(in: corrected(assigned(text, font: mono)), base: mono)
        }
    }

    /// AppKit は全角の空白をまたいでも、ハングルの代替フォントを使い続ける。
    func testJapaneseAfterHangulAndIdeographicSpaceUsesJapaneseFallback() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        for text in ["다음　のような", "다음　　（次の）", "のような　다음　のような"] {
            try FallbackFontTestSupport.assertFonts(in: corrected(assigned(text, font: mono)), base: mono)
        }
    }

    func testSimplifiedChineseDoesNotChangeFollowingKana() throws {
        let japanese = try FallbackFontTestSupport.correctedFont(for: "の", base: mono)
        let chinese = try FallbackFontTestSupport.correctedFont(for: "简", base: mono)
        try XCTSkipIf(japanese.fontName == chinese.fontName, "簡体字に別の代替フォントが付かない環境")
        let names = FallbackFontTestSupport.fontNames(in: corrected(assigned("中文简体の字", font: mono)))
        XCTAssertEqual(names[2], chinese.fontName)
        XCTAssertEqual(names[4], japanese.fontName)
    }

    func testGraphemeClustersKeepOneFont() throws {
        for font in [mono, NSFont.systemFont(ofSize: 13), try XCTUnwrap(NSFont(name: "Menlo", size: 13))] {
            let text = "다👍🏽の🇯🇵か\u{3099}다👨‍👩‍👧の❤️‍🔥다か\u{3099}"
            let names = FallbackFontTestSupport.fontNames(in: corrected(assigned(text, font: font)))
            var location = 0
            for character in text {
                let length = character.utf16.count
                XCTAssertEqual(Set(names[location..<location + length]).count, 1, "\(character) \(font.fontName)")
                location += length
            }
        }
    }

    /// プレビューの画像や数式の位置を表す文字のフォントは変えない。
    func testAttachmentCharacterKeepsItsFont() {
        let text = assigned("다の\u{FFFC}다の", font: mono)
        XCTAssertEqual(text.attribute(.font, at: 2, effectiveRange: nil) as? NSFont, mono)
    }

    func testOnlyTheGivenRangeIsChanged() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        let text = NSMutableAttributedString(string: "다の\n다の", attributes: [.font: mono])
        FallbackFontAssigner().assignFonts(in: text, range: NSRange(location: 3, length: 2))
        let names = FallbackFontTestSupport.fontNames(in: text)
        XCTAssertEqual(Set(names[0..<3]), [mono.fontName])
        XCTAssertFalse(names[3...].contains(mono.fontName))
    }

    /// 表示用の複写は、同じ範囲に `assignFonts` を行った結果と一致し、元の文字列を変えない。
    func testDisplayTextMatchesAssignedFontsWithoutChangingTheSource() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        let source = "前の行\n- 다음のような abc\n次の行"
        let text = NSMutableAttributedString(string: source, attributes: [.font: mono])
        let original = NSAttributedString(attributedString: text)
        let paragraph = (source as NSString).paragraphRange(for: NSRange(location: 5, length: 0))
        let assigner = FallbackFontAssigner()
        let display = try XCTUnwrap(assigner.displayText(for: text, range: paragraph))
        XCTAssertEqual(text, original)
        XCTAssertEqual(display, assigned(source, font: mono).attributedSubstring(from: paragraph))
        XCTAssertNotEqual(display, original.attributedSubstring(from: paragraph))
        // 代替フォントが1種類の段落には、差し替える文字列がない。
        XCTAssertNil(assigner.displayText(for: text, range: NSRange(location: 0, length: 4)))
        XCTAssertNil(assigner.displayText(for: text, range: NSRange(location: 0, length: 0)))
    }

    /// 自分でデリゲートにならない `NSTextView` は、共有のインスタンスをテキストストレージのデリゲートにする。
    func testSharedAssignerWorksAsTextStorageDelegate() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        let storage = NSTextStorage()
        storage.delegate = FallbackFontAssigner.shared
        storage.setAttributedString(NSAttributedString(string: "- 다음のような", attributes: [.font: mono]))
        try FallbackFontTestSupport.assertFonts(in: storage, base: mono)
        storage.replaceCharacters(in: NSRange(location: 0, length: 0),
                                  with: NSAttributedString(string: "다음（次の）\n", attributes: [.font: mono]))
        try FallbackFontTestSupport.assertFonts(in: storage, base: mono)
    }

    /// 長い文書は区切って読む。サロゲートペアや混在部分が区切りに重なっても結果は変わらない。
    func testMixedTextAcrossReadBoundaries() throws {
        try FallbackFontTestSupport.requireInheritedFallback(base: mono)
        let mixed = "다😀の"
        let expected = FallbackFontTestSupport.fontNames(in: corrected(assigned(mixed, font: mono)))
        for prefix in 4090...4097 {
            let text = String(repeating: "a", count: prefix) + mixed
            let names = FallbackFontTestSupport.fontNames(in: corrected(assigned(text, font: mono)))
            XCTAssertEqual(Array(names[prefix...]), expected, "\(prefix)")
        }
    }

    func testTablesAreLimitedAndDiscardedWhenFontsChange() {
        let assigner = FallbackFontAssigner()
        let names = NSFontManager.shared.availableFonts.filter { !$0.hasPrefix(".") }
        for name in names.prefix(FallbackFontAssigner.maximumTableCount * 2) {
            guard let font = NSFont(name: name, size: 13) else { continue }
            let text = NSMutableAttributedString(string: "a", attributes: [.font: font])
            assigner.assignFonts(in: text, range: NSRange(location: 0, length: 1))
            XCTAssertLessThanOrEqual(assigner.tableCount, FallbackFontAssigner.maximumTableCount)
        }
        XCTAssertGreaterThan(assigner.tableCount, 0)
        NotificationCenter.default.post(name: NSFont.fontSetChangedNotification, object: nil)
        XCTAssertEqual(assigner.tableCount, 0)
    }

    /// 乱数で作った混在文字列で、AppKit の補正まで済ませた結果が、書記素を1つずつ補正した結果と一致する。
    /// 続けて補正したときだけ前の文字の代替フォントが続くので、1つずつの結果が前後によらない代替フォントになる。
    func testRandomMixedTextMatchesCorrectionOfEachCharacter() throws {
        let pool = ["あ", "の", "ア", "漢", "続", "接", "、", "。", "「", "」", "（", "）", "ー", "다", "음", "한",
                    "简", "体", "们", "體", "繁", "ไ", "ท", "ع", "ر", "😀", "👍🏽", "a", "Z", "1", " ", "-", "*",
                    "\n", "\t", "é", "ω", "я", "…", "—", "“", "→", "①", "㈱", "ｶ", "Ａ", "～", "・", "々", "〜",
                    "🇯🇵", "e\u{301}", "か\u{3099}", "❤️", "❤️‍🔥", "\u{1112}\u{1161}\u{11AB}", "葛\u{E0100}", "1️⃣", "\u{3000}", "\u{200B}"]
        let fonts = [mono, .systemFont(ofSize: 13), .boldSystemFont(ofSize: 15),
                     try XCTUnwrap(NSFont(name: "Menlo", size: 13))]
        var generator = SplitMix64(state: 217)
        for font in fonts {
            for _ in 0..<150 {
                let text = (0..<Int.random(in: 1...40, using: &generator))
                    .map { _ in pool.randomElement(using: &generator)! }.joined()
                XCTAssertEqual(FallbackFontTestSupport.fontNames(in: corrected(assigned(text, font: font))),
                               separatelyCorrectedFontNames(text, font: font), "\(font.fontName) \(text.debugDescription)")
            }
        }
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    private func separatelyCorrectedFontNames(_ text: String, font: NSFont) -> [String] {
        let source = text as NSString
        var names: [String] = []
        while names.count < source.length {
            let cluster = source.rangeOfComposedCharacterSequence(at: names.count)
            names += FallbackFontTestSupport.fontNames(in: corrected(NSAttributedString(
                string: source.substring(with: cluster), attributes: [.font: font])))
        }
        return names
    }
}
