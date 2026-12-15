import CryptoKit
import Foundation

enum WorkspaceFileOperationError: LocalizedError {
    case outsideWorkspace
    case destinationExists
    case sourceMissing
    case unreadableDocument(URL)
    case documentChanged(URL)
    case rollbackFailed([URL])
    case indexTruncated
    case invalidName
    case workspaceChanged
    case openDocumentChanged(URL)
    case unrepresentableText(URL, MarkdownTextEncoding, Int)

    var errorDescription: String? {
        switch self {
        case .outsideWorkspace: String(localized: "ワークスペースの外には移動できません。")
        case .destinationExists: String(localized: "同じ名前のファイルまたはフォルダが既にあります。")
        case .sourceMissing: String(localized: "元のファイルまたはフォルダが見つかりません。")
        case let .unreadableDocument(url): String(localized: "リンクを確認するための書類を読めません: \(url.lastPathComponent)")
        case let .documentChanged(url): String(localized: "確認後に書類が変更されました: \(url.lastPathComponent)")
        case let .rollbackFailed(urls):
            String(localized: "次の項目を復元できませんでした。内容を確認してください。") + "\n" +
                urls.map(\.path).joined(separator: "\n")
        case .indexTruncated: String(localized: "ファイル一覧が上限を超えたため、リンク更新を安全に確認できません。")
        case .invalidName: String(localized: "ファイル名またはフォルダ名を確認してください。")
        case .workspaceChanged: String(localized: "確認後にワークスペース内の書類が増減しました。もう一度確認してください。")
        case let .openDocumentChanged(url): String(localized: "確認後に開いている書類が変更されました: \(url.lastPathComponent)")
        case let .unrepresentableText(url, encoding, line):
            String(localized: "\(url.lastPathComponent) の \(line) 行目に \(encoding.title) で保存できない文字があります。")
        }
    }
}

extension MarkdownDocument {
    func encodedData(for url: URL) throws -> Data {
        do {
            return try encodedData()
        } catch is UnrepresentableTextError {
            guard let first = MarkdownEncodingConverter.unrepresentableRanges(in: text, as: encoding).first else {
                throw UnrepresentableTextError()
            }
            let line = MarkdownLineIndex(text).line(containingUTF16Offset: first.location)
            throw WorkspaceFileOperationError.unrepresentableText(url, encoding, line)
        }
    }
}

struct WorkspaceDocumentChange: Sendable {
    let oldURL: URL
    let newURL: URL
    let originalData: Data
    let updatedData: Data
    let linkCount: Int
    let linkChanges: [WorkspaceLinkChange]
    let updatedOpenText: String?
}

struct WorkspaceLinkChange: Sendable {
    let range: NSRange
    let before: String
    let after: String
}

/// File identity used to skip re-reading unchanged documents.
///
/// Size and modification date alone are not a content identity: timestamps are coarse on some
/// volumes, and tools can rewrite a file with same-length content while preserving its date. On
/// APFS and HFS+ the file system's generation identifier changes whenever the data is rewritten,
/// so equal metadata that includes it proves unchanged contents. Volumes without it (exFAT, some
/// network file systems) report nil, and callers must then compare contents instead.
struct WorkspaceFileMetadata: Sendable, Equatable {
    typealias Reader = @Sendable (URL) throws -> WorkspaceFileMetadata

    let modified: Date?
    let size: Int?
    let generation: Data?

    init(url: URL) throws {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try fresh.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey,
                                                        .generationIdentifierKey])
        self.init(modified: values.contentModificationDate, size: values.fileSize,
                  generation: (values.generationIdentifier as? NSData).map { Data(referencing: $0) })
    }

    init(modified: Date?, size: Int?, generation: Data?) {
        self.modified = modified
        self.size = size
        self.generation = generation
    }

    /// Whether equal metadata implies equal contents.
    var identifiesContent: Bool { generation != nil }

    /// True when both describe the same contents without reading the file.
    func matchesContent(of other: WorkspaceFileMetadata) -> Bool {
        self == other && identifiesContent
    }

    static let read: Reader = { try WorkspaceFileMetadata(url: $0) }
}

final class WorkspaceLinkAnalysisCache: @unchecked Sendable {
    static let shared = WorkspaceLinkAnalysisCache()
    struct Entry {
        let metadata: WorkspaceFileMetadata
        let original: Data
        let digest: Data
        let fromOpenBuffer: Bool
        let candidates: [MarkdownTextEncoding]
        let document: MarkdownDocument?
        let analysis: MarkdownAnalysis?

        func matches(openDocument: MarkdownDocument?, candidates: [MarkdownTextEncoding]) -> Bool {
            guard self.candidates == candidates else { return false }
            guard let openDocument else { return !fromOpenBuffer }
            return fromOpenBuffer && document?.matchesWorkspaceSnapshot(openDocument) == true
        }
    }
    private let lock = NSLock()
    private final class CachedEntry: NSObject {
        let value: Entry
        init(_ value: Entry) { self.value = value }
    }
    private let entries = NSCache<NSURL, CachedEntry>()
    let readMetadata: WorkspaceFileMetadata.Reader

    init(readMetadata: @escaping WorkspaceFileMetadata.Reader = WorkspaceFileMetadata.read) {
        self.readMetadata = readMetadata
        entries.totalCostLimit = 64_000_000
        entries.countLimit = 50_000
    }
    private var builds = 0
    var analysisBuildCount: Int { lock.lock(); defer { lock.unlock() }; return builds }

    func load(_ url: URL, openDocument: MarkdownDocument?,
              candidates: [MarkdownTextEncoding] = MarkdownEncodingPreferences.candidates()) throws -> Entry {
        try Task.checkCancellation()
        let metadata = try readMetadata(url)
        let previous = entries.object(forKey: url as NSURL)?.value
        let sameInput = previous?.matches(openDocument: openDocument, candidates: candidates) == true
        if let previous, previous.metadata.matchesContent(of: metadata), sameInput {
            return previous
        }
        let data: Data
        let digest: Data
        if let previous, previous.metadata.matchesContent(of: metadata) {
            data = previous.original
            digest = previous.digest
        } else {
            // Without a generation identifier, equal size and date are confirmed by content.
            data = try Data(contentsOf: url)
            digest = Data(SHA256.hash(data: data))
        }
        try Task.checkCancellation()
        let entry: Entry
        if let previous, previous.digest == digest, sameInput {
            entry = Entry(metadata: metadata, original: data, digest: digest,
                          fromOpenBuffer: openDocument != nil, candidates: candidates,
                          document: previous.document, analysis: previous.analysis)
        } else {
            let document = openDocument ?? (try? MarkdownDocument(data: data, candidates: candidates))
            let analysis = document.map { MarkdownAnalysis($0.text) }
            try Task.checkCancellation()
            entry = Entry(metadata: metadata, original: data, digest: digest,
                          fromOpenBuffer: openDocument != nil, candidates: candidates,
                          document: document, analysis: analysis)
            lock.lock()
            if analysis != nil { builds += 1 }
            lock.unlock()
        }
        entries.setObject(CachedEntry(entry), forKey: url as NSURL, cost: data.count * 4)
        return entry
    }
}

struct WorkspaceDocumentSnapshot: Sendable {
    let url: URL
    let digest: Data
    let metadata: WorkspaceFileMetadata
}

/// A failed writer can throw either before or after replacing its file. Only undo
/// attempts that reached the writer, and only while the exact output is still there.
struct WorkspaceFileEdit {
    typealias Writer = (Data, URL) throws -> Void
    let url: URL
    let original: Data
    let updated: Data

    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    static func apply(_ edits: [Self], attempted: inout [Self], write: Writer) throws {
        for edit in edits {
            try Task.checkCancellation()
            try edit.coordinate { url in
                try Task.checkCancellation()
                guard (try? Data(contentsOf: url)) == edit.original else {
                    throw WorkspaceFileOperationError.documentChanged(edit.url)
                }
                attempted.append(edit)
                try write(edit.updated, url)
            }
        }
        try Task.checkCancellation()
    }

    static func restore(_ attempted: [Self]) -> [URL] {
        // Cancellation of the operation must not interrupt recovery.
        var failed: [URL] = []
        for edit in attempted.reversed() {
            do {
                try edit.coordinate { url in
                    let current = try Data(contentsOf: url)
                    if current == edit.original { return }
                    guard current == edit.updated else {
                        throw WorkspaceFileOperationError.documentChanged(edit.url)
                    }
                    try writeAtomically(edit.original, to: url)
                }
            } catch {
                failed.append(edit.url)
            }
        }
        return failed
    }

    private func coordinate(_ body: (URL) throws -> Void) throws {
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { target in
            result = Result {
                guard target.standardizedFileURL.path == url.standardizedFileURL.path,
                      target.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else {
                    throw WorkspaceFileOperationError.documentChanged(url)
                }
                try body(target)
            }
        }
        if let error { throw error }
        guard let result else { throw WorkspaceFileOperationError.documentChanged(url) }
        try result.get()
    }
}

struct WorkspaceMovePlan: Sendable {
    let rootURL: URL
    let sourceURL: URL
    let destinationURL: URL
    let sourceIdentity: ItemIdentity
    let changes: [WorkspaceDocumentChange]
    let inspectedDocuments: [WorkspaceDocumentSnapshot]
    let inspectedOpenDocuments: [URL: MarkdownDocument]
    var skippedDocuments: [URL] = []
    let skippedDirectoryURLs: Set<URL>
    var isTruncated = false
    var readMetadata: WorkspaceFileMetadata.Reader = WorkspaceFileMetadata.read
    var scanMaximumEntries = WorkspaceFileIndex.maximumEntries

    // Folders and attachments have no document bytes in the plan. Check that
    // the item at the path still belongs to this move before moving it back.
    struct ItemIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw WorkspaceFileOperationError.sourceMissing }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    var changedLinks: Int { changes.reduce(0) { $0 + $1.linkCount } }

    func validateCurrentState() throws {
        let manager = FileManager.default
        guard !isTruncated else { throw WorkspaceFileOperationError.indexTruncated }
        let currentIndex = try WorkspaceFileIndex.scan(root: rootURL, maximumEntries: scanMaximumEntries)
        guard !currentIndex.isTruncated else { throw WorkspaceFileOperationError.indexTruncated }
        let currentDocuments = Set(WorkspaceFileOperations.markdownFiles(in: currentIndex.nodes)
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let plannedDocuments = Set((inspectedDocuments.map(\.url) + skippedDocuments).map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path
        })
        guard currentIndex.skippedDirectoryURLs == skippedDirectoryURLs,
              currentDocuments == plannedDocuments else {
            throw WorkspaceFileOperationError.workspaceChanged
        }
        guard manager.fileExists(atPath: sourceURL.path) else {
            throw WorkspaceFileOperationError.sourceMissing
        }
        guard !manager.fileExists(atPath: destinationURL.path) else {
            throw WorkspaceFileOperationError.destinationExists
        }
        // A document that could not be read while planning (offline cloud file, permissions)
        // may now hold links to the moved item. Its links were never examined, so stop and
        // ask for a new plan once it becomes readable.
        let inspectedPaths = Set(inspectedDocuments.map(\.url.path))
        for skipped in skippedDocuments where !inspectedPaths.contains(skipped.path) {
            try Task.checkCancellation()
            if (try? Data(contentsOf: skipped)) != nil {
                throw WorkspaceFileOperationError.documentChanged(skipped)
            }
        }
        let affected = Set(changes.map(\.oldURL))
        for snapshot in inspectedDocuments {
            try Task.checkCancellation()
            guard let metadata = try? readMetadata(snapshot.url), metadata == snapshot.metadata else {
                throw WorkspaceFileOperationError.documentChanged(snapshot.url)
            }
            // Rewritten documents, documents under the moved folder, and documents on volumes
            // without a generation identifier are confirmed by content before committing.
            let confirmByContent = affected.contains(snapshot.url)
                || snapshot.url.path.hasPrefix(sourceURL.path + "/")
                || !metadata.identifiesContent
            guard confirmByContent else { continue }
            guard let current = try? Data(contentsOf: snapshot.url),
                  Data(SHA256.hash(data: current)) == snapshot.digest else {
                throw WorkspaceFileOperationError.documentChanged(snapshot.url)
            }
        }
    }

    private var edits: [WorkspaceFileEdit] {
        changes.compactMap { change in
            guard change.linkCount > 0 else { return nil }
            return WorkspaceFileEdit(url: change.newURL, original: change.originalData, updated: change.updatedData)
        }
    }

    func apply(write: WorkspaceFileEdit.Writer = WorkspaceFileEdit.writeAtomically) throws {
        try validateCurrentState()
        try Task.checkCancellation()
        try move(from: sourceURL, to: destinationURL)
        var attempted: [WorkspaceFileEdit] = []
        do {
            try WorkspaceFileEdit.apply(edits, attempted: &attempted, write: write)
        } catch {
            try rollback(attempted)
            throw error
        }
    }

    private func move(from: URL, to: URL) throws {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: from, options: .forMoving,
                               writingItemAt: to, options: [], error: &error) { origin, target in
            result = Result {
                guard origin.path == from.path, target.path == to.path,
                      origin.resolvingSymlinksInPath().standardizedFileURL.path == from.path,
                      target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                        == to.deletingLastPathComponent().path else {
                    throw WorkspaceFileOperationError.workspaceChanged
                }
                if let document = changes.first(where: { $0.oldURL == sourceURL }) {
                    // Rewriting links atomically can change the document's inode.
                    guard (try? Data(contentsOf: origin)) == document.originalData else {
                        throw WorkspaceFileOperationError.documentChanged(from)
                    }
                } else if try ItemIdentity(origin) != sourceIdentity {
                    throw WorkspaceFileOperationError.documentChanged(from)
                }
                guard !FileManager.default.fileExists(atPath: target.path) else {
                    throw WorkspaceFileOperationError.destinationExists
                }
                coordinator.item(at: origin, willMoveTo: target)
                try FileManager.default.moveItem(at: origin, to: target)
                coordinator.item(at: origin, didMoveTo: target)
            }
        }
        if let error { throw error }
        guard let result else { throw WorkspaceFileOperationError.workspaceChanged }
        try result.get()
    }

    func validateAppliedData() throws {
        if !changes.contains(where: { $0.oldURL == sourceURL }),
           (try? ItemIdentity(destinationURL)) != sourceIdentity {
            throw WorkspaceFileOperationError.documentChanged(destinationURL)
        }
        for change in changes {
            try Task.checkCancellation()
            guard let current = try? Data(contentsOf: change.newURL),
                  current == change.updatedData else {
                throw WorkspaceFileOperationError.documentChanged(change.newURL)
            }
        }
    }

    func rollback() throws {
        try rollback(edits)
    }

    private func rollback(_ attempted: [WorkspaceFileEdit]) throws {
        // A replacement folder may contain different files at the same paths.
        let sameItem = (try? ItemIdentity(destinationURL)) == sourceIdentity
        let safe = sameItem ? attempted : attempted.filter { !$0.url.path.hasPrefix(destinationURL.path + "/") }
        var failed = WorkspaceFileEdit.restore(safe)
        do {
            try move(from: destinationURL, to: sourceURL)
            // After undoing a folder move, report the paths where the files are now.
            failed = failed.map { WorkspaceFileOperations.mapped($0, from: destinationURL, to: sourceURL) }
        } catch {
            if !failed.contains(destinationURL) { failed.append(destinationURL) }
        }
        if !failed.isEmpty { throw WorkspaceFileOperationError.rollbackFailed(failed) }
    }
}

enum WorkspaceFileOperations {
    static func planMove(source: URL, destination: URL, root: URL,
                         openDocuments: [URL: MarkdownDocument] = [:],
                         cache: WorkspaceLinkAnalysisCache = .shared,
                         scanMaximumEntries: Int = WorkspaceFileIndex.maximumEntries) throws -> WorkspaceMovePlan {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let destination = destination.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(destination.lastPathComponent)
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        guard isInside(source, root: root), isInside(destination, root: root),
              !isInside(destination, root: source) else {
            throw WorkspaceFileOperationError.outsideWorkspace
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw WorkspaceFileOperationError.sourceMissing
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw WorkspaceFileOperationError.destinationExists
        }
        let sourceIdentity = try WorkspaceMovePlan.ItemIdentity(source)
        let index = try WorkspaceFileIndex.scan(root: root, maximumEntries: scanMaximumEntries)
        guard !index.isTruncated else { throw WorkspaceFileOperationError.indexTruncated }
        let documents = markdownFiles(in: index.nodes)
        let documentIndex = WorkspaceDocumentIndex(documents: documents, root: root)
        let movedIndex = WorkspaceDocumentIndex(
            documents: documents.map { mapped($0, from: source, to: destination) }, root: root)
        let openBuffers = openDocuments.reduce(into: [URL: MarkdownDocument]()) { result, item in
            result[item.key.resolvingSymlinksInPath().standardizedFileURL] = item.value
        }
        let workspaceDocumentPaths = Set(documents.map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path
        })
        let inspectedOpenDocuments = openBuffers.filter {
            workspaceDocumentPaths.contains($0.key.path)
        }
        var changes: [WorkspaceDocumentChange] = []
        var inspectedDocuments: [WorkspaceDocumentSnapshot] = []
        var skippedDocuments: [URL] = []
        let candidates = MarkdownEncodingPreferences.candidates()
        for scannedDocument in documents {
            let document = scannedDocument.resolvingSymlinksInPath().standardizedFileURL
            try Task.checkCancellation()
            guard let entry = try? cache.load(document, openDocument: openBuffers[document], candidates: candidates) else {
                try Task.checkCancellation()
                skippedDocuments.append(document)
                continue
            }
            let original = entry.original
            inspectedDocuments.append(WorkspaceDocumentSnapshot(url: document, digest: entry.digest,
                metadata: entry.metadata))
            guard let opened = entry.document, let analysis = entry.analysis else {
                skippedDocuments.append(document)
                continue
            }
            let newURL = mapped(document, from: source, to: destination)
            let (updated, links) = rewriteLinks(opened.text, documentURL: document,
                                                newDocumentURL: newURL,
                                                source: source, destination: destination,
                                                documentIndex: documentIndex, movedIndex: movedIndex, analysis: analysis)
            if !links.isEmpty || document != newURL {
                var updatedDocument = opened
                updatedDocument.text = updated
                changes.append(WorkspaceDocumentChange(oldURL: document, newURL: newURL,
                                                       originalData: original,
                                                       updatedData: links.isEmpty ? original : try updatedDocument.encodedData(for: document),
                                                       linkCount: links.count,
                                                       linkChanges: links,
                                                       updatedOpenText: openBuffers[document] == nil ? nil : updated))
            }
        }
        return WorkspaceMovePlan(rootURL: root, sourceURL: source,
                                 destinationURL: destination, sourceIdentity: sourceIdentity, changes: changes,
                                 inspectedDocuments: inspectedDocuments,
                                 inspectedOpenDocuments: inspectedOpenDocuments,
                                 skippedDocuments: skippedDocuments,
                                 skippedDirectoryURLs: index.skippedDirectoryURLs, isTruncated: index.isTruncated,
                                 readMetadata: cache.readMetadata, scanMaximumEntries: scanMaximumEntries)
    }

    static func create(name: String, in directory: URL, root: URL, folder: Bool,
                       contents: String = "") throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains(":"), !trimmed.hasPrefix(".") else {
            throw WorkspaceFileOperationError.invalidName
        }
        let directory = directory.resolvingSymlinksInPath().standardizedFileURL
        guard isInside(directory, root: root),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw WorkspaceFileOperationError.outsideWorkspace
        }
        let filename = !folder && URL(fileURLWithPath: trimmed).pathExtension.isEmpty
            ? trimmed + ".md" : trimmed
        let destination = directory.appendingPathComponent(filename).resolvingSymlinksInPath()
        guard isInside(destination, root: root) else {
            throw WorkspaceFileOperationError.outsideWorkspace
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw WorkspaceFileOperationError.destinationExists
        }
        if folder {
            try FileManager.default.createDirectory(at: destination,
                                                     withIntermediateDirectories: false)
        } else {
            guard ["md", "markdown"].contains(destination.pathExtension.lowercased()) else {
                throw WorkspaceFileOperationError.invalidName
            }
            let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: Data(contents.utf8))
                try handle.close()
            } catch {
                try? handle.close()
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
        return destination
    }

    @discardableResult
    static func moveToTrash(_ url: URL, root: URL) throws -> URL? {
        guard isInside(url, root: root), url.resolvingSymlinksInPath() != root.resolvingSymlinksInPath() else {
            throw WorkspaceFileOperationError.outsideWorkspace
        }
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    fileprivate static func markdownFiles(in nodes: [WorkspaceNode]) -> [URL] {
        nodes.flatMap { node -> [URL] in
            if let children = node.children { return markdownFiles(in: children) }
            return node.isEditableDocument ? [node.url] : []
        }
    }

    private static func rewriteLinks(_ text: String, documentURL: URL, newDocumentURL: URL,
                                     source: URL, destination: URL,
                                     documentIndex: WorkspaceDocumentIndex, movedIndex: WorkspaceDocumentIndex, analysis: MarkdownAnalysis) -> (String, [WorkspaceLinkChange]) {
        let excluded = analysis.blocks.filter { $0.kind == .codeBlock }.map(\.sourceRange) +
            MarkdownInlineSyntax.codeSpanRanges(in: text)
        let context = DocumentContext(fileURL: documentURL)
        var edits: [WorkspaceLinkChange] = []
        let original = text as NSString
        for link in MarkdownLinkSyntax.inlineLinks(in: text) {
            if excluded.contains(where: { NSLocationInRange(link.range.location, $0) }) { continue }
            guard let newDestination = rebased(link.destination, context: context,
                                               newDocumentURL: newDocumentURL,
                                               source: source, destination: destination),
                  newDestination != link.destination else { continue }
            edits.append(WorkspaceLinkChange(
                range: link.destinationRange,
                before: original.substring(with: link.destinationRange),
                after: MarkdownLinkSyntax.escapeDestination(newDestination)
            ))
        }
        for reference in analysis.references.values {
            let range = reference.sourceRange
            if excluded.contains(where: { NSLocationInRange(range.location, $0) }) { continue }
            guard let newDestination = rebased(reference.destination, context: context,
                                               newDocumentURL: newDocumentURL,
                                               source: source, destination: destination),
                  newDestination != reference.destination else { continue }
            let line = original.substring(with: range)
            guard let separator = line.range(of: "]:"),
                  let target = line[separator.upperBound...].range(of: reference.destination) else { continue }
            let localRange = NSRange(target, in: line)
            edits.append(WorkspaceLinkChange(
                range: NSRange(location: range.location + localRange.location,
                               length: localRange.length),
                before: original.substring(with: NSRange(location: range.location + localRange.location,
                                                         length: localRange.length)),
                after: MarkdownLinkSyntax.escapeDestination(newDestination)
            ))
        }
        for wiki in WorkspaceWikiLinks.links(in: text, analysis: analysis) {
            guard let target = WorkspaceWikiLinks.resolve(wiki.target, from: documentURL,
                index: documentIndex) else { continue }
            let movedTarget = mapped(target, from: source, to: destination)
            guard movedIndex.resolveWikiLink(wiki.target, from: newDocumentURL).url
                != movedIndex.canonicalURL(movedTarget) else { continue }
            let rewritten = WorkspaceWikiLinks.target(for: movedTarget,
                from: newDocumentURL, index: movedIndex)
            guard rewritten != wiki.target else { continue }
            edits.append(WorkspaceLinkChange(range: wiki.targetRange,
                before: original.substring(with: wiki.targetRange), after: rewritten))
        }
        for embed in WorkspaceDocumentEmbed.links(in: text, analysis: analysis) {
            guard let target = documentIndex.resolveEmbed(embed.target, from: documentURL) else { continue }
            let movedTarget = mapped(target, from: source, to: destination)
            let rewritten = WorkspaceWikiLinks.embedTarget(for: movedTarget,
                from: newDocumentURL, index: movedIndex)
            guard rewritten != embed.target else { continue }
            edits.append(WorkspaceLinkChange(range: embed.targetRange,
                before: original.substring(with: embed.targetRange), after: rewritten))
        }
        let result = NSMutableString(string: text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: edit.range, with: edit.after)
        }
        return (result as String, edits.sorted { $0.range.location < $1.range.location })
    }

    private static func rebased(_ value: String, context: DocumentContext, newDocumentURL: URL,
                                source: URL, destination: URL) -> String? {
        let pieces = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces[0])
        guard let target = context.resolveLocalResource(path) else { return nil }
        let newTarget = mapped(target, from: source, to: destination)
        guard newTarget != target || newDocumentURL != context.fileURL else { return nil }
        let relative = relativePath(from: newDocumentURL.deletingLastPathComponent(), to: newTarget)
        let fragment = pieces.count > 1 ? "#" + pieces[1] : ""
        let escapedPath = relative.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: "?", with: "%3F")
        return escapedPath + fragment
    }

    fileprivate static func mapped(_ url: URL, from source: URL, to destination: URL) -> URL {
        let canonicalURL = url.resolvingSymlinksInPath().standardizedFileURL
        let canonicalSource = source.resolvingSymlinksInPath().standardizedFileURL
        guard isInside(canonicalURL, root: canonicalSource) else { return canonicalURL }
        let remaining = canonicalURL.pathComponents.dropFirst(canonicalSource.pathComponents.count)
        return remaining.reduce(destination) { $0.appendingPathComponent($1) }
    }

    private static func isInside(_ url: URL, root: URL) -> Bool {
        let components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let rootComponents = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return components.starts(with: rootComponents)
    }

    private static func relativePath(from directory: URL, to target: URL) -> String {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let dest = target.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let common = zip(base, dest).prefix(while: { $0.0 == $0.1 }).count
        return (Array(repeating: "..", count: base.count - common) + dest.dropFirst(common))
            .joined(separator: "/")
    }
}
