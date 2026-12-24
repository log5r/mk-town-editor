import Foundation

enum MarkdownLineBreak: Hashable, Sendable {
    case soft
    case hard
}

enum MarkdownCalloutKind: String, CaseIterable, Sendable {
    case note = "NOTE"
    case tip = "TIP"
    case important = "IMPORTANT"
    case warning = "WARNING"
    case caution = "CAUTION"

    var title: String {
        switch self {
        case .note: String(localized: "メモ")
        case .tip: String(localized: "ヒント")
        case .important: String(localized: "重要")
        case .warning: String(localized: "警告")
        case .caution: String(localized: "注意")
        }
    }

    var symbolName: String {
        switch self {
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.circle"
        case .warning: "exclamationmark.triangle"
        case .caution: "hand.raised"
        }
    }

    static func parse(_ firstLine: String) -> MarkdownCalloutKind? {
        let marker = firstLine.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard marker.hasPrefix("[!"), marker.hasSuffix("]") else { return nil }
        return MarkdownCalloutKind(rawValue: String(marker.dropFirst(2).dropLast()))
    }
}

struct MarkdownTable: Equatable, Sendable {
    enum Alignment: Hashable, Sendable {
        case leading
        case center
        case trailing
    }

    let header: [String]
    let alignments: [Alignment]
    let rows: [[String]]
    let rowRanges: [NSRange]
}

struct MarkdownTask: Equatable, Sendable {
    let isChecked: Bool
    let content: String
}

struct MarkdownReference: Equatable, Sendable {
    let destination: String
    let title: String?
    let sourceRange: NSRange
}

struct MarkdownFootnote: Equatable, Sendable {
    /// 参照形式では小文字にしたID、インライン形式では記法全体（`^[内容]`）。
    let id: String
    let number: Int
    let content: String
    /// 内容のある範囲。インライン形式では記法全体の範囲で、`firstReferenceRange` と同じ。
    let definitionRange: NSRange
    let firstReferenceRange: NSRange
}

/// 本文に直接書く脚注 `^[内容]`。
enum MarkdownInlineFootnoteSyntax {
    struct Note {
        /// `^[` から `]` まで。
        let range: NSRange
        /// 前後の空白を除いた内容。
        let content: String
    }

    /// 描画で脚注にならないHTML。コメント、書式の要素、コード・リンク・未対応の要素（閉じタグがなければ末尾まで）、
    /// `<https://…>` の順に並べる。`MarkdownSafeHTML` と `MarkdownInlineExtensions` の扱いに合わせる。
    private static let htmlExpression = try! NSRegularExpression(
        pattern: #"(?<!\\)(?:<!--[\s\S]*?-->|<(mark|sup|sub)>[^\r\n]*?</\1>"#
            + #"|<(code|a|script|style|iframe|object|embed|form)(?=[\s/>])(?:[^>]*[^/>])?>[\s\S]*?(?:</\2\s*>|\z)"#
            + #"|<[a-z][a-z0-9+.-]{1,31}:[^\s<>]*>)"#, options: .caseInsensitive)

    /// 1つの段落・見出し・リスト項目・表のセルから脚注を探す。内容は1行に収まり、角括弧の対が取れているものに限る。
    /// 本文の解析と描画は同じ文字列をこの関数に渡し、同じ範囲を脚注とみなす。
    static func notes(in text: String) -> [Note] {
        guard text.contains("^[") else { return [] }
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        var literal = MarkdownInlineSyntax.codeSpanRanges(in: text)
        if text.contains("$") {
            literal += MarkdownMath.inlineProofingRanges(in: text).filter { !$0.isUnfinished }.map(\.range)
        }
        if text.contains("<") {
            // コードの中に書いたタグを、本文のタグと対にしない。
            let prose = MarkdownAnalysis.maskedRegions(in: text, ranges: literal)
            literal += htmlExpression.matches(in: prose, range: full).map(\.range)
        }
        // リンクの中の脚注は扱わない。脚注の中のリンクや、脚注の角括弧から始まるリンクは妨げない。
        let links = MarkdownLinkSyntax.inlineLinks(in: text).map(\.range)
            + WorkspaceWikiLinks.inlineLinks(in: text).map(\.range)
        var literalOffsets = IndexSet()
        for range in literal { literalOffsets.insert(integersIn: range.location..<NSMaxRange(range)) }

        var result: [Note] = []
        var cursor = 0
        while cursor + 1 < source.length {
            let start = cursor
            cursor += 1
            guard source.character(at: start) == 0x5E, source.character(at: start + 1) == 0x5B,
                  !literalOffsets.contains(start),
                  !MarkdownLinkSyntax.isEscaped(source, at: start),
                  !links.contains(where: { NSLocationInRange(start, $0) }),
                  let end = closingBracket(in: source, from: start + 2, literal: literalOffsets) else { continue }
            let content = source.substring(with: NSRange(start + 2..<end)).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { continue }
            result.append(Note(range: NSRange(start..<end + 1), content: content))
            cursor = end + 1
        }
        return result
    }

    private static func closingBracket(in source: NSString, from start: Int, literal: IndexSet) -> Int? {
        var depth = 1
        var index = start
        while index < source.length {
            if literal.contains(index) {
                index += 1
                continue
            }
            switch source.character(at: index) {
            case 0x5C: index += 1
            case 0x0A, 0x0D: return nil
            case 0x5B: depth += 1
            case 0x5D:
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
            index += 1
        }
        return nil
    }
}

struct MarkdownFootnoteIndex: Sendable {
    /// 脚注参照 `[^id]` の照合式。解析・描画・HTML書き出しで共有する。
    static let referenceExpression = try! NSRegularExpression(pattern: #"\[\^([^\]\n]+)\]"#)
    private static let definitionExpression = try! NSRegularExpression(
        pattern: #"^[ ]{0,3}\[\^([^\]\n]+)\]:[ \t]*(.*)$"#)

    /// 描画の途中でインライン形式の脚注と置き換える目印の照合式。U+E002の前の空白は、URLとの区切りとして目印に含める。
    private static let inlineTokenExpression = try! NSRegularExpression(
        pattern: #"(?:\uE000| \uE002)FOOTNOTE([0-9]+)\uE001"#)
    private static let trailingURLExpression = try! NSRegularExpression(
        pattern: #"(?:https?://|www\.)[^\s<>]*$"#, options: .caseInsensitive)

    let entries: [MarkdownFootnote]
    /// 参照形式の定義 `[^id]: 内容` の範囲。本文から除く。インライン形式の脚注は含まない。
    let definitionRanges: [NSRange]
    /// インライン形式の脚注の、内容から番号への対応。
    private let inlineNumbers: [String: Int]

    /// `blocks` はインライン形式の脚注を探す本文のブロック。
    init(source: String, blocks: [MarkdownBlock], references: [String: MarkdownReference] = [:],
         excludedRanges: [NSRange] = []) {
        let hasInlineNotes = source.contains("^[")
        guard hasInlineNotes || source.contains("[^") else {
            entries = []
            definitionRanges = []
            inlineNumbers = [:]
            return
        }
        let codeRanges = blocks.filter { $0.kind == .codeBlock }.map(\.sourceRange)
        let text = source as NSString
        let starts = MarkdownLineIndex(source).starts
        let pattern = Self.definitionExpression
        var definitions: [String: (content: String, range: NSRange)] = [:]
        var definitionRanges: [NSRange] = []
        var lineIndex = 0
        while lineIndex < starts.count {
            let start = starts[lineIndex]
            let end = lineIndex + 1 < starts.count ? starts[lineIndex + 1] : text.length
            let line = text.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .newlines)
            let lineRange = NSRange(location: 0, length: (line as NSString).length)
            guard !codeRanges.contains(where: { NSLocationInRange(start, $0) }),
                  !excludedRanges.contains(where: { NSLocationInRange(start, $0) }),
                  let match = pattern.firstMatch(in: line, range: lineRange) else {
                lineIndex += 1
                continue
            }
            let id = (line as NSString).substring(with: match.range(at: 1)).lowercased()
            var content = (line as NSString).substring(with: match.range(at: 2))
            var lastEnd = end
            var next = lineIndex + 1
            while next < starts.count {
                let continuationStart = starts[next]
                let continuationEnd = next + 1 < starts.count ? starts[next + 1] : text.length
                let continuation = text.substring(with: NSRange(
                    location: continuationStart, length: continuationEnd - continuationStart))
                    .trimmingCharacters(in: .newlines)
                guard continuation.hasPrefix("    ") || continuation.hasPrefix("\t") else { break }
                content += "\n" + (continuation.hasPrefix("\t")
                    ? String(continuation.dropFirst()) : String(continuation.dropFirst(4)))
                lastEnd = continuationEnd
                next += 1
            }
            let range = NSRange(location: start, length: lastEnd - start)
            definitionRanges.append(range)
            if definitions[id] == nil { definitions[id] = (content, range) }
            lineIndex = next
        }
        self.definitionRanges = definitionRanges
        let inlineNotes = hasInlineNotes ? Self.inlineNotes(in: text, blocks: blocks, references: references,
            excludedRanges: definitionRanges + codeRanges + excludedRanges) : []
        let inlineNoteRanges = inlineNotes.map(\.range)
        let referencePattern = Self.referenceExpression
        let inlineCode = MarkdownInlineSyntax.codeSpanRanges(in: source)
        var ordered: [MarkdownFootnote] = []
        var inlineNumbers: [String: Int] = [:]
        var pendingNotes = inlineNotes[...]
        // 参照形式と通し番号にするため、`location` より前のインライン形式の脚注を先に登録する。
        func appendInlineNotes(before location: Int) {
            while let note = pendingNotes.first, note.range.location < location {
                pendingNotes.removeFirst()
                guard inlineNumbers[note.content] == nil else { continue }
                inlineNumbers[note.content] = ordered.count + 1
                ordered.append(MarkdownFootnote(id: "^[\(note.content)]", number: ordered.count + 1,
                    content: note.content, definitionRange: note.range, firstReferenceRange: note.range))
            }
        }
        var seen = Set<String>()
        for match in referencePattern.matches(in: source,
            range: NSRange(location: 0, length: text.length)) {
            appendInlineNotes(before: match.range.location)
            guard !MarkdownInlineSyntax.intersects(match.range, sortedRanges: inlineNoteRanges),
                  !definitionRanges.contains(where: { NSLocationInRange(match.range.location, $0) }),
                  !codeRanges.contains(where: { NSLocationInRange(match.range.location, $0) }),
                  !excludedRanges.contains(where: { NSLocationInRange(match.range.location, $0) }),
                  !inlineCode.contains(where: { NSLocationInRange(match.range.location, $0) }) else { continue }
            let id = text.substring(with: match.range(at: 1)).lowercased()
            guard let definition = definitions[id], seen.insert(id).inserted else { continue }
            ordered.append(MarkdownFootnote(id: id, number: ordered.count + 1,
                content: definition.content, definitionRange: definition.range,
                firstReferenceRange: match.range))
        }
        appendInlineNotes(before: text.length)
        entries = ordered
        self.inlineNumbers = inlineNumbers
    }

    func entry(for id: String) -> MarkdownFootnote? {
        entries.first { $0.id == id.lowercased() }
    }

    /// インラインの記法が対になる範囲（段落・見出し・リスト項目・表のセル）ごとに、原文の位置順で集める。
    private static func inlineNotes(in text: NSString, blocks: [MarkdownBlock],
                                    references: [String: MarkdownReference], excludedRanges: [NSRange])
        -> [MarkdownInlineFootnoteSyntax.Note] {
        var notes: [Int: MarkdownInlineFootnoteSyntax.Note] = [:]
        func collect(_ scope: NSRange) {
            guard text.range(of: "^[", options: .literal, range: scope).location != NSNotFound else { return }
            let fragment = text.substring(with: scope)
            let found = MarkdownInlineFootnoteSyntax.notes(in: fragment)
            // 描画では脚注を目印に置き換えてから参照形式のリンクを探すため、脚注を空白にして同じ範囲を求める。
            let links = found.isEmpty || references.isEmpty ? [] : MarkdownRenderer.referenceMatches(
                in: MarkdownAnalysis.maskedRegions(in: fragment, ranges: found.map(\.range)),
                using: references).map { $0.match.range }
            for note in found where !links.contains(where: { NSLocationInRange(note.range.location, $0) }) {
                let location = scope.location + note.range.location
                guard !excludedRanges.contains(where: { NSLocationInRange(location, $0) }) else { continue }
                notes[location] = .init(range: NSRange(location: location, length: note.range.length),
                                        content: note.content)
            }
        }
        for block in blocks {
            switch block.kind {
            case .paragraph:
                if MarkdownMath.displayFormula(block.content) == nil { collect(block.sourceRange) }
            case .heading, .unorderedList, .orderedList:
                collect(block.sourceRange)
            case .table:
                guard let table = block.table,
                      text.range(of: "^[", options: .literal, range: block.sourceRange).location != NSNotFound
                else { break }
                for cell in MarkdownTableEditing.cellSourceRanges(
                    in: text, table: table, startingAt: block.sourceRange.location) {
                    collect(cell)
                }
            case .quote, .codeBlock, .horizontalRule, .blank:
                // 引用の中身は個々の子ブロックで調べる。
                break
            }
        }
        return notes.values.sorted { $0.range.location < $1.range.location }
    }

    /// 脚注の内容を描くための索引。内容に書いたインライン形式の脚注は、本文に同じ内容の脚注があっても番号にしない。
    var forNoteContent: Self {
        Self(entries: entries, definitionRanges: definitionRanges, inlineNumbers: [:])
    }

    private init(entries: [MarkdownFootnote], definitionRanges: [NSRange], inlineNumbers: [String: Int]) {
        self.entries = entries
        self.definitionRanges = definitionRanges
        self.inlineNumbers = inlineNumbers
    }

    /// `text` のうち、番号の付いたインライン形式の脚注の範囲。
    func inlineNoteRanges(in text: String) -> [NSRange] {
        numberedInlineNotes(in: text).map(\.range)
    }

    private func numberedInlineNotes(in text: String) -> [(range: NSRange, number: Int)] {
        guard !inlineNumbers.isEmpty else { return [] }
        return MarkdownInlineFootnoteSyntax.notes(in: text).compactMap { note in
            inlineNumbers[note.content].map { (note.range, $0) }
        }
    }

    /// インライン形式の脚注を目印に置き換える。内容に含まれる強調やリンクを、本文の一部として解析させないため。
    /// Markdownの解析は空白までをURLとしてリンクにするため、URLの直後の目印は空白で始める。
    func replacingInlineNotes(in text: String) -> String {
        let notes = numberedInlineNotes(in: text)
        guard !notes.isEmpty else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        for note in notes.reversed() {
            let lineStart = source.lineRange(for: NSRange(location: note.range.location, length: 0)).location
            let followsURL = Self.trailingURLExpression.firstMatch(in: text,
                range: NSRange(lineStart..<note.range.location)) != nil
            result.replaceCharacters(in: note.range,
                with: (followsURL ? " \u{E002}" : "\u{E000}") + "FOOTNOTE\(note.number)\u{E001}")
        }
        return result as String
    }

    /// `replacingInlineNotes(in:)` が残した目印の範囲と脚注。
    func inlineTokens(in text: String) -> [(range: NSRange, note: MarkdownFootnote)] {
        guard !inlineNumbers.isEmpty, text.contains("\u{E001}") else { return [] }
        let source = text as NSString
        return Self.inlineTokenExpression.matches(in: text, range: NSRange(location: 0, length: source.length))
            .compactMap { match in
                guard let number = Int(source.substring(with: match.range(at: 1))),
                      entries.indices.contains(number - 1) else { return nil }
                return (match.range, entries[number - 1])
            }
    }

    /// 目印を `replacement` の結果に置き換える。既定では原文の記法に戻す。
    func replacingInlineTokens(in text: String,
                               with replacement: (MarkdownFootnote) -> String = { $0.id }) -> String {
        let tokens = inlineTokens(in: text)
        guard !tokens.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for token in tokens.reversed() {
            result.replaceCharacters(in: token.range, with: replacement(token.note))
        }
        return result as String
    }
}

struct MarkdownBlock: Equatable, Sendable {
    /// 表の見出しと本文のセル。表ブロックの `content` は空なので、セル内のインライン記法はここから調べる。
    var inlineCells: [String] {
        guard let table else { return [] }
        return table.header + table.rows.flatMap { $0 }
    }

    enum Kind: Hashable, Sendable {
        case paragraph
        case heading(level: Int)
        case quote
        case unorderedList
        case orderedList(number: Int)
        case codeBlock
        case table
        case horizontalRule
        case blank
    }

    let id: Int
    let parentID: Int?
    let kind: Kind
    let content: String
    let sourceRange: NSRange
    let codeLanguage: String?
    let codeFenceMarker: Character?
    let codeFenceLength: Int?
    var codeFenceIsUnclosed = false
    let table: MarkdownTable?
    let lineBreaks: [MarkdownLineBreak]
    let sourceIndent: String?
    let nestingDepth: Int

    var task: MarkdownTask? {
        switch kind {
        case .unorderedList, .orderedList: break
        default: return nil
        }
        let text = content.drop(while: { $0 == " " || $0 == "\t" })
        guard text.count >= 3, text.first == "[" else { return nil }
        let marker = text[text.index(after: text.startIndex)]
        guard marker == " " || marker == "\t" || marker == "x" || marker == "X",
              text[text.index(text.startIndex, offsetBy: 2)] == "]" else { return nil }
        var remainder = text.dropFirst(3)
        guard remainder.isEmpty || remainder.first?.isWhitespace == true else { return nil }
        while remainder.first == " " || remainder.first == "\t" {
            remainder = remainder.dropFirst()
        }
        return MarkdownTask(isChecked: marker == "x" || marker == "X", content: String(remainder))
    }

    var calloutKind: MarkdownCalloutKind? {
        guard kind == .quote else { return nil }
        return MarkdownCalloutKind.parse(content.components(separatedBy: "\n").first ?? "")
    }
}

/// One snapshot of a document. Every block refers to the unchanged source text.
struct MarkdownAnalysis: Sendable {
    /// 解析結果ごとに一意な識別子。同じ解析結果に由来する値かを比較なしで判定するために使う。
    final class Identity: Sendable, Equatable {
        static func == (lhs: Identity, rhs: Identity) -> Bool { lhs === rhs }
    }

    let identity = Identity()
    let source: String
    let dialect: MarkdownDialect
    let blocks: [MarkdownBlock]
    let references: [String: MarkdownReference]
    let footnotes: MarkdownFootnoteIndex
    let frontMatter: MarkdownFrontMatter?
    let unfinishedDisplayMathRanges: [NSRange]
    let crossReferences: MarkdownCrossReferences
    /// コードブロック以外のブロックまたは脚注に引用記法 `[@` が含まれるか。
    let containsCitationSyntax: Bool

    init(_ markdown: String, dialect: MarkdownDialect = .extended) {
        source = markdown
        self.dialect = dialect
        let preliminary = Self.parse(markdown, dialect: dialect)
        let frontMatter = dialect == .extended ? MarkdownFrontMatter(source: markdown) : nil
        self.frontMatter = frontMatter
        let index = MarkdownFootnoteIndex(source: dialect == .extended ? markdown : "",
            blocks: preliminary.blocks, references: preliminary.references,
            excludedRanges: [frontMatter?.sourceRange].compactMap { $0 })
        footnotes = index
        let excluded = index.definitionRanges + [frontMatter?.sourceRange].compactMap { $0 }
        let parsed = excluded.isEmpty ? preliminary
            : Self.parse(Self.maskedRegions(in: markdown, ranges: excluded), dialect: dialect)
        let visibleBlocks = parsed.blocks.filter { block in
            !excluded.contains { NSLocationInRange(block.sourceRange.location, $0) }
        }
        blocks = visibleBlocks
        unfinishedDisplayMathRanges = parsed.unfinishedDisplayMathRanges
        references = parsed.references.filter { !$0.key.hasPrefix("^") }
        crossReferences = MarkdownCrossReferences(blocks: dialect == .extended ? visibleBlocks : [])
        containsCitationSyntax = dialect == .extended && (
            visibleBlocks.contains { block in
                block.kind != .codeBlock && (block.content.contains("[@") ||
                    block.inlineCells.contains { $0.contains("[@") })
            } ||
            index.entries.contains { $0.content.contains("[@") })
    }

    var rootBlocks: [MarkdownBlock] { blocks.filter { $0.parentID == nil } }

    /// The table parser retains trimmed cell text. Locate the cells in order within their original row.
    func sourceRanges(for cells: [String], in row: NSRange) -> [NSRange?] {
        let text = source as NSString
        let end = NSMaxRange(row)
        var cursor = row.location
        return cells.map { cell in
            guard !cell.isEmpty else { return nil }
            let range = text.range(of: cell, options: .literal,
                                   range: NSRange(location: cursor, length: end - cursor))
            guard range.location != NSNotFound else { return nil }
            cursor = NSMaxRange(range)
            return range
        }
    }

    static func maskedRegions(in source: String, ranges: [NSRange]) -> String {
        guard !ranges.isEmpty else { return source }
        var units = Array(source.utf16)
        for range in ranges {
            for index in range.location..<NSMaxRange(range) where units[index] != 10 && units[index] != 13 {
                units[index] = 32
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    func children(of block: MarkdownBlock) -> [MarkdownBlock] {
        blocks.filter { $0.parentID == block.id }
    }

    private struct SourceLine {
        let text: String
        let range: NSRange
    }

    private struct Fence {
        let marker: Character
        let length: Int
        let language: String?
        let indentation: Int
    }

    private static let listPattern = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*]|[0-9]{1,9}[.)])[ \t]+(.*)$"#)
    private static let referencePattern = try! NSRegularExpression(
        pattern: #"^[ \t]{0,3}\[([^\]]+)\]:[ \t]*(?:<([^<>]*)>|([^\s]+))(?:[ \t]+(?:\"([^\"]*)\"|'([^']*)'|\(([^)]*)\)))?[ \t]*$"#
    )

    private static func parse(_ markdown: String, dialect: MarkdownDialect) ->
        (blocks: [MarkdownBlock], references: [String: MarkdownReference], unfinishedDisplayMathRanges: [NSRange]) {
        var nextID = 0
        var references: [String: MarkdownReference] = [:]
        var unfinishedDisplayMathRanges: [NSRange] = []
        let blocks = parseLines(sourceLines(markdown), parentID: nil, dialect: dialect,
                                nextID: &nextID, references: &references,
                                unfinishedDisplayMathRanges: &unfinishedDisplayMathRanges)
        return (blocks, references, unfinishedDisplayMathRanges)
    }

    private static func parseLines(
        _ lines: [SourceLine],
        parentID: Int?,
        dialect: MarkdownDialect,
        nextID: inout Int,
        references: inout [String: MarkdownReference],
        unfinishedDisplayMathRanges: inout [NSRange]
    ) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        var listAncestors: [(indent: Int, contentIndent: Int, id: Int, depth: Int)] = []
        var lastClosedDisplayMathEnd: Int?
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)

            if parseQuote(line.text) != nil {
                let quoteID = nextID
                nextID += 1
                let firstLine = line
                var quoteLines: [SourceLine] = []
                var allowsLazyContinuation = false
                var activeFence: Fence?
                while index < lines.count {
                    let current = lines[index]
                    if parseQuote(current.text) != nil {
                        let inner = removeFirstQuoteMarker(current.text)
                        quoteLines.append(SourceLine(text: inner, range: current.range))
                        if let fence = activeFence {
                            if isClosingFence(inner, for: fence) { activeFence = nil }
                            allowsLazyContinuation = false
                        } else if let fence = openingFence(inner) {
                            activeFence = fence
                            allowsLazyContinuation = false
                        } else {
                            allowsLazyContinuation = indentationWidth(inner) < 4 &&
                                isParagraphContinuation(inner)
                        }
                    } else if allowsLazyContinuation && indentationWidth(current.text) < 4 &&
                        isParagraphContinuation(current.text) {
                        quoteLines.append(current)
                    } else {
                        break
                    }
                    index += 1
                }
                let lastRange = quoteLines[quoteLines.count - 1].range
                result.append(MarkdownBlock(
                    id: quoteID, parentID: parentID, kind: .quote,
                    content: quoteLines.map(\.text).joined(separator: "\n"),
                    sourceRange: NSRange(location: firstLine.range.location,
                                         length: NSMaxRange(lastRange) - firstLine.range.location),
                    codeLanguage: nil, codeFenceMarker: nil, codeFenceLength: nil,
                    table: nil,
                    lineBreaks: [], sourceIndent: nil, nestingDepth: 0
                ))
                let contentLines = MarkdownCalloutKind.parse(quoteLines.first?.text ?? "") == nil
                    ? quoteLines : Array(quoteLines.dropFirst())
                result.append(contentsOf: parseLines(contentLines, parentID: quoteID,
                                                     dialect: dialect,
                                                     nextID: &nextID, references: &references,
                                                     unfinishedDisplayMathRanges: &unfinishedDisplayMathRanges))
                listAncestors.removeAll()
                continue
            }

            if let definition = parseReferenceDefinition(line.text),
                (dialect == .extended || !definition.key.hasPrefix("^")),
                result.last(where: { $0.parentID == parentID })?.kind != .paragraph {
                if references[definition.key] == nil {
                    references[definition.key] = MarkdownReference(
                        destination: definition.destination, title: definition.title,
                        sourceRange: line.range
                    )
                }
                index += 1
                continue
            }

            if let fence = openingFence(line.text) {
                let id = nextID
                nextID += 1
                index += 1
                var codeLines: [String] = []
                while index < lines.count && !isClosingFence(lines[index].text, for: fence) {
                    codeLines.append(removingUpToSpaces(lines[index].text, count: fence.indentation))
                    index += 1
                }
                let hasClosingFence = index < lines.count
                if hasClosingFence { index += 1 }
                let end = lines[index - 1].range
                result.append(MarkdownBlock(
                    id: id, parentID: parentID, kind: .codeBlock,
                    content: codeLines.joined(separator: "\n"),
                    sourceRange: NSRange(location: line.range.location, length: NSMaxRange(end) - line.range.location),
                    codeLanguage: fence.language, codeFenceMarker: fence.marker,
                    codeFenceLength: fence.length, codeFenceIsUnclosed: !hasClosingFence, table: nil,
                    lineBreaks: [], sourceIndent: nil, nestingDepth: 0
                ))
                listAncestors.removeAll()
                continue
            }

            let codeIndent = (listAncestors.last?.contentIndent ?? 0) + 4
            if indentationWidth(line.text) >= codeIndent && !trimmed.isEmpty &&
                (listAncestors.last != nil ||
                 result.last(where: { $0.parentID == parentID })?.kind != .paragraph) {
                let id = nextID
                nextID += 1
                let start = index
                var codeLines: [String] = []
                var lastContentIndex = index
                while index < lines.count {
                    let current = lines[index]
                    if current.text.trimmingCharacters(in: .whitespaces).isEmpty {
                        codeLines.append("")
                    } else if indentationWidth(current.text) >= codeIndent {
                        codeLines.append(removingIndentColumns(current.text, count: codeIndent))
                        lastContentIndex = index
                    } else {
                        break
                    }
                    index += 1
                }
                codeLines.removeLast(codeLines.count - (lastContentIndex - start + 1))
                let end = lines[lastContentIndex].range
                result.append(MarkdownBlock(
                    id: id, parentID: listAncestors.last?.id ?? parentID, kind: .codeBlock,
                    content: codeLines.joined(separator: "\n"),
                    sourceRange: NSRange(location: line.range.location,
                                         length: NSMaxRange(end) - line.range.location),
                    codeLanguage: nil, codeFenceMarker: nil, codeFenceLength: nil,
                    table: nil,
                    lineBreaks: [], sourceIndent: String(line.text.prefix(while: { $0 == " " || $0 == "\t" })),
                    nestingDepth: listAncestors.last.map { $0.depth + 1 } ?? 0
                ))
                index = lastContentIndex + 1
                continue
            }

            if dialect == .extended, let end = displayMathEnd(in: lines, from: index) {
                lastClosedDisplayMathEnd = end
                let parent = listAncestors.last
                let isContinuation = parent.map { indentationWidth(line.text) > $0.indent } ?? false
                result.append(MarkdownBlock(
                    id: nextID, parentID: isContinuation ? parent?.id : parentID, kind: .paragraph,
                    content: lines[index...end].map(\.text).joined(separator: "\n"),
                    sourceRange: NSRange(location: line.range.location,
                        length: NSMaxRange(lines[end].range) - line.range.location),
                    codeLanguage: nil, codeFenceMarker: nil, codeFenceLength: nil,
                    table: nil, lineBreaks: [], sourceIndent: nil,
                    nestingDepth: isContinuation ? (parent!.depth + 1) : 0
                ))
                if !isContinuation { listAncestors.removeAll() }
                nextID += 1
                index = end + 1
                continue
            }

            if dialect == .extended, index + 1 < lines.count, indentationWidth(line.text) < 4,
                parseHeading(line.text) == nil, parseList(line.text) == nil,
                !isThematicBreak(line.text),
                let table = parseTableHeader(line.text, delimiter: lines[index + 1].text) {
                let id = nextID
                nextID += 1
                index += 2
                var rows: [[String]] = []
                var rowRanges: [NSRange] = []
                while index < lines.count {
                    let row = lines[index]
                    if displayMathEnd(in: lines, from: index) != nil ||
                        row.text.trimmingCharacters(in: .whitespaces).isEmpty ||
                        openingFence(row.text) != nil || parseQuote(row.text) != nil ||
                        parseHeading(row.text) != nil || isThematicBreak(row.text) ||
                        parseList(row.text) != nil { break }
                    var cells = splitTableRow(row.text).cells
                    if cells.count > table.header.count {
                        cells = Array(cells.prefix(table.header.count))
                    }
                    cells += Array(repeating: "", count: table.header.count - cells.count)
                    rows.append(cells)
                    rowRanges.append(row.range)
                    index += 1
                }
                let end = lines[index - 1].range
                result.append(MarkdownBlock(
                    id: id, parentID: listAncestors.last?.id ?? parentID, kind: .table,
                    content: "", sourceRange: NSRange(location: line.range.location,
                        length: NSMaxRange(end) - line.range.location),
                    codeLanguage: nil, codeFenceMarker: nil, codeFenceLength: nil,
                    table: MarkdownTable(header: table.header, alignments: table.alignments,
                                         rows: rows, rowRanges: rowRanges),
                    lineBreaks: [], sourceIndent: nil,
                    nestingDepth: listAncestors.last.map { $0.depth + 1 } ?? 0
                ))
                continue
            }

            let id = nextID
            nextID += 1
            var blockParentID = parentID
            var kind: MarkdownBlock.Kind
            var content = line.text
            var sourceRange = line.range
            var lineBreaks: [MarkdownLineBreak] = []
            var advance = 1
            var sourceIndent: String?
            var nestingDepth = 0

            if trimmed.isEmpty {
                kind = .blank
                content = ""
                if let parent = listAncestors.last, index + 1 < lines.count,
                   indentationWidth(lines[index + 1].text) > parent.indent {
                    blockParentID = parent.id
                    nestingDepth = parent.depth + 1
                }
            } else if let heading = parseHeading(line.text) {
                kind = .heading(level: heading.level)
                content = heading.content
            } else if isThematicBreak(line.text) {
                kind = .horizontalRule
                content = ""
            } else if let list = parseList(line.text) {
                kind = list.kind
                var parts = [list.content]
                var next = index + 1
                while next < lines.count && isParagraphContinuation(lines[next].text) &&
                    !(dialect == .extended && displayMathEnd(in: lines, from: next) != nil) &&
                    indentationWidth(lines[next].text) > list.indent &&
                    indentationWidth(lines[next].text) < list.contentIndent + 4 &&
                    !(dialect == .extended && next + 1 < lines.count &&
                      parseTableHeader(lines[next].text, delimiter: lines[next + 1].text) != nil) {
                    lineBreaks.append(lineBreak(after: parts[parts.count - 1]))
                    parts.append(withoutLeadingIndent(lines[next].text))
                    next += 1
                }
                content = parts.joined(separator: "\n")
                sourceRange = NSRange(location: line.range.location,
                                      length: NSMaxRange(lines[next - 1].range) - line.range.location)
                advance = next - index
                while let last = listAncestors.last, last.indent >= list.indent {
                    listAncestors.removeLast()
                }
                blockParentID = listAncestors.last?.id ?? parentID
                nestingDepth = listAncestors.count
                sourceIndent = list.sourceIndent
                listAncestors.append((list.indent, list.contentIndent, id, nestingDepth))
            } else {
                kind = .paragraph
                if let parent = listAncestors.last, indentationWidth(line.text) > parent.indent {
                    blockParentID = parent.id
                    nestingDepth = parent.depth + 1
                }
                let isListContinuation = blockParentID != parentID
                var parts = [isListContinuation ? withoutLeadingIndent(line.text) : line.text]
                var next = index + 1
                while next < lines.count &&
                    !(dialect == .extended && displayMathEnd(in: lines, from: next) != nil) &&
                    (isParagraphContinuation(lines[next].text) ||
                     (!isListContinuation && indentationWidth(lines[next].text) >= 4 &&
                      !lines[next].text.trimmingCharacters(in: .whitespaces).isEmpty)) &&
                    (!isListContinuation ||
                     (indentationWidth(lines[next].text) > listAncestors.last!.indent &&
                      indentationWidth(lines[next].text) < listAncestors.last!.contentIndent + 4)) &&
                    !(next + 1 < lines.count &&
                      parseTableHeader(lines[next].text, delimiter: lines[next + 1].text) != nil) {
                    lineBreaks.append(lineBreak(after: parts[parts.count - 1]))
                    parts.append(!isListContinuation ? lines[next].text :
                        withoutLeadingIndent(lines[next].text))
                    next += 1
                }
                if !isListContinuation, next < lines.count,
                    let level = setextUnderlineLevel(lines[next].text) {
                    kind = .heading(level: level)
                    next += 1
                }
                content = parts.joined(separator: "\n")
                sourceRange = NSRange(location: line.range.location,
                                      length: NSMaxRange(lines[next - 1].range) - line.range.location)
                advance = next - index
            }

            if !isList(kind) && blockParentID == parentID { listAncestors.removeAll() }
            result.append(MarkdownBlock(
                id: id, parentID: blockParentID, kind: kind, content: content,
                sourceRange: sourceRange, codeLanguage: nil, codeFenceMarker: nil,
                codeFenceLength: nil, table: nil, lineBreaks: lineBreaks,
                sourceIndent: sourceIndent, nestingDepth: nestingDepth
            ))
            index += advance
        }
        if dialect == .extended,
           let start = lines.lastIndex(where: { $0.text.contains("$$") && MarkdownMath.containsDisplayDelimiter($0.text) }),
           start > (lastClosedDisplayMathEnd ?? -1), let last = lines.last,
           let opener = displayMathOpening(in: lines[start]),
           !MarkdownMath.containsDisplayDelimiter(String(opener.dropFirst(2))),
           !result.contains(where: { block in
               (block.kind == .codeBlock || block.kind == .quote)
                   && NSLocationInRange(lines[start].range.location, block.sourceRange)
           }) {
            let location = lines[start].range.location
            unfinishedDisplayMathRanges.append(NSRange(location: location, length: NSMaxRange(last.range) - location))
        }
        return result
    }

    private static func displayMathOpening(in line: SourceLine) -> String? {
        guard indentationWidth(line.text) < 4 else { return nil }
        let trimmed = line.text.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("$$") ? trimmed : nil
    }

    /// Keep TeX (including blank lines and Markdown-looking commands) in one block.
    private static func displayMathEnd(in lines: [SourceLine], from start: Int) -> Int? {
        guard let first = displayMathOpening(in: lines[start]) else { return nil }
        if MarkdownMath.containsDisplayDelimiter(String(first.dropFirst(2))) {
            return MarkdownMath.displayFormula(first) == nil ? nil : start
        }
        for end in (start + 1)..<lines.count where MarkdownMath.containsDisplayDelimiter(lines[end].text) {
            let content = lines[start...end].map(\.text).joined(separator: "\n")
            return MarkdownMath.displayFormula(content) == nil ? nil : end
        }
        return nil
    }

    private static func sourceLines(_ text: String) -> [SourceLine] {
        let source = text as NSString
        guard source.length > 0 else { return [SourceLine(text: "", range: NSRange(location: 0, length: 0))] }
        var result: [SourceLine] = []
        var cursor = 0
        while cursor < source.length {
            var start = 0
            var end = 0
            var contentsEnd = 0
            source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: cursor, length: 0))
            result.append(SourceLine(
                text: source.substring(with: NSRange(location: start, length: contentsEnd - start)),
                range: NSRange(location: start, length: end - start)
            ))
            cursor = end
        }
        if [10, 13].contains(Int(source.character(at: source.length - 1))) {
            result.append(SourceLine(text: "", range: NSRange(location: source.length, length: 0)))
        }
        return result
    }

    private static func openingFence(_ line: String) -> Fence? {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return nil }
        let remainder = line.dropFirst(indentation)
        let prefix = remainder.prefix(while: { $0 == "`" || $0 == "~" })
        guard prefix.count >= 3, let marker = prefix.first, prefix.allSatisfy({ $0 == marker }) else {
            return nil
        }
        let info = remainder.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        if marker == "`" && info.contains("`") { return nil }
        let language = info.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return Fence(marker: marker, length: prefix.count, language: language, indentation: indentation)
    }

    private static func isClosingFence(_ line: String, for fence: Fence) -> Bool {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return false }
        let trimmed = line.dropFirst(indentation).trimmingCharacters(in: .whitespaces)
        let markerRun = trimmed.prefix(while: { $0 == fence.marker })
        return markerRun.count >= fence.length && trimmed.dropFirst(markerRun.count).isEmpty
    }

    private static func removingUpToSpaces(_ line: String, count: Int) -> String {
        var remainder = line[...]
        for _ in 0..<count where remainder.first == " " {
            remainder = remainder.dropFirst()
        }
        return String(remainder)
    }

    private static func removingIndentColumns(_ line: String, count: Int) -> String {
        var remainder = line[...]
        var width = 0
        while width < count, let first = remainder.first, first == " " || first == "\t" {
            let nextWidth = first == "\t" ? width + 4 - width % 4 : width + 1
            if nextWidth > count {
                return String(repeating: " ", count: nextWidth - count) + remainder.dropFirst()
            }
            width = nextWidth
            remainder = remainder.dropFirst()
        }
        return String(remainder)
    }

    private static func parseHeading(_ line: String) -> (level: Int, content: String)? {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return nil }
        let remainder = line.dropFirst(indentation)
        let marks = remainder.prefix(while: { $0 == "#" })
        guard (1...6).contains(marks.count) else { return nil }
        let afterOpening = remainder.dropFirst(marks.count)
        guard afterOpening.isEmpty || afterOpening.first == " " || afterOpening.first == "\t" else { return nil }
        var content = String(afterOpening).trimmingCharacters(in: .whitespaces)
        let closingCount = content.reversed().prefix(while: { $0 == "#" }).count
        if closingCount > 0 {
            let beforeClosing = content.dropLast(closingCount)
            if beforeClosing.last == " " || beforeClosing.last == "\t" {
                content = String(beforeClosing).trimmingCharacters(in: .whitespaces)
            }
        }
        return (marks.count, content)
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return false }
        let marks = line.dropFirst(indentation).filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let marker = marks.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        return marks.allSatisfy { $0 == marker }
    }

    private static func setextUnderlineLevel(_ line: String) -> Int? {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return nil }
        let trimmed = line.dropFirst(indentation).trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "=" || marker == "-",
              trimmed.allSatisfy({ $0 == marker }) else { return nil }
        return marker == "=" ? 1 : 2
    }

    private static func parseTableHeader(
        _ headerLine: String,
        delimiter: String
    ) -> (header: [String], alignments: [MarkdownTable.Alignment])? {
        let header = splitTableRow(headerLine)
        let delimiterRow = splitTableRow(delimiter)
        guard header.hasPipe || delimiterRow.hasPipe,
              !header.cells.isEmpty, header.cells.count == delimiterRow.cells.count else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in delimiterRow.cells {
            let value = cell.trimmingCharacters(in: .whitespaces)
            let afterLeadingColon = value.hasPrefix(":") ? value.dropFirst() : value[...]
            let core = value.hasSuffix(":") ? afterLeadingColon.dropLast() : afterLeadingColon
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            if value.hasPrefix(":") && value.hasSuffix(":") {
                alignments.append(.center)
            } else if value.hasSuffix(":") {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return (header.cells, alignments)
    }

    static func normalizedReferenceLabel(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func parseReferenceDefinition(_ line: String) ->
        (key: String, destination: String, title: String?)? {
        let source = line as NSString
        guard let match = referencePattern.firstMatch(in: line,
            range: NSRange(location: 0, length: source.length)) else { return nil }
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
        guard let label = group(1), let destination = group(2) ?? group(3) else { return nil }
        let key = normalizedReferenceLabel(label)
        guard !key.isEmpty else { return nil }
        return (key, destination, group(4) ?? group(5) ?? group(6))
    }

    private static func splitTableRow(_ line: String) -> (cells: [String], hasPipe: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let characters = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var index = 0
        var hasPipe = false
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                let start = index
                while index < characters.count && characters[index] == "\\" { index += 1 }
                let count = index - start
                current += String(repeating: "\\", count: count)
                if count % 2 == 1 && index < characters.count && characters[index] == "|" {
                    current.append("|")
                    index += 1
                }
                continue
            }
            if character == "|" {
                hasPipe = true
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if trimmed.first == "|" { cells.removeFirst() }
        let trailingBackslashes = characters.dropLast().reversed().prefix(while: { $0 == "\\" }).count
        if trimmed.last == "|", trailingBackslashes % 2 == 0 {
            cells.removeLast()
        }
        return (cells, hasPipe)
    }

    private static func isParagraphContinuation(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && openingFence(line) == nil && parseQuote(line) == nil &&
            parseHeading(line) == nil && !isThematicBreak(line) &&
            setextUnderlineLevel(line) == nil &&
            parseList(line) == nil
    }

    private static func lineBreak(after line: String) -> MarkdownLineBreak {
        let trailingSpaces = line.reversed().prefix(while: { $0 == " " }).count
        if trailingSpaces >= 2 { return .hard }
        let trailingBackslashes = line.reversed().prefix(while: { $0 == "\\" }).count
        return trailingBackslashes % 2 == 1 ? .hard : .soft
    }

    private static func parseQuote(_ line: String) -> (depth: Int, content: String)? {
        var remainder = line[...]
        var indentation = 0
        while remainder.first == " " && indentation < 4 {
            remainder = remainder.dropFirst()
            indentation += 1
        }
        guard indentation <= 3 else { return nil }
        var depth = 0
        while remainder.first == ">" {
            depth += 1
            remainder = remainder.dropFirst()
            if remainder.first == " " || remainder.first == "\t" { remainder = remainder.dropFirst() }
        }
        return depth > 0 ? (depth, String(remainder)) : nil
    }

    private static func removeFirstQuoteMarker(_ line: String) -> String {
        var remainder = line[...]
        while remainder.first == " " { remainder = remainder.dropFirst() }
        remainder = remainder.dropFirst()
        if remainder.first == " " || remainder.first == "\t" { remainder = remainder.dropFirst() }
        return String(remainder)
    }

    private static func parseList(_ line: String) ->
        (kind: MarkdownBlock.Kind, content: String, indent: Int, contentIndent: Int, sourceIndent: String)? {
        let source = line as NSString
        guard let match = listPattern.firstMatch(in: line, range: NSRange(location: 0, length: source.length)) else {
            return nil
        }
        let sourceIndent = source.substring(with: match.range(at: 1))
        let indent = indentationWidth(sourceIndent)
        let contentIndent = indent + match.range(at: 3).location - match.range(at: 2).location
        let marker = source.substring(with: match.range(at: 2))
        let content = source.substring(with: match.range(at: 3))
        if let number = Int(marker.dropLast()) {
            return (.orderedList(number: number), content, indent, contentIndent, sourceIndent)
        }
        return (.unorderedList, content, indent, contentIndent, sourceIndent)
    }

    private static func indentationWidth(_ line: String) -> Int {
        var width = 0
        for character in line.prefix(while: { $0 == " " || $0 == "\t" }) {
            width += character == "\t" ? 4 - width % 4 : 1
        }
        return width
    }

    private static func withoutLeadingIndent(_ line: String) -> String {
        String(line.drop(while: { $0 == " " || $0 == "\t" }))
    }

    private static func isList(_ kind: MarkdownBlock.Kind) -> Bool {
        switch kind {
        case .unorderedList, .orderedList: true
        default: false
        }
    }
}
