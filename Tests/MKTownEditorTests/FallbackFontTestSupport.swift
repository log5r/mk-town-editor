import AppKit
import CoreText
import XCTest

/// 代替フォントの割り当てを調べるテストの補助。フォント名は OS で変わるため、期待値は実行した環境で求める。
@MainActor
enum FallbackFontTestSupport {
    /// `text` だけを AppKit に補正させたときに、先頭の文字へ付くフォント。
    static func correctedFont(for text: String, base: NSFont) throws -> NSFont {
        let storage = NSTextStorage(string: text, attributes: [.font: base])
        storage.fixAttributes(in: NSRange(location: 0, length: storage.length))
        return try XCTUnwrap(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    }

    /// 前提の確認。AppKit の補正だけでは、ハングルの代替フォントが直後の日本語にも付くこと。
    /// 付かない環境では不具合を再現できないため、テストを省く。
    static func requireInheritedFallback(base: NSFont) throws {
        let japanese = try correctedFont(for: "の", base: base)
        let hangul = try correctedFont(for: "다", base: base)
        let storage = NSTextStorage(string: "다の", attributes: [.font: base])
        storage.fixAttributes(in: NSRange(location: 0, length: storage.length))
        let inherited = storage.attribute(.font, at: 1, effectiveRange: nil) as? NSFont
        try XCTSkipIf(japanese.fontName == hangul.fontName || japanese.fontName == base.fontName
                      || inherited?.fontName != hangul.fontName,
                      "ハングルの代替フォントが日本語に続かない環境")
    }

    /// システムフォントは、同じ書体でも `fontName` が `.AppleSystemUIFont` と `.SFNS-Regular` のどちらにもなる。
    /// Xcode から実行すると、AppKit が編集ビューの本文を後者に置き換えるため、書体の PostScript 名で比べる。
    private static func postScriptName(_ font: NSFont) -> String { CTFontCopyPostScriptName(font) as String }

    static func fontNames(in text: NSAttributedString) -> [String] {
        var names = [String](repeating: "", count: text.length)
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            for index in range.location..<range.upperBound { names[index] = (value as? NSFont)?.fontName ?? "" }
        }
        return names
    }

    /// ハングルは韓国語の、かな・漢字・全角の記号は日本語の代替フォント、ASCII は本文フォントであることを確かめる。
    /// 漢字と記号は、日本語だけの文と同じ代替フォントになる文字だけを渡す。
    static func assertFonts(in text: NSAttributedString, base: NSFont, range: NSRange? = nil,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let japanese = try correctedFont(for: "の", base: base)
        let hangul = try correctedFont(for: "다", base: base)
        let source = text.string as NSString
        let range = range ?? NSRange(location: 0, length: text.length)
        var failures: [String] = []
        for index in range.location..<range.upperBound {
            let character = source.character(at: index)
            let expected: NSFont
            switch character {
            case 0x0A: continue
            case 0..<0x80: expected = base
            case 0xAC00...0xD7A3: expected = hangul
            default: expected = japanese
            }
            let font = text.attribute(.font, at: index, effectiveRange: nil) as? NSFont
            if font.map(postScriptName) != postScriptName(expected) || font?.pointSize != base.pointSize {
                failures.append("\(index) \(source.substring(with: NSRange(location: index, length: 1))): "
                    + "\(font?.fontName ?? "nil") \(font?.pointSize ?? 0), expected \(expected.fontName) \(base.pointSize)")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"), file: file, line: line)
    }
}
