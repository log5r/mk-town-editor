import Foundation

/// Converts a small, explicit HTML subset to Markdown for the native preview.
/// No HTML interpreter, web view, script, style, or external resource is used.
enum MarkdownSafeHTML {
    private static let formatting: [String: String] = [
        "b": "**", "strong": "**", "i": "_", "em": "_",
        "s": "~~", "del": "~~", "code": "`"
    ]
    private static let containers: Set<String> = ["p", "div", "span"]
    private static let blocked: Set<String> = ["script", "style", "iframe", "object", "embed", "form"]
    private static let hrefPattern = try! NSRegularExpression(
        pattern: #"(?i)\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')"#)

    /// 画像の先読みと持ち出し用の添付収集で、同じ範囲を除外する。
    /// Markdown のリンク書き換えに使う原文の UTF-16 位置と改行は変えない。
    static func resourceText(in source: String, analysis: MarkdownAnalysis)
        -> (text: String, references: [String: MarkdownReference], htmlSource: String) {
        let (parsed, comments) = excludingComments(from: analysis)
        var excluded = parsed.blocks.filter { isLiteralBlock($0, dialect: parsed.dialect) }.map(\.sourceRange)
        if let frontMatter = parsed.frontMatter { excluded.append(frontMatter.sourceRange) }
        let prose = MarkdownAnalysis.maskedRegions(in: source, ranges: excluded + comments)
        let code = inlineCodeRanges(in: prose, analysis: parsed)
        return (MarkdownAnalysis.maskedRegions(in: prose, ranges: code), parsed.references, parsed.source)
    }

    // 別の段落や表のセルにあるバッククォートを対にすると、その間の引用や添付が消えてしまう。
    private static func inlineCodeRanges(in prose: String, analysis: MarkdownAnalysis) -> [NSRange] {
        guard prose.contains("`") else { return [] }
        let text = prose as NSString
        var scopes = analysis.footnotes.definitionRanges
        for block in analysis.blocks {
            switch block.kind {
            case .paragraph, .heading, .unorderedList, .orderedList:
                scopes.append(block.sourceRange)
            case .table:
                if let table = block.table {
                    scopes += MarkdownTableEditing.cellSourceRanges(
                        in: analysis.source as NSString, table: table, startingAt: block.sourceRange.location)
                }
            case .quote, .codeBlock, .horizontalRule, .blank:
                // 引用の中身は個々の子ブロックで調べる。
                break
            }
        }
        return scopes.flatMap { scope in
            MarkdownInlineSyntax.codeSpanRanges(in: text.substring(with: scope)).map {
                NSRange(location: scope.location + $0.location, length: $0.length)
            }
        }
    }

    private static func isLiteralBlock(_ block: MarkdownBlock, dialect: MarkdownDialect) -> Bool {
        if block.kind == .codeBlock { return true }
        return dialect == .extended && block.kind == .paragraph && block.content.contains("$$")
            && MarkdownMath.displayFormula(block.content) != nil
    }

    static func excludingComments(from analysis: MarkdownAnalysis)
        -> (analysis: MarkdownAnalysis, comments: [NSRange]) {
        let source = analysis.source
        let comments = source.contains("<!--") ? convert(source, analysis: analysis).comments : []
        guard !comments.isEmpty else { return (analysis, []) }
        // コメント内に同じラベルの定義やコードフェンスが先に現れる場合も、
        // コメントを除いた本文で最初の定義と実際のコードブロックを求める。
        let htmlSource = emptyComments(in: source, ranges: comments)
        return (MarkdownAnalysis(htmlSource, dialect: analysis.dialect), comments)
    }

    /// 段落をまたぐコメントを描画前に空にする。行頭を空白にするとインデントコードに
    /// 変わるので、区切りを残して内側だけを改行も含めて同じ UTF-16 長の空白にする。
    private static func emptyComments(in source: String, ranges: [NSRange]) -> String {
        guard !ranges.isEmpty else { return source }
        let result = NSMutableString(string: source)
        for range in ranges.reversed() {
            let closing = range.length >= 7 ? "-->" : ""
            let spaces = String(repeating: " ", count: range.length - 4 - closing.utf16.count)
            result.replaceCharacters(in: range, with: "<!--" + spaces + closing)
        }
        return result as String
    }

    static func previewMarkdown(_ source: String) -> String {
        convert(source).text
    }

    private static func convert(_ source: String, analysis: MarkdownAnalysis? = nil)
        -> (text: String, comments: [NSRange]) {
        guard source.contains("<") else { return (source, []) }
        var comments: [NSRange] = []
        let characters = Array(source)
        // 全文からコメントを集める場合だけ、文字単位の走査位置を原文の UTF-16 位置に対応させる。
        var offsets: [Int] = []
        if analysis != nil {
            offsets.reserveCapacity(characters.count + 1)
            var offset = 0
            for character in characters {
                offsets.append(offset)
                offset += character.utf16.count
            }
            offsets.append(offset)
        }
        var blocks = (analysis?.blocks ?? [])[...]
        var output = ""
        var index = 0
        if let metadata = analysis?.frontMatter {
            let end = NSMaxRange(metadata.sourceRange)
            while index < characters.count && offsets[index] < end { index += 1 }
        }
        var codeRun = 0
        var openTags: [(name: String, suffix: String)] = []

        while index < characters.count {
            // 描画と同じくインラインコードはブロックごとに扱う。コメントの中で
            // 始まったブロックは読み飛ばさず、原文の閉じ記号を優先する。
            if let analysis, let block = blocks.first, block.sourceRange.location <= offsets[index] {
                blocks.removeFirst()
                if block.sourceRange.location == offsets[index] {
                    codeRun = 0
                    openTags.removeAll(keepingCapacity: true)
                    // 数式やメディアの見出しも、描画時にインライン HTML を解釈しない。
                    // メディア自体のパスは添付収集の対象に残す。
                    if isLiteralBlock(block, dialect: analysis.dialect)
                        || MarkdownMedia(block, dialect: analysis.dialect) != nil {
                        let end = NSMaxRange(block.sourceRange)
                        while index < characters.count && offsets[index] < end { index += 1 }
                    }
                }
                continue
            }
            if characters[index] == "`", openTags.last?.name != "code" {
                let start = index
                while index < characters.count && characters[index] == "`" { index += 1 }
                let run = index - start
                if codeRun == 0 { codeRun = run }
                else if codeRun == run { codeRun = 0 }
                output += String(repeating: "`", count: run)
                continue
            }
            guard codeRun == 0, characters[index] == "<",
                  index == 0 || characters[index - 1] != "\\" else {
                output.append(characters[index])
                index += 1
                continue
            }
            if openTags.last?.name == "code",
               !has("</code", at: index, in: characters, caseInsensitive: true) {
                output.append("<")
                index += 1
                continue
            }
            if has("<!--", at: index, in: characters) {
                let start = index
                index += 4
                while index < characters.count && !has("-->", at: index, in: characters) { index += 1 }
                if index < characters.count { index += 3 }
                if let analysis {
                    let end = offsets[index]
                    comments.append(NSRange(location: offsets[start], length: end - offsets[start]))
                    // コメント内で開いたフェンスが後続の本文を巻き込んだ場合だけ、
                    // 次のコメントを探す前に残りのブロック境界を更新する。
                    let covered = blocks.prefix { $0.sourceRange.location < end }
                    if covered.contains(where: {
                        NSMaxRange($0.sourceRange) > end && isLiteralBlock($0, dialect: analysis.dialect)
                    }) {
                        let masked = emptyComments(in: source, ranges: comments)
                        let updated = MarkdownAnalysis(masked, dialect: analysis.dialect)
                        blocks = updated.blocks.drop { $0.sourceRange.location < end }
                    }
                }
                continue
            }
            guard let tag = parseTag(at: index, in: characters) else {
                output.append("<")
                index += 1
                continue
            }
            index = tag.end
            let name = tag.name
            if blocked.contains(name) {
                if !tag.closing {
                    output += String(localized: "未対応HTML要素: \(name)")
                    let closing = "</\(name)>"
                    while index < characters.count && !has(closing, at: index, in: characters,
                                                              caseInsensitive: true) { index += 1 }
                    if index < characters.count { index += closing.count }
                }
                continue
            }
            if name == "br" {
                if !tag.closing { output += "\n" }
                continue
            }
            if tag.closing {
                guard let position = openTags.lastIndex(where: { $0.name == name }) else { continue }
                for opened in openTags[position...].reversed() { output += opened.suffix }
                openTags.removeSubrange(position...)
                continue
            }
            if let marker = formatting[name] {
                output += marker
                if !tag.selfClosing { openTags.append((name, marker)) }
            } else if name == "a", let destination = safeDestination(in: tag.attributes) {
                output += "["
                if !tag.selfClosing { openTags.append((name, "](<\(destination)>)")) }
            } else if containers.contains(name) {
                if name != "span", !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
                if !tag.selfClosing { openTags.append((name, name == "span" ? "" : "\n")) }
            } else {
                output += String(localized: "未対応HTML要素: \(name)")
            }
        }
        for opened in openTags.reversed() { output += opened.suffix }
        return (output, comments)
    }

    private static func has(_ value: String, at index: Int, in characters: [Character],
                            caseInsensitive: Bool = false) -> Bool {
        let expected = Array(value)
        guard index + expected.count <= characters.count else { return false }
        for offset in expected.indices {
            let actual = characters[index + offset]
            if caseInsensitive {
                guard actual.lowercased() == expected[offset].lowercased() else { return false }
            } else if actual != expected[offset] { return false }
        }
        return true
    }

    private struct Tag {
        let name: String
        let attributes: String
        let closing: Bool
        let selfClosing: Bool
        let end: Int
    }

    private static func parseTag(at start: Int, in characters: [Character]) -> Tag? {
        var cursor = start + 1
        let closing = cursor < characters.count && characters[cursor] == "/"
        if closing { cursor += 1 }
        let nameStart = cursor
        while cursor < characters.count && characters[cursor].isASCII &&
                (characters[cursor].isLetter || characters[cursor].isNumber || characters[cursor] == "-") {
            cursor += 1
        }
        guard cursor > nameStart, characters[nameStart].isLetter else { return nil }
        guard cursor < characters.count,
              characters[cursor].isWhitespace || characters[cursor] == "/" || characters[cursor] == ">"
        else { return nil }
        let name = String(characters[nameStart..<cursor]).lowercased()
        let attributesStart = cursor
        var quote: Character?
        while cursor < characters.count {
            let character = characters[cursor]
            if let activeQuote = quote {
                if character == activeQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                let attributes = String(characters[attributesStart..<cursor])
                return Tag(name: name, attributes: attributes, closing: closing,
                           selfClosing: attributes.trimmingCharacters(in: .whitespaces).hasSuffix("/"),
                           end: cursor + 1)
            }
            cursor += 1
        }
        return nil
    }

    private static func safeDestination(in attributes: String) -> String? {
        let range = NSRange(attributes.startIndex..<attributes.endIndex, in: attributes)
        guard let match = hrefPattern.firstMatch(in: attributes, range: range),
              let valueRange = Range(match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1),
                                     in: attributes) else { return nil }
        let value = String(attributes[valueRange])
        // Browsers drop surrounding spaces, tabs, line breaks and control characters before reading
        // a scheme, so " javascript:" or "java\tscript:" must not slip past a failed URL parse.
        // An inner space, as in "my file.md", is kept inside the <…> destination.
        guard !value.isEmpty, !value.contains("<"), !value.contains(">"), !value.contains("\\"),
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: {
                  $0 != " " && (CharacterSet.whitespacesAndNewlines.contains($0) ||
                                CharacterSet.controlCharacters.contains($0))
              }),
              let url = URL(string: value) else { return nil }
        if let scheme = url.scheme?.lowercased() {
            guard ["http", "https", "mailto"].contains(scheme) else { return nil }
        }
        return value
    }
}
