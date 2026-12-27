import Foundation

enum EditorTextTransformation: String, CaseIterable, Sendable {
    case uppercase
    case lowercase
    case capitalized
    case fullwidthToHalfwidth
    case halfwidthToFullwidth
    case hiraganaToKatakana
    case katakanaToHiragana
    case nfc
    case nfd
    case nfkc
    case nfkd
    case normalizeWhitespace

    struct WidthCharacters: OptionSet, Sendable {
        let rawValue: Int

        static let alphanumeric = Self(rawValue: 1 << 0)
        static let symbols = Self(rawValue: 1 << 1)
        static let kana = Self(rawValue: 1 << 2)
        static let all: Self = [.alphanumeric, .symbols, .kana]
    }

    private static let linkDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let angleURL = try! NSRegularExpression(
        pattern: #"<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^\s<>]+>"#
    )
    private static let referenceLink = try! NSRegularExpression(
        pattern: #"!?(?:\[((?:\\.|[^\\\]\n])+)\])(?:\[((?:\\.|[^\\\]\n])*)\])?"#
    )
    // Tabs and alignment spaces in a quote or list prefix can determine the nesting depth.
    private static let markdownPrefix = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:>[ \t]*)*(?:(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)?"#
    )

    static func normalizingWhitespaceForPaste(_ raw: String, dialect: MarkdownDialect) -> String {
        let source = MarkdownTextFormat.normalizedText(raw)
        let range = NSRange(location: 0, length: source.utf16.count)
        return normalizeWhitespace.replacement(in: source, range: range, dialect: dialect) ?? source
    }

    func replacement(in source: String, range: NSRange, widthCharacters: WidthCharacters = .all,
                     protectsMarkdown: Bool = true, dialect: MarkdownDialect = .extended) -> String? {
        let text = source as NSString
        guard range.location >= 0, range.location < text.length, range.length > 0,
              range.length <= text.length - range.location,
              Self.isScalarBoundary(range.location, in: text),
              Self.isScalarBoundary(NSMaxRange(range), in: text) else { return nil }
        let original = text.substring(with: range)
        // The character-conversion preference does not apply to the whitespace commands.
        let result = (protectsMarkdown || self == .normalizeWhitespace)
            ? replacingUnprotectedText(in: source, text: text, range: range,
                                       widthCharacters: widthCharacters, dialect: dialect)
            : transform(in: text, range: range, widthCharacters: widthCharacters)
        // Swift String equality treats both canonical forms as equal.
        return result.utf16.elementsEqual(original.utf16) ? nil : result
    }

    private static func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        offset == text.length || !(0xDC00...0xDFFF).contains(text.character(at: offset))
    }

    private func replacingUnprotectedText(in source: String, text: NSString, range: NSRange,
                                          widthCharacters: WidthCharacters, dialect: MarkdownDialect) -> String {
        let analysis = MarkdownAnalysis(source, dialect: dialect)
        var protectedRanges = analysis.references.values.map(\.sourceRange)
        var inlineScopes = analysis.footnotes.definitionRanges
        if self == .normalizeWhitespace {
            if let frontMatter = analysis.frontMatter { protectedRanges.append(frontMatter.sourceRange) }
            let lines = text.lineRange(for: range)
            protectedRanges += Self.markdownPrefix.matches(in: source, range: lines).map(\.range)
            if dialect == .extended, source.contains("[[") {
                protectedRanges += WorkspaceWikiLinks.links(in: source, analysis: analysis).map(\.targetRange)
                // An embed can name a section as well as a file.
                protectedRanges += WorkspaceDocumentEmbed.links(in: source, analysis: analysis).map {
                    text.lineRange(for: $0.targetRange)
                }
            }
        }
        for block in analysis.blocks where NSIntersectionRange(block.sourceRange, range).length > 0 {
            switch block.kind {
            case .codeBlock:
                protectedRanges.append(block.sourceRange)
            case .paragraph, .heading, .unorderedList, .orderedList:
                inlineScopes.append(block.sourceRange)
            case .table:
                if self == .normalizeWhitespace {
                    protectedRanges.append(block.sourceRange)
                } else if let table = block.table {
                    inlineScopes += MarkdownTableEditing.cellSourceRanges(
                        in: text, table: table, startingAt: block.sourceRange.location)
                }
            case .quote, .horizontalRule, .blank:
                // A quote's child blocks are already in the analysis.
                break
            }
        }
        // Pair backticks only inside an inline block, never with those from a separate code block.
        for scope in inlineScopes where NSIntersectionRange(scope, range).length > 0 {
            let fragment = text.substring(with: scope)
            var inline = Self.protectedInlineRanges(in: fragment, references: analysis.references)
            if self == .normalizeWhitespace, dialect == .extended, fragment.contains("$") {
                if MarkdownMath.displayFormula(fragment) != nil {
                    protectedRanges.append(scope)
                    continue
                }
                inline += MarkdownMath.inlineProofingRanges(in: fragment).filter { !$0.isUnfinished }.map(\.range)
            }
            protectedRanges += inline.map { NSRange(location: scope.location + $0.location, length: $0.length) }
        }
        let full = NSRange(location: 0, length: text.length)
        protectedRanges += Self.linkDetector.matches(in: source, range: full).map(\.range)
        protectedRanges += Self.angleURL.matches(in: source, range: full).map(\.range)

        var protectedOffsets = IndexSet()
        for candidate in protectedRanges {
            let overlap = NSIntersectionRange(range, candidate)
            if overlap.length > 0 {
                protectedOffsets.insert(integersIn: overlap.location..<NSMaxRange(overlap))
            }
        }
        var result = ""
        var cursor = range.location
        for protected in protectedOffsets.rangeView {
            result += transform(in: text, range: NSRange(cursor..<protected.lowerBound), widthCharacters: widthCharacters)
            result += text.substring(with: NSRange(protected))
            cursor = protected.upperBound
        }
        result += transform(in: text, range: NSRange(cursor..<NSMaxRange(range)), widthCharacters: widthCharacters)
        return result
    }

    private static func protectedInlineRanges(in source: String, references: [String: MarkdownReference]) -> [NSRange] {
        let text = source as NSString
        let codeSpans = MarkdownInlineSyntax.codeSpanRanges(in: source)
        var result = codeSpans
        var scopes = [NSRange(location: 0, length: text.length)]
        while let scope = scopes.popLast() {
            guard text.range(of: "[", options: .literal, range: scope).location != NSNotFound else { continue }
            let inline = text.substring(with: scope)
            let links = MarkdownLinkSyntax.inlineLinks(in: inline)
            var inlineLinkOffsets = IndexSet()

            func offset(_ local: NSRange) -> NSRange {
                NSRange(location: scope.location + local.location, length: local.length)
            }

            func protectLink(_ link: NSRange, preservingLabel label: NSRange) {
                // Leave the label editable while keeping the Markdown delimiters and destination.
                result.append(offset(NSRange(link.location..<label.location)))
                result.append(offset(NSRange(NSMaxRange(label)..<NSMaxRange(link))))
            }

            for link in links {
                let location = scope.location + link.range.location
                let start = NSRange(location: location, length: 1)
                guard !MarkdownInlineSyntax.intersects(start, sortedRanges: codeSpans) else { continue }
                protectLink(link.range, preservingLabel: link.labelRange)
                inlineLinkOffsets.insert(integersIn: link.range.location..<NSMaxRange(link.range))
                // A link label may itself contain an image with a relative destination.
                scopes.append(offset(link.labelRange))
            }
            guard !references.isEmpty else { continue }
            let inlineText = inline as NSString
            for match in referenceLink.matches(in: inline, range: NSRange(location: 0, length: scope.length)) {
                let location = match.range.location
                let end = NSMaxRange(match.range)
                let start = NSRange(location: scope.location + location, length: 1)
                guard !inlineLinkOffsets.contains(location),
                      !MarkdownInlineSyntax.intersects(start, sortedRanges: codeSpans),
                      !MarkdownLinkSyntax.isEscaped(inlineText, at: location),
                      end == scope.length || ![40, 58].contains(inlineText.character(at: end)) else { continue }
                let label = match.range(at: 1)
                let identifier = match.range(at: 2)
                let key = inlineText.substring(with: identifier.length > 0 ? identifier : label)
                guard references[MarkdownAnalysis.normalizedReferenceLabel(key)] != nil else { continue }
                if identifier.length > 0 {
                    protectLink(match.range, preservingLabel: label)
                } else {
                    // A shortcut or collapsed reference uses its displayed label as the key.
                    result.append(offset(match.range))
                }
            }
        }
        return result
    }

    private func transform(in source: NSString, range: NSRange, widthCharacters: WidthCharacters) -> String {
        let text = source.substring(with: range)
        switch self {
        case .normalizeWhitespace: return Self.normalizedWhitespace(in: source, range: range)
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        case .capitalized: return Self.capitalizeWordStarts(in: text)
        case .fullwidthToHalfwidth, .halfwidthToFullwidth:
            return Self.convertWidth(in: text, toFullwidth: self == .halfwidthToFullwidth, characters: widthCharacters)
        case .hiraganaToKatakana, .katakanaToHiragana:
            return Self.convertKana(in: text, toKatakana: self == .hiraganaToKatakana)
        case .nfc: return text.precomposedStringWithCanonicalMapping
        case .nfd: return text.decomposedStringWithCanonicalMapping
        case .nfkc:
            // Compose across scalars introduced by compatibility decomposition, such as ｶ + ﾞ.
            return text.decomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
        case .nfkd: return text.decomposedStringWithCompatibilityMapping
        }
    }

    private enum Spacing {
        case separator, invisible

        init?(_ unit: unichar) {
            switch unit {
            // C0/C1 controls except line endings, ASCII space and typographic spaces.
            // Keep ideographic spaces, joiners, variation selectors and bidi controls intact.
            case 0...9, 11...12, 14...32, 0x7F...0x84, 0x86...0xA0,
                 0x1680, 0x2000...0x200A, 0x202F, 0x205F:
                self = .separator
            case 0x00AD, 0x200B, 0xFEFF: // soft hyphen, zero-width space, embedded BOM
                self = .invisible
            default: return nil
            }
        }
    }

    private static func normalizedWhitespace(in text: NSString, range: NSRange) -> String {
        var result = ""
        var unchanged = range.location
        var cursor = range.location
        let end = NSMaxRange(range)
        while cursor < end {
            let start = cursor
            var hasSeparator = false
            var trailingSpaces = 0
            while cursor < end, let kind = Spacing(text.character(at: cursor)) {
                if kind == .separator { hasSeparator = true }
                trailingSpaces = text.character(at: cursor) == 32 ? trailingSpaces + 1 : 0
                cursor += 1
            }
            if cursor == start { cursor += 1; continue }
            let length = cursor - start
            if length == 1 && trailingSpaces == 1 { continue }

            // Selection edges and protected inline spans are not line boundaries.
            let before = start > 0 ? text.character(at: start - 1) : nil
            let after = cursor < text.length ? text.character(at: cursor) : nil
            if let before, Spacing(before) != nil { continue }
            if let after, Spacing(after) != nil { continue }
            let replacement: String
            switch after {
            case nil, 10, 13, 0x85, 0x2028, 0x2029:
                // Do not create a Markdown hard break by exposing a backslash or two spaces.
                if trailingSpaces == length { continue }
                replacement = trailingSpaces >= 2 ? "  " : before == 92 ? " " : ""
            default:
                replacement = hasSeparator ? " " : ""
            }
            result += text.substring(with: NSRange(unchanged..<start))
            result += replacement
            unchanged = cursor
        }
        result += text.substring(with: NSRange(unchanged..<end))
        return result
    }

    private static func capitalizeWordStarts(in text: String) -> String {
        var result = ""
        var cursor = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                 options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            // Foundation word boundaries can fall inside a Swift Character.
            let word = String(text[range])
            result += text[cursor..<range.lowerBound]
            if let initial = word.first {
                result += String(initial).capitalized
                result += word.dropFirst()
            }
            cursor = range.upperBound
        }
        result += text[cursor...]
        return result
    }

    private static func convertWidth(in text: String, toFullwidth: Bool, characters: WidthCharacters) -> String {
        var result = ""
        for character in text {
            let scalars = character.unicodeScalars
            guard let first = scalars.first,
                  let category = widthCategory(of: first),
                  characters.contains(category),
                  !scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x20E3 }) else {
                result.append(character)
                continue
            }
            if category == .kana {
                let original = String(character)
                let converted = original.applyingTransform(.fullwidthToHalfwidth, reverse: toFullwidth) ?? original
                result += toFullwidth && !converted.utf16.elementsEqual(original.utf16)
                    ? converted.precomposedStringWithCanonicalMapping : converted
            } else {
                result += convertWidth(of: first, toFullwidth: toFullwidth)
                result.unicodeScalars.append(contentsOf: scalars.dropFirst())
            }
        }
        return result
    }

    private static func convertWidth(of scalar: Unicode.Scalar, toFullwidth: Bool) -> String {
        switch (toFullwidth, scalar.value) {
        case (true, 0x21...0x7E): return String(Unicode.Scalar(scalar.value + 0xFEE0)!)
        case (false, 0xFF01...0xFF5E): return String(Unicode.Scalar(scalar.value - 0xFEE0)!)
        default:
            let original = String(scalar)
            return original.applyingTransform(.fullwidthToHalfwidth, reverse: toFullwidth) ?? original
        }
    }

    private static func widthCategory(of scalar: Unicode.Scalar) -> WidthCharacters? {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A,
             0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
            return .alphanumeric
        case 0x30A1...0x30FA, 0x30FC...0x30FE, 0xFF66...0xFF9F:
            return .kana
        case 0x20...0x7E, 0xA2, 0xA3, 0xA5, 0xA6, 0xAC, 0xAF, 0x20A9, 0x2985...0x2986,
             0x3000...0x3002, 0x300C, 0x300D, 0x30FB, 0xFF01...0xFF60,
             0xFF61...0xFF65, 0xFFE0...0xFFE6:
            return .symbols
        default: return nil
        }
    }

    private static func convertKana(in text: String, toKatakana: Bool) -> String {
        var result = ""
        for character in text {
            let original = String(character)
            guard let first = character.unicodeScalars.first else { continue }
            switch (toKatakana, first.value) {
            case (true, 0x3041...0x3094), (true, 0x309D...0x309F),
                 (false, 0x30A1...0x30F4), (false, 0x30F7...0x30FA),
                 (false, 0x30FD...0x30FF), (false, 0xFF66...0xFF9D):
                result += original.applyingTransform(.hiraganaToKatakana, reverse: !toKatakana) ?? original
            case (true, 0x3095...0x3096), (false, 0x30F5...0x30F6):
                // The two scripts have corresponding small ka and ke characters.
                let value = toKatakana ? first.value + 0x60 : first.value - 0x60
                result.unicodeScalars.append(Unicode.Scalar(value)!)
                result.unicodeScalars.append(contentsOf: character.unicodeScalars.dropFirst())
            default:
                result.append(character)
            }
        }
        return result
    }
}
