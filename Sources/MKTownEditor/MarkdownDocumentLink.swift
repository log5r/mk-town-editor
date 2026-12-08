import Foundation

struct MarkdownDocumentLink: Equatable {
    let fileURL: URL
    let fragment: String?

    init(fileURL: URL, fragment: String? = nil) {
        self.fileURL = fileURL
        self.fragment = fragment
    }

    init?(url: URL, context: DocumentContext) {
        guard url.scheme == nil, url.host == nil, !url.path.isEmpty,
              let fileURL = context.resolveLocalResource(url.path),
              ["md", "markdown"].contains(fileURL.pathExtension.lowercased()) else { return nil }
        self.fileURL = fileURL
        fragment = url.fragment.flatMap { value in
            value.isEmpty ? nil : (value.removingPercentEncoding ?? value)
        }
    }
}

/// Shared by the native text view and the structured preview's OpenURLAction.
enum PreviewDocumentLink {
    case markdown(MarkdownDocumentLink)
    case wiki(String)

    init?(url: URL, context: DocumentContext) {
        if context.markdownDialect == .extended, let link = MarkdownWikiLink(url: url) {
            self = .wiki(link.target)
        } else if let link = MarkdownDocumentLink(url: url, context: context) {
            self = .markdown(link)
        } else {
            return nil
        }
    }
}

enum PreviewWikiLinkError: LocalizedError, Equatable {
    case unsaved
    case missing(String)
    case ambiguous(String, [String])
    case folderAccess

    var errorDescription: String? {
        switch self {
        case .unsaved:
            String(localized: "Wikiリンクを開くには、先にリンク元の書類を保存してください。")
        case let .missing(target):
            String(localized: "「\(target)」に一致するノートが見つかりません。")
        case let .ambiguous(target, paths):
            String(localized: "「\(target)」に一致するノートが複数あります。リンク先を相対パスで指定してください。") + "\n" + paths.joined(separator: "\n")
        case .folderAccess:
            String(localized: "ノートを読み込めません。「フォルダを開く…」でリンク元のフォルダを選択してください。")
        }
    }
}

enum PreviewWikiLinkDestination {
    /// Called on activation. Recheck the indexed file because it may have been removed or replaced.
    static func resolve(_ target: String, from source: URL?, workspaceIndex: WorkspaceDocumentIndex?,
                        root: URL?) throws -> MarkdownDocumentLink {
        guard let source else { throw PreviewWikiLinkError.unsaved }
        let directory = source.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        let index = try withFileAccess(to: target) {
            try workspaceIndex ?? WorkspaceDocumentIndex(siblingsOf: source, target: target)
        }
        switch index.resolveWikiLink(target, from: source) {
        case .missing:
            throw PreviewWikiLinkError.missing(target)
        case let .ambiguous(urls):
            let paths = urls.map { WorkspaceWikiLinks.relativePath(from: directory, to: $0) }.sorted()
            throw PreviewWikiLinkError.ambiguous(target, paths)
        case let .resolved(url):
            let scope = (root ?? directory).resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let destination = url.resolvingSymlinksInPath().standardizedFileURL
            guard destination.path == url.path, destination.pathComponents.starts(with: scope) else {
                throw PreviewWikiLinkError.missing(target)
            }
            let values = try withFileAccess(to: target) {
                // Directory enumeration can cache resource values on the original URL.
                try URL(fileURLWithPath: destination.path).resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
            }
            guard values.isRegularFile == true else { throw PreviewWikiLinkError.missing(target) }
            guard values.isReadable == true else { throw PreviewWikiLinkError.folderAccess }
            return MarkdownDocumentLink(fileURL: destination)
        }
    }

    private static func withFileAccess<T>(to target: String, _ read: () throws -> T) throws -> T {
        do { return try read() }
        catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            throw PreviewWikiLinkError.missing(target)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw PreviewWikiLinkError.folderAccess
        }
    }
}

@MainActor
final class DocumentLinkNavigation: ObservableObject {
    static let shared = DocumentLinkNavigation()

    struct Pending: Equatable {
        let fileURL: URL
        let fragment: String
    }

    struct PendingPosition: Equatable {
        let fileURL: URL
        let range: NSRange
    }

    struct PendingExternalLocation: Equatable {
        let location: ExternalEditorLocation
        let id = UUID()
    }

    @Published private(set) var pending: Pending?
    @Published private(set) var pendingPosition: PendingPosition?
    @Published private(set) var pendingExternalLocations: [URL: PendingExternalLocation] = [:]
    @Published private(set) var pendingTaskToggle: WorkspaceTaskItem?
    @Published private(set) var pendingReadOnlyOpens: [URL: UUID] = [:]

    @discardableResult
    func requestReadOnlyOpen(for fileURL: URL) -> UUID {
        let id = UUID()
        pendingReadOnlyOpens[fileURL.resolvingSymlinksInPath().standardizedFileURL] = id
        return id
    }

    func hasPendingReadOnlyOpen(for fileURL: URL) -> Bool {
        pendingReadOnlyOpens[fileURL.resolvingSymlinksInPath().standardizedFileURL] != nil
    }

    func finishReadOnlyOpen(for fileURL: URL) {
        pendingReadOnlyOpens.removeValue(forKey: fileURL.resolvingSymlinksInPath().standardizedFileURL)
    }

    func cancelReadOnlyOpen(for fileURL: URL, id: UUID) {
        let key = fileURL.resolvingSymlinksInPath().standardizedFileURL
        guard pendingReadOnlyOpens[key] == id else { return }
        pendingReadOnlyOpens.removeValue(forKey: key)
    }

    func requestTaskToggle(_ task: WorkspaceTaskItem) {
        pendingTaskToggle = task
    }

    func takeTaskToggle(for fileURL: URL) -> WorkspaceTaskItem? {
        guard pendingTaskToggle?.sourceURL.resolvingSymlinksInPath().standardizedFileURL ==
            fileURL.resolvingSymlinksInPath().standardizedFileURL else { return nil }
        let task = pendingTaskToggle
        pendingTaskToggle = nil
        return task
    }

    func cancelTaskToggle(for fileURL: URL) {
        if pendingTaskToggle?.sourceURL.resolvingSymlinksInPath().standardizedFileURL ==
            fileURL.resolvingSymlinksInPath().standardizedFileURL {
            pendingTaskToggle = nil
        }
    }

    @discardableResult
    func requestExternalLocation(_ location: ExternalEditorLocation, in fileURL: URL) -> UUID {
        let pending = PendingExternalLocation(location: location)
        pendingExternalLocations[fileURL.resolvingSymlinksInPath().standardizedFileURL] = pending
        return pending.id
    }

    func takeExternalLocation(for fileURL: URL) -> ExternalEditorLocation? {
        pendingExternalLocations.removeValue(forKey: fileURL.resolvingSymlinksInPath().standardizedFileURL)?.location
    }

    func cancelExternalLocation(for fileURL: URL, id: UUID) {
        let key = fileURL.resolvingSymlinksInPath().standardizedFileURL
        guard pendingExternalLocations[key]?.id == id else { return }
        pendingExternalLocations.removeValue(forKey: key)
    }

    /// Whether the window about to show `fileURL` will switch to the editor as soon as it appears,
    /// for a line from mktown-open or a position from search, backlinks, tasks or bookmarks.
    func hasPendingEditorPosition(for fileURL: URL) -> Bool {
        let key = fileURL.resolvingSymlinksInPath().standardizedFileURL
        return pendingExternalLocations[key] != nil || pendingPosition?.fileURL == key
    }

    func requestPosition(in fileURL: URL, range: NSRange) {
        pendingPosition = PendingPosition(fileURL: fileURL.resolvingSymlinksInPath().standardizedFileURL,
                                          range: range)
    }

    func takePosition(for fileURL: URL) -> NSRange? {
        guard pendingPosition?.fileURL == fileURL.resolvingSymlinksInPath().standardizedFileURL else {
            return nil
        }
        let range = pendingPosition?.range
        pendingPosition = nil
        return range
    }

    func cancelPosition(for fileURL: URL) {
        if pendingPosition?.fileURL == fileURL.resolvingSymlinksInPath().standardizedFileURL {
            pendingPosition = nil
        }
    }

    func request(_ link: MarkdownDocumentLink) {
        guard let fragment = link.fragment else { return }
        pending = Pending(fileURL: link.fileURL, fragment: fragment)
    }

    func take(for fileURL: URL) -> String? {
        guard pending?.fileURL == fileURL else { return nil }
        let fragment = pending?.fragment
        pending = nil
        return fragment
    }

    func cancel(for fileURL: URL) {
        if pending?.fileURL == fileURL { pending = nil }
    }
}
