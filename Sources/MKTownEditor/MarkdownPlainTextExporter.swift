import AppKit
import Foundation

struct MarkdownPlainTextOptions: Sendable {
    var linkDestinations = false
    var footnotes = true
    var imageDescriptions = true
}

enum MarkdownPlainTextExporter {
    private static let footnoteDefinition = try! NSRegularExpression(
        pattern: #"^\[\^([^\]]+)\]:[ \t]*(.*)$"#
    )
    private static let footnoteReference = try! NSRegularExpression(
        pattern: #"\[\^([^\]]+)\]"#
    )

    static func render(_ markdown: String, options: MarkdownPlainTextOptions) -> String {
        let (body, notes) = extractFootnotes(markdown)
        let analysis = MarkdownAnalysis(body)
        var parts = analysis.rootBlocks.compactMap {
            block($0, analysis: analysis, options: options)
        }
        let labels = inlineFootnoteLabels(analysis, usedIDs: Set(notes.map { $0.id.lowercased() }))
        parts = parts.map { part in
            analysis.footnotes.replacingInlineTokens(in: part) { note in
                options.footnotes ? labels[note.number].map { "[\($0)]" } ?? "" : ""
            }
        }
        // `body` に定義は残っていないため、解析結果の脚注はインライン形式だけになる。
        let allNotes = notes + analysis.footnotes.entries.compactMap { note in
            labels[note.number].map { (id: $0, text: note.content) }
        }
        if options.footnotes, !allNotes.isEmpty {
            parts.append(allNotes.map {
                let text = inline($0.text, analysis: analysis, options: options)
                return "[\($0.id)] \(analysis.footnotes.replacingInlineTokens(in: text))"
            }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// インライン形式の脚注にはIDがないため、参照形式のIDと重ならない連番を振る。
    private static func inlineFootnoteLabels(_ analysis: MarkdownAnalysis, usedIDs: Set<String>) -> [Int: String] {
        var labels: [Int: String] = [:]
        var next = 1
        for note in analysis.footnotes.entries {
            while usedIDs.contains(String(next)) { next += 1 }
            labels[note.number] = String(next)
            next += 1
        }
        return labels
    }

    private static func block(_ block: MarkdownBlock, analysis: MarkdownAnalysis,
                              options: MarkdownPlainTextOptions) -> String? {
        switch block.kind {
        case .blank, .horizontalRule: return nil
        case .heading:
            return inline(MarkdownRenderer.paragraphContent(block), analysis: analysis, options: options)
        case .paragraph:
            if let definitions = MarkdownDefinitionList(block, dialect: analysis.dialect) {
                return definitions.entries.map { entry in
                    let term = inline(entry.term, analysis: analysis, options: options)
                    return entry.definitions.map {
                        term + " — " + inline($0, analysis: analysis, options: options)
                    }.joined(separator: "\n")
                }.joined(separator: "\n")
            }
            return inline(MarkdownRenderer.paragraphContent(block), analysis: analysis, options: options)
        case .quote:
            return analysis.children(of: block).compactMap {
                self.block($0, analysis: analysis, options: options)
            }.joined(separator: "\n\n")
        case .unorderedList, .orderedList:
            let content = block.task?.content ?? MarkdownRenderer.paragraphContent(block)
            let item = inline(content, analysis: analysis, options: options)
            let children = analysis.children(of: block).compactMap {
                self.block($0, analysis: analysis, options: options)
            }
            return ([item] + children).joined(separator: "\n")
        case .codeBlock: return block.content
        case .table:
            guard let table = block.table else { return nil }
            let rows = [table.header] + table.rows
            return rows.map { row in
                row.map { inline($0, analysis: analysis, options: options) }.joined(separator: "\t")
            }.joined(separator: "\n")
        }
    }

    private static func inline(_ markdown: String, analysis: MarkdownAnalysis,
                               options: MarkdownPlainTextOptions) -> String {
        let references = replaceFootnoteReferences(
            in: analysis.footnotes.replacingInlineNotes(in: markdown), include: options.footnotes)
        let resolved = MarkdownRenderer.resolveReferences(
            in: MarkdownEmoji.replace(in: MarkdownInlineExtensions.plainText(in: references)),
            using: analysis.references)
        let parsing = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: resolved, options: parsing) else {
            return resolved
        }
        let value = NSAttributedString(parsed)
        let source = value.string as NSString
        var result = ""
        var activeLink: String?
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, range, _ in
            let link = (attributes[.link] as? URL)?.relativeString ?? attributes[.link] as? String
            if activeLink != link {
                if let activeLink, options.linkDestinations { result += " (\(activeLink))" }
                activeLink = link
            }
            if attributes[.imageURL] != nil {
                if options.imageDescriptions {
                    result += (attributes[.alternateDescription] as? String)
                        ?? source.substring(with: range)
                }
            } else {
                result += source.substring(with: range)
            }
        }
        if let activeLink, options.linkDestinations { result += " (\(activeLink))" }
        return result
    }

    private static func replaceFootnoteReferences(in text: String, include: Bool) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        let codeSpans = MarkdownInlineSyntax.codeSpanRanges(in: text)
        for match in footnoteReference.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            if codeSpans.contains(where: { NSLocationInRange(match.range.location, $0) }) { continue }
            let id = source.substring(with: match.range(at: 1))
            result.replaceCharacters(in: match.range, with: include ? "[\(id)]" : "")
        }
        return result as String
    }

    private static func extractFootnotes(_ markdown: String) -> (String, [(id: String, text: String)]) {
        let lines = markdown.components(separatedBy: "\n")
        let codeRanges = MarkdownAnalysis(markdown).blocks.compactMap { block -> NSRange? in
            if case .codeBlock = block.kind { return block.sourceRange }
            return nil
        }
        var lineOffsets: [Int] = []
        var offset = 0
        for line in lines {
            lineOffsets.append(offset)
            offset += (line as NSString).length + 1
        }
        var body: [String] = []
        var notes: [(id: String, text: String)] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let source = line as NSString
            let insideCode = codeRanges.contains { NSLocationInRange(lineOffsets[index], $0) }
            if !insideCode, let match = footnoteDefinition.firstMatch(in: line,
                range: NSRange(location: 0, length: source.length)) {
                let id = source.substring(with: match.range(at: 1))
                var text = source.substring(with: match.range(at: 2))
                index += 1
                while index < lines.count && (lines[index].hasPrefix("    ") || lines[index].hasPrefix("\t")) {
                    text += " " + lines[index].trimmingCharacters(in: .whitespaces)
                    index += 1
                }
                notes.append((id, text))
            } else {
                body.append(line)
                index += 1
            }
        }
        return (body.joined(separator: "\n"), notes)
    }
}
