import Foundation

enum WorkspaceReplaceError: LocalizedError {
    case noMatches(skippedDirectories: Int)
    case tooManyMatches(skippedDirectories: Int)
    case documentChanged(URL)
    case documentOpen(URL)

    var errorDescription: String? {
        func withSkippedFolders(_ message: String, _ count: Int) -> String {
            guard count > 0 else { return message }
            return message + "\n" + String(localized: "読み込めなかったフォルダ: \(count)件")
        }
        return switch self {
        case let .noMatches(count):
            withSkippedFolders(String(localized: "置換対象がありません。"), count)
        case let .tooManyMatches(count):
            withSkippedFolders(String(localized: "一致が10,000件を超えました。対象パターンを絞ってください。"), count)
        case let .documentChanged(url): String(localized: "確認後に書類が変更されました: \(url.lastPathComponent)")
        case let .documentOpen(url): String(localized: "書類が開いています。保存して閉じてから置換してください: \(url.lastPathComponent)")
        }
    }
}

struct WorkspaceReplaceChange: Sendable {
    let url: URL
    let relativePath: String
    let originalData: Data
    let updatedData: Data
    let matches: [WorkspaceSearchResult]
    let previews: [WorkspaceReplacePreview]
}

struct WorkspaceReplacePreview: Sendable {
    let line: Int
    let before: String
    let after: String
}

struct WorkspaceReplacePlan: Sendable {
    let changes: [WorkspaceReplaceChange]
    var skippedDocuments: [URL] = []
    var skippedDirectories = 0
    var isTruncated = false

    var matchCount: Int { changes.reduce(0) { $0 + $1.matches.count } }

    func apply(selectedURLs: Set<URL>, openDocuments: [URL],
               write: WorkspaceFileEdit.Writer = WorkspaceFileEdit.writeAtomically) throws {
        let selectedPaths = Set(selectedURLs.map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path
        })
        let selected = changes.filter {
            selectedPaths.contains($0.url.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        guard !selected.isEmpty else { throw WorkspaceReplaceError.noMatches(skippedDirectories: skippedDirectories) }
        let openPaths = Set(openDocuments.map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path
        })
        for change in selected {
            try Task.checkCancellation()
            let path = change.url.resolvingSymlinksInPath().standardizedFileURL.path
            guard !openPaths.contains(path) else { throw WorkspaceReplaceError.documentOpen(change.url) }
            guard let data = try? Data(contentsOf: change.url),
                  data == change.originalData else {
                throw WorkspaceReplaceError.documentChanged(change.url)
            }
        }
        let edits = selected.map { WorkspaceFileEdit(url: $0.url, original: $0.originalData, updated: $0.updatedData) }
        var attempted: [WorkspaceFileEdit] = []
        do {
            try WorkspaceFileEdit.apply(edits, attempted: &attempted, write: write)
        } catch {
            let failed = WorkspaceFileEdit.restore(attempted)
            if !failed.isEmpty { throw WorkspaceFileOperationError.rollbackFailed(failed) }
            throw error
        }
    }
}

enum WorkspaceReplace {
    static func plan(root: URL, options: WorkspaceSearchOptions,
                     replacement: String) throws -> WorkspaceReplacePlan {
        let candidates = MarkdownEncodingPreferences.candidates()
        let report = try WorkspaceSearch.report(root: root, options: options,
                                                 maximumResults: 10_001, candidates: candidates)
        let matches = report.results
        guard !matches.isEmpty else { throw WorkspaceReplaceError.noMatches(skippedDirectories: report.skippedDirectories) }
        guard matches.count <= 10_000 else { throw WorkspaceReplaceError.tooManyMatches(skippedDirectories: report.skippedDirectories) }
        let grouped = Dictionary(grouping: matches, by: \.url)
        let changes = try grouped.keys.sorted { $0.path < $1.path }.map { url in
            try Task.checkCancellation()
            let entries = grouped[url] ?? []
            let data = try Data(contentsOf: url)
            var document = try MarkdownDocument(data: data, candidates: candidates)
            let source = document.text as NSString
            let compareOptions: NSString.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
            for entry in entries {
                guard entry.sourceRange.location + entry.sourceRange.length <= source.length,
                      source.substring(with: entry.sourceRange)
                        .compare(options.query, options: compareOptions) == .orderedSame else {
                    throw WorkspaceReplaceError.documentChanged(url)
                }
            }
            let previews = entries.map { entry in
                let start = max(0, entry.sourceRange.location - 32)
                let end = min(source.length, entry.sourceRange.location + entry.sourceRange.length + 32)
                let before = source.substring(with: NSRange(location: start, length: end - start))
                let after = (before as NSString).replacingCharacters(
                    in: NSRange(location: entry.sourceRange.location - start,
                                length: entry.sourceRange.length), with: replacement)
                return WorkspaceReplacePreview(line: entry.line, before: before, after: after)
            }
            guard document.replaceText(in: entries.map(\.sourceRange), with: replacement, preservingNewlines: false) else {
                throw WorkspaceReplaceError.documentChanged(url)
            }
            return WorkspaceReplaceChange(url: url.resolvingSymlinksInPath().standardizedFileURL,
                                          relativePath: entries[0].relativePath,
                                          originalData: data, updatedData: try document.encodedData(for: url),
                                          matches: entries, previews: previews)
        }
        return WorkspaceReplacePlan(changes: changes, skippedDocuments: report.skippedDocuments,
            skippedDirectories: report.skippedDirectories, isTruncated: report.isTruncated)
    }
}
