import Foundation

struct WorkspaceWikiLink: Equatable {
    let range: NSRange
    let targetRange: NSRange
    let target: String
    let alias: String?
}

enum WorkspaceWikiLinkResolution: Equatable, Sendable {
    case missing
    case resolved(URL)
    case ambiguous([URL])

    var url: URL? {
        if case let .resolved(url) = self { return url }
        return nil
    }

    fileprivate init(_ candidates: [URL]) {
        switch candidates.count {
        case 0: self = .missing
        case 1: self = .resolved(candidates[0])
        default: self = .ambiguous(candidates.sorted { $0.path < $1.path })
        }
    }
}

/// Canonicalize documents once per scan and use their indexed spelling when opening links.
struct WorkspaceDocumentIndex: Sendable {
    let canonical: Set<URL>
    private let byTitle: [String: [URL]]
    private let canonicalByPath: [String: URL]
    private let byWikiName: [String: [URL]]
    private let byFoldedWikiName: [String: [URL]]
    private let rootPrefix: String?

    init(documents: [URL], root: URL? = nil,
         canonicalize: (URL) -> URL = { $0.resolvingSymlinksInPath().standardizedFileURL }) {
        let prefix = root.map { directory in
            let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
            return path.hasSuffix("/") ? path : path + "/"
        }
        var paths: [String: URL] = [:]
        var urls = Set<URL>()
        for document in documents {
            let url = canonicalize(document)
            if let prefix, !url.path.hasPrefix(prefix) { continue }
            paths[document.standardizedFileURL.path] = url
            paths[url.path] = url
            urls.insert(url)
        }
        var names: [String: [URL]] = [:]
        var foldedNames: [String: [URL]] = [:]
        for url in urls {
            let title = url.deletingPathExtension().lastPathComponent
            let filename = url.lastPathComponent
            let spellings = filename == title || WorkspaceFileIndex.isDocumentFilename(title)
                ? [filename] : [filename, title]
            for spelling in spellings {
                names[spelling, default: []].append(url)
                foldedNames[Self.folded(spelling), default: []].append(url)
            }
        }
        canonical = urls
        canonicalByPath = paths
        byTitle = Dictionary(grouping: urls, by: { $0.deletingPathExtension().lastPathComponent })
        byWikiName = names
        byFoldedWikiName = foldedNames
        rootPrefix = prefix
    }

    func canonicalURL(_ url: URL) -> URL {
        canonicalByPath[url.standardizedFileURL.path] ?? url.resolvingSymlinksInPath().standardizedFileURL
    }

    func resolveWikiLink(_ target: String, from documentURL: URL) -> WorkspaceWikiLinkResolution {
        let target = target.trimmingCharacters(in: .whitespaces)
        guard Self.isValidTarget(target), !target.hasSuffix("/") else { return .missing }
        let source = canonicalURL(documentURL)
        if let rootPrefix, !source.path.hasPrefix(rootPrefix) { return .missing }
        let directory = source.deletingLastPathComponent()
        if target.contains("/") {
            let requested = directory.appendingPathComponent(target).standardizedFileURL
            if let rootPrefix, !requested.path.hasPrefix(rootPrefix) { return .missing }
            let name = requested.lastPathComponent
            let path = requested.deletingLastPathComponent().path
            let exact = (byWikiName[name] ?? []).filter { $0.deletingLastPathComponent().path == path }
            if !exact.isEmpty { return WorkspaceWikiLinkResolution(exact) }
            let foldedPath = Self.folded(path)
            let folded = (byFoldedWikiName[Self.folded(name)] ?? []).filter {
                Self.folded($0.deletingLastPathComponent().path) == foldedPath
            }
            return WorkspaceWikiLinkResolution(folded)
        }
        let exact = byWikiName[target] ?? []
        let folded = byFoldedWikiName[Self.folded(target)] ?? []
        for candidates in [exact, folded] where !candidates.isEmpty {
            let sameDirectory = candidates.filter { $0.deletingLastPathComponent().path == directory.path }
            return WorkspaceWikiLinkResolution(sameDirectory.isEmpty ? candidates : sameDirectory)
        }
        return .missing
    }

    /// Document embeds keep their existing name and path matching rules.
    func resolveEmbed(_ target: String, from documentURL: URL) -> URL? {
        guard Self.isValidTarget(target) else { return nil }
        let path = URL(fileURLWithPath: target).pathExtension.isEmpty ? target + ".md" : target
        let relative = canonicalURL(documentURL.deletingLastPathComponent().appendingPathComponent(path))
        if canonical.contains(relative) { return relative }
        guard !target.contains("/") else { return nil }
        let title = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
        let matches = byTitle[title] ?? []
        return matches.count == 1 ? matches.first : nil
    }

    static func isValidTarget(_ target: String) -> Bool {
        !target.isEmpty && !target.hasPrefix("/") && !target.contains("://") &&
            !target.contains("\\") && !target.contains("#") && !target.contains("?") &&
            !target.utf8.contains(0)
    }

    static func folded(_ value: String) -> String {
        value.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}

enum WorkspaceWikiLinks {
    private static let pattern = try! NSRegularExpression(pattern: #"\[\[([^\]\n|]+)(?:\|([^\]\n]+))?\]\]"#)

    static func links(in source: String, analysis: MarkdownAnalysis? = nil) -> [WorkspaceWikiLink] {
        let analysis = analysis ?? MarkdownAnalysis(source)
        let excludesMath = analysis.dialect == .extended && source.contains("$")
        let excluded = analysis.blocks.filter {
            $0.kind == .codeBlock ||
                (excludesMath && $0.kind == .paragraph && MarkdownMath.displayFormula($0.content) != nil)
        }.map(\.sourceRange)
            + (analysis.frontMatter.map { [$0.sourceRange] } ?? [])
        let tables = analysis.blocks.filter { $0.kind == .table }.map(\.sourceRange)
        return inlineLinks(in: source, excludesMath: excludesMath, escapesAliasPipeAt: { offset in
            tables.contains { NSLocationInRange(offset, $0) }
        }).filter { link in
            !excluded.contains { NSLocationInRange(link.range.location, $0) }
        }
    }

    static func inlineLinks(in source: String, escapesTablePipes: Bool = false) -> [WorkspaceWikiLink] {
        inlineLinks(in: source, excludesMath: source.contains("$"), escapesAliasPipeAt: { _ in escapesTablePipes })
    }

    private static func inlineLinks(in source: String, excludesMath: Bool,
                                    escapesAliasPipeAt: (Int) -> Bool) -> [WorkspaceWikiLink] {
        guard source.contains("[[") else { return [] }
        let text = source as NSString
        let code = MarkdownInlineSyntax.codeSpanRanges(in: source)
        let math = excludesMath ? MarkdownMath.inlineProofingRanges(in: source)
            .filter { !$0.isUnfinished }.map(\.range) : []
        return pattern.matches(in: source, range: NSRange(location: 0, length: text.length))
            .compactMap { match in
                let start = match.range.location
                guard !MarkdownInlineSyntax.intersects(match.range, sortedRanges: math),
                      !code.contains(where: { NSLocationInRange(start, $0) }),
                      !isEscaped(text, at: start),
                      !(start > 0 && text.character(at: start - 1) == 33) else { return nil }
                var targetRange = match.range(at: 1)
                let aliasRange = match.range(at: 2)
                let pipe = NSMaxRange(targetRange)
                // A table escape belongs to the separator, so replacing the target retains it.
                if aliasRange.location != NSNotFound, isEscaped(text, at: pipe), escapesAliasPipeAt(pipe) {
                    targetRange.length -= 1
                }
                let target = text.substring(with: targetRange)
                    .trimmingCharacters(in: .whitespaces)
                guard !target.isEmpty else { return nil }
                return WorkspaceWikiLink(range: match.range, targetRange: targetRange,
                    target: target, alias: aliasRange.location == NSNotFound ? nil
                        : text.substring(with: aliasRange))
            }
    }

    static func link(at selection: NSRange, in source: String) -> WorkspaceWikiLink? {
        links(in: source).first { link in
            selection.location >= link.range.location &&
                NSMaxRange(selection) <= NSMaxRange(link.range)
        }
    }

    static func resolve(_ target: String, from documentURL: URL, documents: [URL]) -> URL? {
        resolve(target, from: documentURL, index: WorkspaceDocumentIndex(documents: documents))
    }

    static func resolve(_ target: String, from documentURL: URL, index: WorkspaceDocumentIndex) -> URL? {
        index.resolveWikiLink(target, from: documentURL).url
    }

    static func target(for destination: URL, from documentURL: URL, documents: [URL]) -> String {
        target(for: destination, from: documentURL, index: WorkspaceDocumentIndex(documents: documents))
    }

    static func target(for destination: URL, from documentURL: URL, index: WorkspaceDocumentIndex) -> String {
        let title = destination.deletingPathExtension().lastPathComponent
        let canonical = index.canonicalURL(destination)
        if resolve(title, from: documentURL, index: index) == canonical { return title }
        let path = relativePath(from: documentURL.deletingLastPathComponent(), to: destination)
        let explicit = path.contains("/") ? path : "./" + path
        if path.hasSuffix(".md") {
            let extensionless = String(explicit.dropLast(3))
            if resolve(extensionless, from: documentURL, index: index) == canonical { return extensionless }
        }
        return explicit
    }

    static func embedTarget(for destination: URL, from documentURL: URL, index: WorkspaceDocumentIndex) -> String {
        let title = destination.deletingPathExtension().lastPathComponent
        if index.resolveEmbed(title, from: documentURL) == index.canonicalURL(destination) { return title }
        let path = relativePath(from: documentURL.deletingLastPathComponent(), to: destination)
        return path.hasSuffix(".md") ? String(path.dropLast(3)) : path
    }

    static func insertion(in source: String, selection: NSRange, target: String) -> MarkdownEdit? {
        let text = source as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= text.length,
              !target.isEmpty, !target.contains("[["), !target.contains("]]"),
              !target.contains("|") else { return nil }
        if let existing = link(at: selection, in: source) {
            return MarkdownEdit(range: existing.targetRange, replacement: target,
                selection: NSRange(location: existing.targetRange.location + (target as NSString).length,
                    length: 0))
        }
        let alias = selection.length > 0 ? text.substring(with: selection) : nil
        if let alias, alias.contains("|") || alias.contains("]]") || alias.contains("\n") {
            return nil
        }
        let replacement = "[[\(target)\(alias.map { "|" + $0 } ?? "")]]"
        return MarkdownEdit(range: selection, replacement: replacement,
            selection: NSRange(location: selection.location + (replacement as NSString).length,
                length: 0))
    }

    static func conversion(in source: String, selection: NSRange, documentURL: URL,
                           documents: [URL]) -> MarkdownEdit? {
        guard let link = link(at: selection, in: source),
              let target = resolve(link.target, from: documentURL, documents: documents) else { return nil }
        let path = relativePath(from: documentURL.deletingLastPathComponent(), to: target)
        let label = (link.alias ?? target.deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let replacement = "[\(label)](\(MarkdownLinkSyntax.escapeDestination(path)))"
        return MarkdownEdit(range: link.range, replacement: replacement,
            selection: NSRange(location: link.range.location + (replacement as NSString).length,
                length: 0))
    }

    static func relativePath(from directory: URL, to target: URL) -> String {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let dest = target.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let common = zip(base, dest).prefix(while: { $0.0 == $0.1 }).count
        return (Array(repeating: "..", count: base.count - common) + dest.dropFirst(common))
            .joined(separator: "/")
    }

    private static func isEscaped(_ source: NSString, at location: Int) -> Bool {
        var cursor = location - 1
        while cursor >= 0 && source.character(at: cursor) == 92 { cursor -= 1 }
        return (location - cursor - 1) % 2 == 1
    }
}
