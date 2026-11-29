import Foundation

struct MarkdownDocumentLink: Equatable {
    let fileURL: URL
    let fragment: String?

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
