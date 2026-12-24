import AppKit
import Foundation

struct MarkdownWikiLink {
    let target: String
    let sourceRange: NSRange

    init?(url: URL) {
        guard url.scheme == "mktown-wiki", url.host == nil, url.path == "/open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let target = items.first(where: { $0.name == "target" })?.value, !target.isEmpty,
              let location = items.first(where: { $0.name == "location" })?.value.flatMap(Int.init),
              let length = items.first(where: { $0.name == "length" })?.value.flatMap(Int.init),
              location >= 0, length > 0, location < Int.max - length else { return nil }
        self.target = target
        sourceRange = NSRange(location: location, length: length)
    }

    fileprivate static func url(target: String, sourceRange: NSRange) -> URL? {
        var components = URLComponents()
        components.scheme = "mktown-wiki"
        components.path = "/open"
        components.queryItems = [
            URLQueryItem(name: "target", value: target),
            URLQueryItem(name: "location", value: String(sourceRange.location)),
            URLQueryItem(name: "length", value: String(sourceRange.length))
        ]
        return components.url
    }
}

@MainActor
enum MarkdownRenderer {
    /// プレビューの本文の文字の大きさ。数式ブロックの大きさもこれから決める（`MarkdownMathRenderer.fontSize(surrounding:)`）。
    nonisolated static let bodyFontSize: CGFloat = 15

    /// プレビューではローカル画像を背景でデコードし、完了まで読み込み中の表示にする。
    /// 値は要求元のプレビューで、閉じた時に待機中のデコードを取り消すために使う。
    /// 書き出し・印刷では既定の `nil` のまま同期的にデコードし、画像を欠かさない。
    // Keep the getter and macro-generated storage on the renderer’s main actor.
    @TaskLocal static var localImageRequester: LocalImageRequester?

    nonisolated private static let referencePattern = try! NSRegularExpression(
        pattern: #"(!?)\[([^\]]+)\](?:\[([^\]]*)\])?"#
    )

    private static func wikiSource(for markdown: String, in analysis: MarkdownAnalysis, range: NSRange,
                                   context: DocumentContext, escapesTablePipes: Bool = false) -> WikiSource? {
        guard context.rendersWikiLinks, analysis.dialect == .extended,
              markdown.contains("[[") else { return nil }
        return WikiSource(source: analysis.source as NSString, scope: range,
                          escapesTablePipes: escapesTablePipes)
    }

    /// Inline fragments omit syntax owned by their block, including quote and list prefixes.
    /// Find their original lines in order, so repeated links still carry distinct source ranges.
    private final class WikiSource {
        struct Replacement {
            let token: String
            let url: URL
            let label: String
            let original: String
        }

        let source: NSString
        let end: Int
        let escapesTablePipes: Bool
        var cursor: Int

        init(source: NSString, scope: NSRange, escapesTablePipes: Bool) {
            self.source = source
            self.escapesTablePipes = escapesTablePipes
            cursor = scope.location
            end = NSMaxRange(scope)
        }

        /// `excludedRanges` はインライン形式の脚注の範囲。中のWikiリンクは脚注の内容を描くときに処理する。
        func placeholders(in markdown: String, references: [String: MarkdownReference],
                          excludedRanges: [NSRange] = []) -> (text: String, links: [Replacement]) {
            guard markdown.contains("[[") else { return (markdown, []) }
            matchedLine = nil
            let matches = WorkspaceWikiLinks.inlineLinks(in: markdown, escapesTablePipes: escapesTablePipes)
            let protected = MarkdownLinkSyntax.inlineLinks(in: markdown).map(\.range)
                + referenceMatches(in: markdown, using: references).map { $0.match.range }
                + excludedRanges
            let result = NSMutableString(string: markdown)
            let original = markdown as NSString
            var edits: [(range: NSRange, replacement: Replacement)] = []
            for match in matches {
                let target = match.target
                guard WorkspaceDocumentIndex.isValidTarget(target),
                      !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      let range = originalRange(of: match.range, in: original),
                      let url = MarkdownWikiLink.url(target: target, sourceRange: range) else { continue }
                let alias = match.alias?.trimmingCharacters(in: .whitespaces)
                let token = "\u{E000}\(UUID().uuidString)\u{E001}"
                edits.append((match.range,
                              Replacement(token: token, url: url,
                                          label: alias.flatMap { $0.isEmpty ? nil : $0 } ?? target,
                                          original: original.substring(with: match.range))))
            }
            for edit in edits.reversed() {
                result.replaceCharacters(in: edit.range, with: edit.replacement.token)
            }
            return (result as String, edits.map(\.replacement))
        }

        private func originalRange(of range: NSRange, in markdown: NSString) -> NSRange? {
            // Include the complete inline line so an escaped or code occurrence of the
            // same spelling on an earlier line does not determine the source offset.
            var start = 0
            var contentEnd = 0
            markdown.getLineStart(&start, end: nil, contentsEnd: &contentEnd, for: range)
            if let matched = matchedLine, matched.line == start {
                return NSRange(location: matched.source + range.location - start, length: range.length)
            }
            guard NSMaxRange(range) <= contentEnd else { return nil }
            let line = markdown.substring(with: NSRange(location: start, length: contentEnd - start))
            let found = source.range(of: line, options: .literal,
                                     range: NSRange(location: cursor, length: end - cursor))
            guard found.location != NSNotFound else { return nil }
            matchedLine = (start, found.location)
            cursor = min(end, NSMaxRange(source.lineRange(for: found)))
            return NSRange(location: found.location + range.location - start, length: range.length)
        }

        private var matchedLine: (line: Int, source: Int)?
    }

    static func render(_ markdown: String,
                       documentContext: DocumentContext = DocumentContext(fileURL: nil)) -> NSAttributedString {
        render(MarkdownAnalysis(markdown, dialect: documentContext.markdownDialect),
               documentContext: documentContext)
    }

    static func render(_ analysis: MarkdownAnalysis,
                       documentContext: DocumentContext = DocumentContext(fileURL: nil)) -> NSAttributedString {
        let context = documentRenderContext(analysis, documentContext: documentContext)
        let output = NSMutableAttributedString(attributedString:
            renderSequence(analysis.rootBlocks, in: analysis, context: context))
        appendBackMatter(to: output, analysis: analysis, context: context)
        return output
    }

    /// 文書全体を、文章の部分とコードブロックに分けて描画する。
    /// 文書を文字列1つで描く埋め込み文書が使い、コードブロックを通常のコードブロックと同じ枠で囲んで表示する。
    /// コードブロックを含まない部分は `render(_:documentContext:)` と同じ文字列になる（区切りの端の改行は除く）。
    /// 引用の中のコードブロックは `quoteDepth` に深さを持ち、引用記号（`│`）は前後の文章の部分にだけ付く。
    enum DocumentSegment {
        case text(NSAttributedString)
        case codeBlock(MarkdownBlock, rendered: NSAttributedString, quoteDepth: Int)
    }

    static func renderSegments(_ analysis: MarkdownAnalysis,
                               documentContext: DocumentContext = DocumentContext(fileURL: nil)) -> [DocumentSegment] {
        let context = documentRenderContext(analysis, documentContext: documentContext)
        var builder = DocumentSegmentBuilder()
        appendSegments(analysis.rootBlocks, in: analysis, context: context, quoteDepth: 0,
                       codeContainers: codeBlockContainers(in: analysis), into: &builder)
        let backMatter = NSMutableAttributedString()
        appendBackMatter(to: backMatter, analysis: analysis, context: context)
        builder.appendText(backMatter, quoteDepth: 0)
        return builder.finish()
    }

    private static func documentRenderContext(_ analysis: MarkdownAnalysis,
                                              documentContext: DocumentContext) -> DocumentContext {
        var context = documentContext
        context.markdownDialect = analysis.dialect
        context.crossReferences = analysis.crossReferences
        if analysis.dialect == .extended, context.citationCatalog == nil {
            context.citationCatalog = analysis.containsCitationSyntax
                ? MarkdownCitationCatalog.load(documentURL: context.fileURL) ?? .empty : .empty
        }
        return context
    }

    /// 脚注と参考文献を本文の後ろに付ける。
    /// 見出しと番号にもフォントと文字色を付ける。属性がないと `NSTextView` の既定（Helvetica 12pt、黒）で描かれ、
    /// 暗い外観で読めず、プレビューの表示倍率（`PreviewTypography.scaled` はフォントのある範囲だけを変える）にも追従しない。
    private static func appendBackMatter(to output: NSMutableAttributedString, analysis: MarkdownAnalysis,
                                         context: DocumentContext) {
        let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
                                                   .foregroundColor: NSColor.textColor]
        var heading = text
        heading[.font] = NSFont.boldSystemFont(ofSize: 13)
        if !analysis.footnotes.entries.isEmpty {
            output.append(NSAttributedString(string: "\n\n", attributes: text))
            output.append(NSAttributedString(string: String(localized: "脚注") + "\n", attributes: heading))
            for note in analysis.footnotes.entries {
                let prefix = NSMutableAttributedString(string: "\(note.number). ", attributes: text)
                prefix.append(inline(note.content, baseFont: .systemFont(ofSize: 13),
                    references: analysis.references, context: context,
                    wikiSource: wikiSource(for: note.content, in: analysis, range: note.definitionRange,
                                           context: context)))
                let back = NSMutableAttributedString(string: " ↩", attributes: text)
                back.addAttribute(.link, value: URL(string: "mktown-footnote-back:///\(note.number)")!,
                    range: NSRange(location: 1, length: 1))
                prefix.append(back)
                prefix.append(NSAttributedString(string: "\n", attributes: text))
                output.append(prefix)
            }
        }
        if analysis.dialect == .extended,
           let catalog = context.citationCatalog,
           catalog.hasCitation(in: analysis) {
            output.append(NSAttributedString(string: "\n\n", attributes: text))
            output.append(NSAttributedString(string: String(localized: "参考文献") + "\n", attributes: heading))
            for (index, entry) in catalog.entries.enumerated() {
                output.append(NSAttributedString(string: "\(index + 1). \(entry.bibliographyText)\n",
                                                 attributes: text))
            }
        }
    }

    private static func appendSegments(_ blocks: [MarkdownBlock], in analysis: MarkdownAnalysis,
                                       context: DocumentContext, quoteDepth: Int, codeContainers: Set<Int>,
                                       into builder: inout DocumentSegmentBuilder) {
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                builder.appendText(NSAttributedString(string: "\n"), quoteDepth: quoteDepth)
            }
            // コードブロックを含まない部分木は、文字列1つの描画と同じ結果にする。
            guard codeContainers.contains(block.id) else {
                builder.appendText(renderTree(block, in: analysis, context: context), quoteDepth: quoteDepth)
                continue
            }
            let children = analysis.children(of: block)
            if block.kind == .quote {
                if let callout = block.calloutKind {
                    builder.appendText(NSAttributedString(string: "\(callout.title)\n",
                        attributes: baseAttributes(font: .systemFont(ofSize: bodyFontSize, weight: .semibold),
                                                   color: .labelColor)), quoteDepth: quoteDepth + 1)
                }
                appendSegments(children, in: analysis, context: context, quoteDepth: quoteDepth + 1,
                               codeContainers: codeContainers, into: &builder)
                continue
            }
            let rendered = render(block, in: analysis,
                                  context: context)
            if block.kind == .codeBlock {
                builder.appendCodeBlock(block, rendered: rendered, quoteDepth: quoteDepth)
            } else {
                builder.appendText(rendered, quoteDepth: quoteDepth)
            }
            if !children.isEmpty {
                builder.appendText(NSAttributedString(string: "\n"), quoteDepth: quoteDepth)
                appendSegments(children, in: analysis, context: context, quoteDepth: quoteDepth,
                               codeContainers: codeContainers, into: &builder)
            }
        }
    }

    /// コードブロックと、それを子孫に持つブロックの識別子。
    private static func codeBlockContainers(in analysis: MarkdownAnalysis) -> Set<Int> {
        let parents = Dictionary(analysis.blocks.map { ($0.id, $0.parentID) }) { first, _ in first }
        var result: Set<Int> = []
        for block in analysis.blocks where block.kind == .codeBlock {
            var current: Int? = block.id
            while let id = current, result.insert(id).inserted {
                current = parents[id] ?? nil
            }
        }
        return result
    }

    static func renderLeaf(_ block: MarkdownBlock, in analysis: MarkdownAnalysis,
                           showTaskPrefix: Bool = true,
                           documentContext: DocumentContext = DocumentContext(fileURL: nil)) -> NSAttributedString {
        var context = documentContext
        context.markdownDialect = analysis.dialect
        context.crossReferences = analysis.crossReferences
        return render(block, in: analysis,
               showTaskPrefix: showTaskPrefix,
               context: context)
    }

    static func renderTableCell(_ markdown: String, in analysis: MarkdownAnalysis,
                                sourceRange: NSRange? = nil, escapesTablePipes: Bool = false,
                                isFootnoteContent: Bool = false,
                                documentContext: DocumentContext = DocumentContext(fileURL: nil)) -> NSAttributedString {
        var context = documentContext
        context.markdownDialect = analysis.dialect
        context.crossReferences = analysis.crossReferences
        return inline(markdown, baseFont: .systemFont(ofSize: 14), references: analysis.references,
               footnotes: isFootnoteContent ? analysis.footnotes.forNoteContent : analysis.footnotes, context: context,
               wikiSource: sourceRange.flatMap { wikiSource(for: markdown, in: analysis, range: $0,
                   context: context, escapesTablePipes: escapesTablePipes) })
    }

    static func renderCallout(_ block: MarkdownBlock, in analysis: MarkdownAnalysis,
                              documentContext: DocumentContext) -> NSAttributedString {
        var context = documentContext
        context.markdownDialect = analysis.dialect
        context.crossReferences = analysis.crossReferences
        return renderTree(block, in: analysis, context: context)
    }

    /// コールアウトを、文章の部分とコードブロックに分けて描画する。
    /// プレビューはコードブロックを文字列に含めず、通常のコードブロックと同じ枠で囲んで表示する。
    /// リスト項目の下に字下げしたコードブロックのような子孫もたどって分ける。
    /// 入れ子の引用の中のコードブロックは、引用ごと文章の部分に含めて `renderCallout` と同じく描画する。
    enum CalloutSegment {
        case text(NSAttributedString)
        case codeBlock(MarkdownBlock)
    }

    ///
    /// - Parameter quotesText: 文章の部分の各行に引用記号（`│  `）を付けるか。
    ///   構造化プレビューは縦線を図形で引くため付けない。入れ子の引用の引用記号は常に付く。
    static func renderCalloutSegments(_ block: MarkdownBlock, in analysis: MarkdownAnalysis,
                                      documentContext: DocumentContext,
                                      quotesText: Bool = true) -> [CalloutSegment] {
        guard let callout = block.calloutKind else {
            return [.text(renderCallout(block, in: analysis, documentContext: documentContext))]
        }
        var context = documentContext
        context.markdownDialect = analysis.dialect
        context.crossReferences = analysis.crossReferences
        var segments: [CalloutSegment] = []
        // `renderTree` と同じく、ブロックを描画順に改行で区切って並べる。
        var pending: [(isBlank: Bool, text: NSAttributedString)] = []
        var isFirstText = true
        func flush(beforeCodeBlock: Bool) {
            // コードブロックの前後を区切る空行は枠の間隔で表すため、枠と接する側の端からだけ除く。
            // 見出しと本文の間や、コードブロックを含まないコールアウトの空行は `renderCallout` と同じく残す。
            if case .codeBlock = segments.last {
                while pending.first?.isBlank == true { pending.removeFirst() }
            }
            if beforeCodeBlock {
                while pending.last?.isBlank == true { pending.removeLast() }
            }
            guard isFirstText || !pending.isEmpty else { return }
            let content = NSMutableAttributedString()
            if isFirstText {
                content.append(NSAttributedString(string: callout.title,
                    attributes: baseAttributes(font: .systemFont(ofSize: bodyFontSize, weight: .semibold),
                                               color: .labelColor)))
                if !pending.isEmpty { content.append(NSAttributedString(string: "\n")) }
            }
            for (index, item) in pending.enumerated() {
                if index > 0 { content.append(NSAttributedString(string: "\n")) }
                content.append(item.text)
            }
            segments.append(.text(quotesText ? quote(content) : content))
            pending = []
            isFirstText = false
        }
        func visit(_ child: MarkdownBlock) {
            if child.kind == .codeBlock {
                flush(beforeCodeBlock: true)
                segments.append(.codeBlock(child))
            } else if child.kind == .quote {
                pending.append((false, renderTree(child, in: analysis, context: context)))
            } else {
                pending.append((child.kind == .blank,
                                render(child, in: analysis, context: context)))
                analysis.children(of: child).forEach(visit)
            }
        }
        analysis.children(of: block).forEach(visit)
        flush(beforeCodeBlock: false)
        return segments
    }

    private static func renderSequence(_ blocks: [MarkdownBlock], in analysis: MarkdownAnalysis,
                                       context: DocumentContext) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            output.append(renderTree(block, in: analysis, context: context))
            if index < blocks.count - 1 {
                output.append(NSAttributedString(string: "\n"))
            }
        }
        return output
    }

    private static func renderTree(_ block: MarkdownBlock, in analysis: MarkdownAnalysis,
                                   context: DocumentContext) -> NSAttributedString {
        let children = analysis.children(of: block)
        if block.kind == .quote {
            let content = renderSequence(children, in: analysis, context: context)
            if let callout = block.calloutKind {
                let result = NSMutableAttributedString(string: "\(callout.title)\n",
                    attributes: baseAttributes(font: .systemFont(ofSize: bodyFontSize, weight: .semibold),
                                               color: .labelColor))
                result.append(content)
                return quote(result)
            }
            return quote(content)
        }
        let output = NSMutableAttributedString(attributedString: render(block, in: analysis, context: context))
        if !children.isEmpty {
            output.append(NSAttributedString(string: "\n"))
            output.append(renderSequence(children, in: analysis, context: context))
        }
        return output
    }

    fileprivate static func quote(_ content: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let source = content.string as NSString
        var prefixAttributes = baseAttributes(font: .systemFont(ofSize: bodyFontSize), color: .tertiaryLabelColor)
        // AppKit で描く箇所（`PreviewAppKitIndent`）は、引用記号を行頭に固定し、リストの字下げをその内側に置く。
        prefixAttributes[.previewQuotePrefix] = true
        let prefix = NSAttributedString(string: "│  ", attributes: prefixAttributes)
        var cursor = 0
        repeat {
            result.append(prefix)
            let newline = source.range(of: "\n", range: NSRange(location: cursor, length: source.length - cursor))
            let end = newline.location == NSNotFound ? source.length : newline.location
            if end > cursor {
                result.append(content.attributedSubstring(from: NSRange(location: cursor, length: end - cursor)))
            }
            if newline.location == NSNotFound { break }
            result.append(NSAttributedString(string: "\n"))
            cursor = end + 1
        } while cursor <= source.length
        return result
    }

    private static func render(
        _ block: MarkdownBlock, in analysis: MarkdownAnalysis,
        showTaskPrefix: Bool = true, context: DocumentContext
    ) -> NSAttributedString {
        let references = analysis.references
        let footnotes = analysis.footnotes
        let wikiSource = wikiSource(for: block.content, in: analysis, range: block.sourceRange, context: context)
        switch block.kind {
        case .blank:
            return NSAttributedString(string: "")
        case .horizontalRule:
            return NSAttributedString(
                string: "────────────────────────",
                attributes: baseAttributes(font: .systemFont(ofSize: 13), color: .separatorColor)
            )
        case .codeBlock:
            return CodeSyntaxHighlighter.render(block.content, language: block.codeLanguage,
                                         tokens: context.codeSyntaxTokens?[block.id])
        case .table:
            guard let table = block.table else { return NSAttributedString(string: "") }
            let content = ([table.header] + table.rows)
                .map { $0.joined(separator: "\t") }.joined(separator: "\n")
            let prefix = context.crossReferences?.target(forBlockID: block.id).map { "\($0.label)\n" } ?? ""
            return NSAttributedString(string: prefix + content)
        case let .heading(level):
            let sizes: [CGFloat] = [28, 23, 20, 18, 16, 15]
            return inline(
                block.content,
                baseFont: .systemFont(ofSize: sizes[level - 1], weight: level < 3 ? .bold : .semibold),
                paragraphSpacing: level < 3 ? 14 : 9, references: references,
                footnotes: footnotes, context: context, wikiSource: wikiSource, paragraph: block
            )
        case .quote:
            return NSAttributedString(string: "")
        case .unorderedList:
            let task = block.task
            let content = inline(task?.content ?? block.content,
                                 baseFont: .systemFont(ofSize: bodyFontSize), references: references,
                                 footnotes: footnotes, context: context, wikiSource: wikiSource, paragraph: block)
            if showTaskPrefix || task == nil {
                let prefix = task.map { $0.isChecked ? String(localized: "☑ 完了  ") : String(localized: "☐ 未完了  ") } ?? "•  "
                content.insert(NSAttributedString(string: prefix, attributes: listMarkerAttributes()), at: 0)
            }
            applyListIndent(to: content, depth: block.nestingDepth)
            return content
        case let .orderedList(number):
            let task = block.task
            let content = inline(task?.content ?? block.content,
                                 baseFont: .systemFont(ofSize: bodyFontSize), references: references,
                                 footnotes: footnotes, context: context, wikiSource: wikiSource, paragraph: block)
            let prefix = showTaskPrefix
                ? task.map { "\(number).  " + ($0.isChecked ? String(localized: "☑ 完了  ") : String(localized: "☐ 未完了  ")) }
                    ?? "\(number).  "
                : "\(number).  "
            content.insert(NSAttributedString(string: prefix, attributes: listMarkerAttributes()), at: 0)
            applyListIndent(to: content, depth: block.nestingDepth)
            return content
        case .paragraph:
            if context.crossReferences?.markerBlockIDs.contains(block.id) == true {
                return NSAttributedString(string: "")
            }
            if let media = MarkdownMedia(block, dialect: context.markdownDialect) {
                let label = media.localURL(in: context) == nil
                    ? "\(media.label)（再生不可）" : media.label
                let result = NSMutableAttributedString(string: label)
                if let url = media.localURL(in: context) {
                    result.addAttribute(.link, value: url,
                        range: NSRange(location: 0, length: result.length))
                }
                return result
            }
            if let definitionList = MarkdownDefinitionList(block, dialect: context.markdownDialect) {
                let output = NSMutableAttributedString(string: "")
                for entry in definitionList.entries {
                    if output.length > 0 { output.append(NSAttributedString(string: "\n")) }
                    let term = inline(entry.term, baseFont: .boldSystemFont(ofSize: bodyFontSize),
                                      references: references, footnotes: footnotes, context: context, wikiSource: wikiSource)
                    output.append(term)
                    for definition in entry.definitions {
                        output.append(NSAttributedString(string: "\n    "))
                        output.append(inline(definition, baseFont: .systemFont(ofSize: bodyFontSize),
                                             references: references, footnotes: footnotes, context: context, wikiSource: wikiSource))
                    }
                }
                return output
            }
            if context.markdownDialect == .extended,
               let formula = MarkdownMath.displayFormula(block.content) {
                let output = NSMutableAttributedString(attributedString:
                    MarkdownMathRenderer.attachment(formula, fontSize: MarkdownMathRenderer.fontSize(surrounding: bodyFontSize))
                    ?? NSAttributedString(string: formula.source)
                )
                if let target = context.crossReferences?.target(forBlockID: block.id) {
                    output.append(NSAttributedString(string: "  \(target.label)"))
                }
                return output
            }
            let content = inline(block.content,
                                 baseFont: .systemFont(ofSize: bodyFontSize),
                                 captionStandaloneImage: true,
                                 references: references, footnotes: footnotes, context: context,
                                 wikiSource: wikiSource, paragraph: block)
            // リスト項目の続きの段落だけを字下げする。引用の直下の段落（深さ0）は引用記号の後ろに続ける。
            if block.nestingDepth > 0 {
                applyContinuationIndent(to: content, depth: block.nestingDepth)
            }
            if let target = context.crossReferences?.target(forBlockID: block.id) {
                content.append(NSAttributedString(string: "\n\(target.label)"))
            }
            return content
        }
    }

    nonisolated static func paragraphContent(_ block: MarkdownBlock, content: String? = nil,
                                            preservesSoftLineBreaks: Bool = false) -> String {
        let lines = (content ?? block.content).components(separatedBy: "\n")
        var result = ""
        for (index, line) in lines.enumerated() {
            var content = line
            if index < block.lineBreaks.count {
                let trailingSpaces = content.reversed().prefix(while: { $0 == " " }).count
                while content.last == " " || content.last == "\t" { content.removeLast() }
                if block.lineBreaks[index] == .hard && trailingSpaces < 2 && content.last == "\\" {
                    content.removeLast()
                }
            }
            result += content
            if index < block.lineBreaks.count {
                result += block.lineBreaks[index] == .hard || preservesSoftLineBreaks ? "\n" : " "
            }
        }
        return result
    }

    private static func inline(
        _ markdown: String,
        baseFont: NSFont,
        color: NSColor = .textColor,
        paragraphSpacing: CGFloat = 8,
        captionStandaloneImage: Bool = false,
        references: [String: MarkdownReference] = [:],
        footnotes: MarkdownFootnoteIndex? = nil,
        context: DocumentContext,
        wikiSource: WikiSource? = nil,
        paragraph: MarkdownBlock? = nil
    ) -> NSMutableAttributedString {
        let wiki = wikiSource?.placeholders(in: markdown, references: references,
            excludedRanges: footnotes?.inlineNoteRanges(in: markdown) ?? [])
        let resolvedWiki = wiki?.text ?? markdown
        let prepared = footnotes?.replacingInlineNotes(in: resolvedWiki) ?? resolvedWiki
        let body = paragraph.map { paragraphContent($0, content: prepared,
            preservesSoftLineBreaks: context.preservesSoftLineBreaks) } ?? prepared
        let cross = context.crossReferences?.placeholders(in: body)
        let linked = cross?.text ?? body
        let cited = context.markdownDialect == .extended && linked.contains("[@")
            ? MarkdownCitationCatalog.resolved(for: context)?.replaceInline(linked) ?? linked
            : linked
        let extensions: (text: String, items: [(String, MarkdownInlineExtensions.Item)]) = context.markdownDialect == .extended
            ? MarkdownInlineExtensions.placeholders(in: cited) : (cited, [])
        let emoji = context.markdownDialect == .extended
            ? MarkdownEmoji.replace(in: extensions.text) : extensions.text
        let layout = MarkdownImageLayout.parse(resolveReferences(
            in: MarkdownSafeHTML.previewMarkdown(emoji), using: references))
        let math: (text: String, formulas: [(String, MarkdownMath.Formula)]) = context.markdownDialect == .extended
            ? MarkdownMath.placeholders(in: layout.markdown) : (layout.markdown, [])
        let resolved = math.text
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed = (try? AttributedString(markdown: resolved, options: options))
            .map(NSAttributedString.init) ?? NSAttributedString(string: resolved)
        let result = NSMutableAttributedString(attributedString: parsed)
        for (token, formula) in math.formulas.reversed() {
            let range = (result.string as NSString).range(of: token)
            guard range.location != NSNotFound else { continue }
            result.replaceCharacters(in: range, with:
                MarkdownMathRenderer.attachment(formula, fontSize: MarkdownMathRenderer.fontSize(
                    surrounding: baseFont.pointSize))
                    ?? NSAttributedString(string: formula.source))
        }
        let fullRange = NSRange(location: 0, length: result.length)
        result.addAttributes(baseAttributes(font: baseFont, color: color, paragraphSpacing: paragraphSpacing), range: fullRange)

        result.enumerateAttribute(.inlinePresentationIntent, in: fullRange) { value, range, _ in
            let intent = (value as? InlinePresentationIntent) ??
                (value as? NSNumber).map { InlinePresentationIntent(rawValue: $0.uintValue) }
            guard let intent else { return }
            var font = baseFont
            if intent.contains(.stronglyEmphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            if intent.contains(.code) {
                font = .monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular)
                result.addAttribute(.backgroundColor, value: PreviewTheme.systemPreviewCodeBackground, range: range)
            }
            if intent.contains(.strikethrough) {
                result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            result.addAttribute(.font, value: font, range: range)
        }

        var images: [(NSRange, URL, String, CGFloat?)] = []
        var imageIndex = 0
        result.enumerateAttribute(.imageURL, in: fullRange) { value, range, _ in
            guard let url = value as? URL else { return }
            let alt = (result.attribute(.alternateDescription, at: range.location,
                                        effectiveRange: nil) as? String)
                ?? result.attributedSubstring(from: range).string
            let width = imageIndex < layout.widths.count ? layout.widths[imageIndex] : nil
            images.append((range, url, alt, width))
            imageIndex += 1
        }
        var renderedAttachment = false
        for (range, url, alt, width) in images.reversed() {
            let replacement: NSAttributedString
            let localFile = url.scheme == nil ? context.resolveLocalResource(url.relativeString) : nil
            let localLookup: LocalImageStore.Lookup? = localFile.map { fileURL in
                if let requester = localImageRequester {
                    return LocalImageStore.shared.lookup(fileURL, requester: requester)
                }
                return LocalImageCache.shared.image(at: fileURL).map(LocalImageStore.Lookup.image) ?? .unavailable
            }
            if let fileURL = localFile, case let .image(cached)? = localLookup {
                let image = (cached.copy() as? NSImage) ?? cached
                image.accessibilityDescription = alt
                let attachment = MarkdownImageAttachment()
                renderedAttachment = true
                attachment.image = sizedImage(image, width: width)
                attachment.bounds = NSRect(origin: .zero, size: attachment.image?.size ?? image.size)
                let value = NSMutableAttributedString(attachment: attachment)
                value.addAttribute(.alternateDescription, value: alt,
                                   range: NSRange(location: 0, length: value.length))
                if let link = MarkdownImageInspectionLink.make(fileURL) {
                    value.addAttribute(.link, value: link,
                        range: NSRange(location: 0, length: value.length))
                }
                replacement = value
            } else if ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      let image = RemoteImageStore.shared.image(for: url) {
                let attachment = MarkdownImageAttachment()
                renderedAttachment = true
                let accessibleImage = (image.copy() as? NSImage) ?? image
                accessibleImage.accessibilityDescription = alt
                attachment.image = sizedImage(accessibleImage, width: width)
                attachment.bounds = NSRect(origin: .zero, size: attachment.image?.size ?? image.size)
                let value = NSMutableAttributedString(attachment: attachment)
                value.addAttribute(.alternateDescription, value: alt,
                                   range: NSRange(location: 0, length: value.length))
                if let link = MarkdownImageInspectionLink.make(url) {
                    value.addAttribute(.link, value: link,
                        range: NSRange(location: 0, length: value.length))
                }
                replacement = value
            } else {
                let status: String
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    status = RemoteImageStore.shared.isEnabled
                        ? (RemoteImageStore.shared.hasFailed(url) ? String(localized: "画像を読み込めません") : String(localized: "画像を読み込み中"))
                        : String(localized: "外部画像の読込オフ")
                } else if case .loading? = localLookup {
                    status = String(localized: "画像を読み込み中")
                } else {
                    status = String(localized: "画像")
                }
                let value = NSMutableAttributedString(string: "\(status): \(alt)",
                                                      attributes: baseAttributes(font: baseFont, color: color,
                                                                                 paragraphSpacing: paragraphSpacing))
                value.addAttribute(.link, value: url, range: NSRange(location: 0, length: value.length))
                if case .loading? = localLookup {
                    value.addAttribute(.pendingLocalImage, value: true,
                                       range: NSRange(location: 0, length: value.length))
                }
                replacement = value
            }
            result.replaceCharacters(in: range, with: replacement)
        }

        if captionStandaloneImage, let caption = layout.standaloneCaption,
           renderedAttachment {
            result.append(NSAttributedString(string: "\n\(caption)", attributes:
                baseAttributes(font: .systemFont(ofSize: 12), color: .secondaryLabelColor,
                               paragraphSpacing: paragraphSpacing)))
        }

        MarkdownAutolink.apply(to: result)
        if let footnotes { applyFootnoteMarkers(to: result, footnotes: footnotes) }
        for (token, target) in (cross?.targets ?? []).reversed() {
            let range = (result.string as NSString).range(of: token)
            guard range.location != NSNotFound,
                  let url = URL(string: "mktown-crossref:///\(target.key)") else { continue }
            let replacement = NSAttributedString(string: target.label, attributes: [
                .font: baseFont, .foregroundColor: NSColor.linkColor, .link: url
            ])
            result.replaceCharacters(in: range, with: replacement)
        }
        for (token, item) in extensions.items.reversed() {
            let range = (result.string as NSString).range(of: token)
            guard range.location != NSNotFound else { continue }
            let inherited = result.attributes(at: range.location, effectiveRange: nil)
            let replacement = NSMutableAttributedString(string: MarkdownEmoji.replace(in: item.content),
                attributes: inherited)
            let contentRange = NSRange(location: 0, length: replacement.length)
            let inheritedFont = inherited[.font] as? NSFont ?? baseFont
            switch item.kind {
            case .mark:
                replacement.addAttribute(.backgroundColor,
                    value: NSColor.systemYellow.withAlphaComponent(0.35), range: contentRange)
            case .sup:
                replacement.addAttributes([.font: NSFont.systemFont(ofSize: inheritedFont.pointSize * 0.75),
                                           .baselineOffset: inheritedFont.pointSize * 0.3], range: contentRange)
            case .sub:
                replacement.addAttributes([.font: NSFont.systemFont(ofSize: inheritedFont.pointSize * 0.75),
                                           .baselineOffset: -inheritedFont.pointSize * 0.2], range: contentRange)
            }
            result.replaceCharacters(in: range, with: replacement)
        }
        for replacement in (wiki?.links ?? []).reversed() {
            let range = (result.string as NSString).range(of: replacement.token)
            guard range.location != NSNotFound else { continue }
            var attributes = result.attributes(at: range.location, effectiveRange: nil)
            let intent = (attributes[.inlinePresentationIntent] as? InlinePresentationIntent)
                ?? (attributes[.inlinePresentationIntent] as? NSNumber).map {
                    InlinePresentationIntent(rawValue: $0.uintValue)
                }
            if attributes[.link] != nil || intent?.contains(.code) == true {
                result.replaceCharacters(in: range, with: NSAttributedString(string: replacement.original,
                                                                             attributes: attributes))
                continue
            }
            attributes[.link] = replacement.url
            attributes[.foregroundColor] = NSColor.linkColor
            result.replaceCharacters(in: range, with: NSAttributedString(string: replacement.label,
                                                                         attributes: attributes))
        }
        return result
    }

    private static func sizedImage(_ image: NSImage, width: CGFloat?) -> NSImage {
        guard let width, image.size.width > 0, image.size.height > 0,
              let copy = image.copy() as? NSImage else { return image }
        copy.size = NSSize(width: width, height: image.size.height * width / image.size.width)
        return copy
    }

    private static func applyFootnoteMarkers(to result: NSMutableAttributedString,
                                             footnotes: MarkdownFootnoteIndex) {
        let expression = MarkdownFootnoteIndex.referenceExpression
        let source = result.string as NSString
        let matches = expression.matches(in: result.string,
            range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            let id = source.substring(with: match.range(at: 1))
            guard let note = footnotes.entry(for: id) else { continue }
            let intent = result.attribute(.inlinePresentationIntent,
                at: match.range.location, effectiveRange: nil)
            let parsedIntent = (intent as? InlinePresentationIntent)
                ?? (intent as? NSNumber).map { InlinePresentationIntent(rawValue: $0.uintValue) }
            guard parsedIntent?.contains(.code) != true,
                  result.attribute(.link, at: match.range.location, effectiveRange: nil) == nil else { continue }
            result.replaceCharacters(in: match.range, with: footnoteMarker(note))
        }
        for token in footnotes.inlineTokens(in: result.string).reversed() {
            let attributes = result.attributes(at: token.range.location, effectiveRange: nil)
            let intent = (attributes[.inlinePresentationIntent] as? InlinePresentationIntent)
                ?? (attributes[.inlinePresentationIntent] as? NSNumber).map {
                    InlinePresentationIntent(rawValue: $0.uintValue)
                }
            // コードやリンクの中では脚注にできないため、目印を原文に戻す。
            result.replaceCharacters(in: token.range,
                with: intent?.contains(.code) == true || attributes[.link] != nil
                    ? NSAttributedString(string: token.note.id, attributes: attributes)
                    : footnoteMarker(token.note))
        }
    }

    private static func footnoteMarker(_ note: MarkdownFootnote) -> NSAttributedString {
        NSAttributedString(string: String(note.number), attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .baselineOffset: 5,
            .foregroundColor: NSColor.linkColor,
            .link: URL(string: "mktown-footnote:///\(note.number)")!
        ])
    }

    nonisolated static func resolveReferences(
        in markdown: String, using references: [String: MarkdownReference]
    ) -> String {
        guard !references.isEmpty else { return markdown }
        let result = NSMutableString(string: markdown)
        for entry in referenceMatches(in: markdown, using: references).reversed() {
            let replacement = entry.match.range(at: 1).length > 0
                ? "![\(entry.label)](<\(entry.reference.destination)>)"
                : "[\(entry.label)](<\(entry.reference.destination)>)"
            result.replaceCharacters(in: entry.match.range, with: replacement)
        }
        return result as String
    }

    nonisolated static func referenceMatches(
        in markdown: String, using references: [String: MarkdownReference]
    ) -> [(match: NSTextCheckingResult, label: String, reference: MarkdownReference)] {
        guard !references.isEmpty else { return [] }
        let source = markdown as NSString
        let codeSpans = MarkdownInlineSyntax.codeSpanRanges(in: markdown)
        let matches = referencePattern.matches(in: markdown,
            range: NSRange(location: 0, length: source.length))
        return matches.compactMap { match in
            if codeSpans.contains(where: { NSLocationInRange(match.range.location, $0) }) { return nil }
            let end = NSMaxRange(match.range)
            if end < source.length, source.character(at: end) == 40 { return nil }
            if match.range.location > 0 {
                let prefix = source.substring(to: match.range.location)
                if prefix.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 { return nil }
            }
            let label = source.substring(with: match.range(at: 2))
            let explicitRange = match.range(at: 3)
            let key = explicitRange.location == NSNotFound || explicitRange.length == 0
                ? label : source.substring(with: explicitRange)
            guard let reference = references[MarkdownAnalysis.normalizedReferenceLabel(key)] else { return nil }
            return (match, label, reference)
        }
    }

    private static func baseAttributes(
        font: NSFont,
        color: NSColor = .textColor,
        paragraphSpacing: CGFloat = 8
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = paragraphSpacing
        return [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
    }

    /// リストの行頭記号（`•  `、`1.  `、タスクの状態）の属性。
    /// `NSTextView` で描く箇所は記号の範囲を `previewListMarker` で見分け、本文の左端をそろえる（`PreviewAppKitIndent`）。
    private static func listMarkerAttributes() -> [NSAttributedString.Key: Any] {
        var attributes = baseAttributes(font: .systemFont(ofSize: bodyFontSize))
        attributes[.previewListMarker] = true
        return attributes
    }

    /// 深さ `depth` のリスト項目の行頭記号の位置。タスクのチェックボックスもここに置く。
    nonisolated static func listMarkerIndent(depth: Int) -> CGFloat { CGFloat(12 + depth * 24) }

    /// 深さ `depth` のリスト項目の本文の左端。項目の続きの段落（深さ `depth + 1`）も同じ位置にそろう。
    nonisolated static func listBodyIndent(depth: Int) -> CGFloat { CGFloat(32 + depth * 24) }

    /// リスト項目の行間。項目の間にも同じ間隔だけを空け、段落の間隔は足さない。
    /// 段落の行間（`lineSpacing` 3）と同じ値にし、段落、リストを含まないコールアウト、リストで行の間隔（21pt）をそろえる。
    /// コールアウトの中と外、折り返した行と次の項目でも同じ間隔になる。
    nonisolated static let listLineSpacing: CGFloat = 3

    private static func applyListIndent(to text: NSMutableAttributedString, depth: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = listMarkerIndent(depth: depth)
        paragraph.headIndent = listBodyIndent(depth: depth)
        paragraph.lineSpacing = listLineSpacing
        paragraph.paragraphSpacing = 0
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
    }

    private static func applyContinuationIndent(to text: NSMutableAttributedString, depth: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = listBodyIndent(depth: depth - 1)
        paragraph.headIndent = paragraph.firstLineHeadIndent
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 4
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
    }
}

/// 同じ引用の深さで続く文章をまとめ、コードブロックや深さの変わり目で区切る。
@MainActor
private struct DocumentSegmentBuilder {
    private var segments: [MarkdownRenderer.DocumentSegment] = []
    private var pending = NSMutableAttributedString()
    private var pendingDepth = 0

    mutating func appendText(_ text: NSAttributedString, quoteDepth: Int) {
        guard text.length > 0 else { return }
        if quoteDepth != pendingDepth {
            flush()
            pendingDepth = quoteDepth
        }
        pending.append(text)
    }

    mutating func appendCodeBlock(_ block: MarkdownBlock, rendered: NSAttributedString, quoteDepth: Int) {
        flush()
        segments.append(.codeBlock(block, rendered: rendered, quoteDepth: quoteDepth))
    }

    mutating func finish() -> [MarkdownRenderer.DocumentSegment] {
        flush()
        return segments
    }

    /// 区切りの間は縦の間隔で表すため、文章の部分の先頭と末尾の改行を除く。
    /// 除かないと、コードブロックの前後の空行が引用記号だけの行になる。
    private mutating func flush() {
        defer { pending = NSMutableAttributedString() }
        let source = pending.string as NSString
        var start = 0, end = source.length
        while start < end, source.character(at: start) == 0x0A { start += 1 }
        while end > start, source.character(at: end - 1) == 0x0A { end -= 1 }
        guard start < end else { return }
        var text = pending.attributedSubstring(from: NSRange(location: start, length: end - start))
        for _ in 0..<pendingDepth { text = MarkdownRenderer.quote(text) }
        segments.append(.text(text))
    }
}

struct MarkdownImageLayout {
    let markdown: String
    let widths: [CGFloat?]
    let standaloneCaption: String?

    private static let widthExpression = try! NSRegularExpression(
        pattern: #"^\{width=([1-9][0-9]{0,3})(?:px)?\}"#)

    /// The source range includes the optional width so extraction never splits it from its image.
    static func image(at location: Int, in line: String, references: [String: MarkdownReference])
        -> (destination: String, range: NSRange)? {
        let inline = MarkdownLinkSyntax.inlineLinks(in: line).filter(\.isImage).map { ($0.destination, $0.range) }
        let referenced = MarkdownRenderer.referenceMatches(in: line, using: references)
            .filter { $0.match.range(at: 1).length > 0 }
            .map { ($0.reference.destination, $0.match.range) }
        for (destination, link) in inline + referenced {
            let suffix = NSRange(location: NSMaxRange(link), length: line.utf16.count - NSMaxRange(link))
            let width = widthExpression.firstMatch(in: line, range: suffix)?.range.length ?? 0
            let range = NSRange(location: link.location, length: link.length + width)
            if NSLocationInRange(location, range) { return (destination, range) }
        }
        return nil
    }

    static func parse(_ markdown: String) -> Self {
        let source = markdown as NSString
        let codeRanges = MarkdownInlineSyntax.codeSpanRanges(in: markdown)
        let expression = widthExpression
        var widths: [CGFloat?] = []
        var removals: [NSRange] = []
        var caption: String?
        let links = MarkdownLinkSyntax.inlineLinks(in: markdown).filter { link in
            link.isImage && !codeRanges.contains(where: { NSLocationInRange(link.range.location, $0) })
        }
        for link in links {
            let suffixStart = NSMaxRange(link.range)
            let suffix = source.substring(from: suffixStart)
            let match = expression.firstMatch(in: suffix,
                range: NSRange(location: 0, length: (suffix as NSString).length))
            let width = match.flatMap { Int((suffix as NSString).substring(with: $0.range(at: 1))) }
            widths.append(width.map(CGFloat.init))
            if let match {
                removals.append(NSRange(location: suffixStart, length: match.range.length))
            }
            let imageText = source.substring(with: link.range)
            let attributeText = match.map { (suffix as NSString).substring(with: $0.range) } ?? ""
            if links.count == 1,
               markdown.trimmingCharacters(in: .whitespacesAndNewlines) == imageText + attributeText {
                caption = source.substring(with: link.labelRange)
            }
        }
        let stripped = NSMutableString(string: markdown)
        for range in removals.reversed() { stripped.replaceCharacters(in: range, with: "") }
        return Self(markdown: stripped as String, widths: widths, standaloneCaption: caption)
    }
}

final class MarkdownImageAttachment: NSTextAttachment {
    override func attachmentBounds(for textContainer: NSTextContainer?,
                                   proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint,
                                   characterIndex charIndex: Int) -> CGRect {
        let original = bounds.size.width > 0 && bounds.size.height > 0
            ? bounds.size : image?.size ?? .zero
        guard original.width > 0, original.height > 0 else { return .zero }
        let availableWidth = max(1, lineFrag.maxX - position.x - 8)
        let scale = min(1, availableWidth / original.width)
        return CGRect(x: 0, y: 0, width: original.width * scale, height: original.height * scale)
    }
}

extension NSAttributedString.Key {
    /// 背景で読み込み中のローカル画像の仮表示。描画キャッシュはこの結果を保持しない。
    static let pendingLocalImage = NSAttributedString.Key("MKTownPendingLocalImage")
    /// リスト項目の行頭記号の範囲。`PreviewAppKitIndent` が記号の幅を測り、本文の位置をそろえるために使う。
    static let previewListMarker = NSAttributedString.Key("MKTownPreviewListMarker")
    /// 引用記号（`│  `）の範囲。`PreviewAppKitIndent` が引用記号を行頭に固定するために使う。
    static let previewQuotePrefix = NSAttributedString.Key("MKTownPreviewQuotePrefix")
}

extension NSAttributedString {
    var containsPendingLocalImage: Bool {
        var found = false
        enumerateAttribute(.pendingLocalImage, in: NSRange(location: 0, length: length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}
