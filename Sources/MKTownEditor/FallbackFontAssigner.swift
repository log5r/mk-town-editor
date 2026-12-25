import CoreText
#if os(macOS)
import AppKit
typealias FallbackFont = NSFont
#else
import UIKit
typealias FallbackFont = UIFont
#endif

/// 本文フォントにない文字に、文字ごとに選んだ代替フォントを先に付ける（#217）。
///
/// AppKit の属性補正（`NSTextStorage.fixAttributes(in:)`）は、直前の文字に割り当てた代替フォントが次の文字も
/// 表示できると、そのフォントを使い続ける。ハングルに付く Apple SD Gothic Neo はかなと一部の漢字も持つため、
/// ハングルの直後の日本語まで同じフォントになり、かなの幅が狭く、文字が小さく見える。
/// 先に付けておいた代替フォントは、AppKit の補正では変わらない。
///
/// 代替フォントは、1文字ずつ入力したときと同じく、前後の文字によらず書記素ごとに選ぶ。`CTLine` に続けて渡して
/// 選ばせると、範囲がハングルで始まるとき（行頭や空白の後の「다음のような」）に日本語にもハングルの
/// 代替フォントが選ばれるため、使わない。
///
/// macOS の `NSTextStorage` には、デリゲートの `textStorage(_:willProcessEditing:range:changeInLength:)` から使う。
/// 編集の処理の外で `NSTextStorage` の属性を読むと、遅延していた AppKit の補正が先に走る。読めるのは
/// 補正済みのフォントになり、本文フォントにない文字を見つけられない。自分でデリゲートにならない `NSTextView` は、
/// `shared` をテキストストレージのデリゲートにする。
///
/// iOS の `UITextView` はテキストストレージのフォントを補正せず、レイアウトのときに Core Text が代替フォントを選ぶ。
/// Core Text も、行頭や空白の後のハングルの代替フォントを日本語に使い続ける。ストレージの `.font` を変えると
/// `UITextView.font` と入力属性が代替フォントになるため、`displayText(for:range:)` で表示用の段落だけに付ける。
/// このファイルは macOS版と iPhone版の両方のターゲットに登録する。
@MainActor
final class FallbackFontAssigner: NSObject {
    static let shared = FallbackFontAssigner()

    /// 覚えておく本文フォントの数の上限。1つの表は約64KB。
    static let maximumTableCount = 16

    private var tables: [String: FallbackFontTable] = [:]
    var tableCount: Int { tables.count }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(fontSetDidChange(_:)),
            name: Self.fontSetChangedNotification, object: nil)
    }

    #if os(macOS)
    private static let fontSetChangedNotification = NSFont.fontSetChangedNotification
    #else
    private static let fontSetChangedNotification
        = Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String)
    #endif

    /// `range` の中で、複数の代替フォントが混ざる部分だけに代替フォントを付ける。
    /// 1種類しか使わない部分は AppKit の補正でも同じ結果になるため、属性を変えない。
    /// 本文フォントは各文字の `.font` とする。
    func assignFonts(in text: NSMutableAttributedString, range: NSRange) {
        assignFonts(in: text, ranges: mixedRanges(in: text, range: range))
    }

    /// `range` の文字列の複写に代替フォントを付けて返す。`text` は変えない。付けるフォントがなければ `nil`。
    /// `NSTextContentStorageDelegate` の `textContentStorage(_:textParagraphWith:)` から、段落ごとに使う。
    func displayText(for text: NSMutableAttributedString, range: NSRange) -> NSAttributedString? {
        let mixed = mixedRanges(in: text, range: range)
        guard !mixed.isEmpty else { return nil }
        let copy = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
        assignFonts(in: copy, ranges: mixed.map {
            ($0.font, NSRange(location: $0.range.location - range.location, length: $0.range.length))
        })
        return copy
    }

    /// `range` を `.font` の区間に分け、区間ごとに、複数の代替フォントが混ざる部分を本文フォントとともに返す。
    private func mixedRanges(in text: NSMutableAttributedString, range: NSRange) -> [(font: FallbackFont, range: NSRange)] {
        guard range.length > 0 else { return [] }
        // `string` は編集のたびに全文の複写を作ることがあるため使わない。
        let source = text.mutableString
        var mixed: [(font: FallbackFont, range: NSRange)] = []
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? FallbackFont else { return }
            for part in table(for: font).mixedRanges(in: source, range: run) { mixed.append((font, part)) }
        }
        return mixed
    }

    private func assignFonts(in text: NSMutableAttributedString, ranges: [(font: FallbackFont, range: NSRange)]) {
        let source = text.mutableString
        // 同じ文字の代替フォントを何度も探さないよう、本文フォントごとに覚える。
        var fallbacks: [FallbackFont: [String: FallbackFont]] = [:]
        for (font, part) in ranges {
            assignFonts(in: text, source: source, range: part, base: font, fallbacks: &fallbacks[font, default: [:]])
        }
    }

    /// `range` の書記素ごとに代替フォントを付ける。同じフォントが続く間はまとめて付ける。
    private func assignFonts(in text: NSMutableAttributedString, source: NSString, range: NSRange,
                             base: FallbackFont, fallbacks: inout [String: FallbackFont]) {
        var pending: (font: FallbackFont, range: NSRange)?
        func applyPending() {
            guard let pending, pending.font != base else { return }
            text.addAttribute(.font, value: pending.font, range: pending.range)
        }
        var location = range.location
        while location < range.upperBound {
            let cluster = NSIntersectionRange(source.rangeOfComposedCharacterSequence(at: location), range)
            let character = source.substring(with: cluster)
            let fallback: FallbackFont
            if let known = fallbacks[character] {
                fallback = known
            } else {
                fallback = Self.fallbackFont(for: character, base: base)
                fallbacks[character] = fallback
            }
            if let current = pending, current.font == fallback {
                pending = (fallback, NSUnionRange(current.range, cluster))
            } else {
                applyPending()
                pending = (fallback, cluster)
            }
            location = cluster.upperBound
        }
        applyPending()
    }

    private static func fallbackFont(for character: String, base: FallbackFont) -> FallbackFont {
        // ゼロ幅の空白などは表示する字形がない。AppKit の補正と同じく本文フォントのままにする。
        guard let first = character.unicodeScalars.first, !first.properties.isDefaultIgnorableCodePoint else { return base }
        let font = createFallbackFont(for: character, base: base)
        // 結合文字のために、元の文字を表示できないフォントが選ばれることがある。
        return FallbackFontTable.canDisplay(first, in: font) ? font : createFallbackFont(for: String(first), base: base)
    }

    fileprivate static func createFallbackFont(for string: String, base: FallbackFont) -> FallbackFont {
        CTFontCreateForString(base, string as CFString, CFRange(location: 0, length: string.utf16.count)) as FallbackFont
    }

    private func table(for font: FallbackFont) -> FallbackFontTable {
        if let table = tables[font.fontName] { return table }
        if tables.count >= Self.maximumTableCount { tables.removeAll() }
        let table = FallbackFontTable(font: font)
        tables[font.fontName] = table
        return table
    }

    @objc nonisolated private func fontSetDidChange(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.tables.removeAll() }
        } else {
            Task { @MainActor in self.tables.removeAll() }
        }
    }
}

#if os(macOS)
/// 自分でテキストストレージのデリゲートにならない `NSTextView` は、`shared` をデリゲートにする。
/// `NSTextStorage.delegate` は弱参照だが、`shared` は解放されない。
extension FallbackFontAssigner: @MainActor NSTextStorageDelegate {
    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        assignFonts(in: textStorage, range: editedRange)
    }
}
#endif

/// 1つの本文フォントについて、文字ごとの代替フォントの種類を覚える表。種類は文字サイズによらない。
@MainActor
private final class FallbackFontTable {
    private enum Kind {
        static let unresolved: UInt8 = 0
        /// 本文フォントで表示する文字と、改行などの制御文字。AppKit はここで代替フォントを選び直す。
        static let body: UInt8 = 1
        /// 結合文字など、前の文字に従う文字。
        static let mark: UInt8 = 2
        /// これ以上の値は、代替フォントの番号。
        static let firstFallback: UInt8 = 3
    }

    private static let bodyCharacters = CharacterSet.newlines
    private static let marks = CharacterSet.nonBaseCharacters
        .union(CharacterSet(charactersIn: "\u{1F3FB}"..."\u{1F3FF}"))
    private static let chunkLength = 4096

    private let font: FallbackFont
    /// 基本多言語面の文字の種類。
    private var kinds = [UInt8](repeating: Kind.unresolved, count: 0x10000)
    private var supplementaryKinds: [UInt32: UInt8] = [:]
    /// 代替フォントの PostScript 名。添字に `Kind.firstFallback` を足した値が番号になる。
    private var fallbackNames: [String] = []

    init(font: FallbackFont) { self.font = font }

    /// 本文フォントにない文字が続く範囲のうち、2種類以上の代替フォントを使うものを返す。
    func mixedRanges(in source: NSString, range: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        var start: (location: Int, kind: UInt8)?
        var isMixed = false

        func endRange(at end: Int) {
            if let start, isMixed {
                // 書記素の途中で分けない。本文フォントにある絵文字から始まる連結などが当たる。
                let part = NSRange(location: start.location, length: end - start.location)
                result.append(NSIntersectionRange(source.rangeOfComposedCharacterSequences(for: part), range))
            }
            start = nil
            isMixed = false
        }

        var buffer = [UniChar](repeating: 0, count: min(Self.chunkLength, range.length))
        var location = range.location
        while location < range.upperBound {
            var count = min(buffer.count, range.upperBound - location)
            source.getCharacters(&buffer, range: NSRange(location: location, length: count))
            // サロゲートペアを読み込みの境目で分けない。
            if count > 1, location + count < range.upperBound, UTF16.isLeadSurrogate(buffer[count - 1]) { count -= 1 }
            var index = 0
            while index < count {
                let position = location + index
                var scalar = UInt32(buffer[index])
                index += 1
                if UTF16.isLeadSurrogate(buffer[index - 1]), index < count, UTF16.isTrailSurrogate(buffer[index]) {
                    scalar = 0x10000 + ((scalar - 0xD800) << 10) + (UInt32(buffer[index]) - 0xDC00)
                    index += 1
                }
                switch kind(of: scalar) {
                case Kind.body: endRange(at: position)
                case Kind.mark: break
                case let fallback:
                    if let start { isMixed = isMixed || fallback != start.kind } else { start = (position, fallback) }
                }
            }
            location += count
        }
        endRange(at: range.upperBound)
        return result
    }

    static func canDisplay(_ scalar: Unicode.Scalar, in font: FallbackFont) -> Bool {
        let characters = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        return CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
    }

    private func kind(of scalar: UInt32) -> UInt8 {
        if scalar < 0x10000 {
            let known = kinds[Int(scalar)]
            if known != Kind.unresolved { return known }
            let kind = resolveKind(of: scalar)
            kinds[Int(scalar)] = kind
            return kind
        }
        if let known = supplementaryKinds[scalar] { return known }
        let kind = resolveKind(of: scalar)
        supplementaryKinds[scalar] = kind
        return kind
    }

    private func resolveKind(of value: UInt32) -> UInt8 {
        guard let scalar = Unicode.Scalar(value) else { return Kind.body }
        // U+FFFC はプレビューの画像や数式の位置を表す。フォントを変えない。
        if value == 0xFFFC || scalar.properties.generalCategory == .control
            || Self.bodyCharacters.contains(scalar) { return Kind.body }
        if Self.marks.contains(scalar) || scalar.properties.isDefaultIgnorableCodePoint { return Kind.mark }
        if Self.canDisplay(scalar, in: font) { return Kind.body }
        let fallback = FallbackFontAssigner.createFallbackFont(for: String(scalar), base: font)
        let name = CTFontCopyPostScriptName(fallback) as String
        if let index = fallbackNames.firstIndex(of: name) { return Kind.firstFallback + UInt8(index) }
        // 番号が足りなくなることは実際にはない。超えた分は判定に使わない。
        guard fallbackNames.count < Int(UInt8.max - Kind.firstFallback) else { return Kind.mark }
        fallbackNames.append(name)
        return Kind.firstFallback + UInt8(fallbackNames.count - 1)
    }
}
