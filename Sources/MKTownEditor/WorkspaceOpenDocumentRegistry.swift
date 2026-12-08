import Foundation

private struct WorkspaceOpenBuffer {
    let document: () -> MarkdownDocument
    let isReadOnly: () -> Bool
    let updateText: (String) -> Void
}

extension MarkdownDocument {
    func matchesWorkspaceSnapshot(_ other: Self) -> Bool {
        guard pendingEncodingData == other.pendingEncodingData, encoding == other.encoding, format == other.format,
              text.utf8.elementsEqual(other.text.utf8) else { return false }
        // For the same decoded text, UTF-16 BOMs and CP932 extension bytes can still differ.
        return encoding == .utf8 || (try? encodedData()) == (try? other.encodedData())
    }
}

enum WorkspaceOpenBufferError: LocalizedError {
    case conflictingWindows(URL)
    case readOnly(URL)

    var errorDescription: String? {
        switch self {
        case let .conflictingWindows(url):
            String(localized: "複数ウインドウの書類内容が一致しません: \(url.lastPathComponent)")
        case let .readOnly(url):
            String(localized: "読み取り専用の書類にあるリンクを更新できません: \(url.lastPathComponent)")
        }
    }
}

/// Per-document revisions of open, possibly unsaved buffers. Kept out of `WorkspaceStore`'s
/// published state because it changes on every keystroke: only views that read open-buffer
/// contents (embedded documents) observe it, so typing does not re-evaluate every window that
/// observes the workspace.
@MainActor
final class WorkspaceContentRevisions: ObservableObject {
    @Published private(set) var values: [URL: Int] = [:]

    /// A fixed instance for previews without a workspace; it never changes.
    static let empty = WorkspaceContentRevisions()

    func bump(_ key: URL) { values[key, default: 0] &+= 1 }
}

/// 開いている書類、未保存のバッファー、読み取り専用の状態、操作中のロックの登録簿。
/// フォルダごとの `WorkspaceStore` で共有し、単独のウインドウ・フォルダ・親子のフォルダの
/// どこから開いた同じファイルも、1つの編集状態として扱う。
@MainActor
final class WorkspaceOpenDocumentRegistry: ObservableObject {
    /// Observed only by embedded document views; see `WorkspaceContentRevisions`.
    let contentRevisions = WorkspaceContentRevisions()
    var openBufferRevisions: [URL: Int] { contentRevisions.values }
    @Published private(set) var lockedDocumentPaths: Set<String> = []

    private var openDocuments: [URL: Int] = [:]
    private var openBuffers: [URL: [UUID: WorkspaceOpenBuffer]] = [:]
    private var openBufferKeys: [URL: URL] = [:]
    private var documentLocks: [UUID: Set<String>] = [:]

    var openDocumentURLs: [URL] { Array(openDocuments.keys) }

    func openBufferDidChange(for url: URL) {
        // Registration resolves aliases once; typing must not perform filesystem I/O.
        guard let key = openBufferKeys[url.standardizedFileURL] else { return }
        contentRevisions.bump(key)
    }

    func registerOpenBuffer(id: UUID, url: URL, document: @escaping () -> MarkdownDocument,
                            isReadOnly: @escaping () -> Bool = { false },
                            updateText: @escaping (String) -> Void) {
        let key = url.resolvingSymlinksInPath().standardizedFileURL
        openBufferKeys[url.standardizedFileURL] = key
        openBuffers[key, default: [:]][id] = WorkspaceOpenBuffer(
            document: document, isReadOnly: isReadOnly, updateText: updateText)
        openBufferDidChange(for: url)
    }

    func unregisterOpenBuffer(id: UUID, url: URL) {
        let key = openBufferKeys[url.standardizedFileURL] ?? url.resolvingSymlinksInPath().standardizedFileURL
        guard openBuffers[key]?.removeValue(forKey: id) != nil else { return }
        openBufferDidChange(for: url)
        if openBuffers[key]?.isEmpty == true {
            openBuffers.removeValue(forKey: key)
            openBufferKeys = openBufferKeys.filter { $0.value != key }
        }
    }

    func openBufferSnapshots(under root: URL? = nil, including requested: Set<URL>? = nil) throws -> [URL: Data] {
        // Consumers that only read the editor text must see unsaved characters, even when
        // the on-disk encoding cannot represent them. The BOM overrides a legacy charset declaration.
        try openBufferDocuments(under: root, including: requested).mapValues {
            Data([0xEF, 0xBB, 0xBF]) + Data($0.text.utf8)
        }
    }

    func openBufferDocuments(under root: URL? = nil, including requested: Set<URL>? = nil) throws -> [URL: MarkdownDocument] {
        var result: [URL: MarkdownDocument] = [:]
        let rootPath = root?.resolvingSymlinksInPath().standardizedFileURL.path
        for (url, buffers) in openBuffers {
            guard requested?.contains(url) != false else { continue }
            if let rootPath {
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                guard url.path.hasPrefix(prefix) else { continue }
            }
            // Swift 6.4.2 crashes in Release IR generation for first?.document().
            // Unwrap the buffer before calling the closure that returns the document.
            var iterator = buffers.values.makeIterator()
            guard let firstBuffer = iterator.next() else { continue }
            let first = firstBuffer.document()
            guard first.pendingEncodingData == nil else { throw MarkdownEncodingError.cannotDecode }
            while let buffer = iterator.next() {
                let other = buffer.document()
                guard first.matchesWorkspaceSnapshot(other) else {
                    throw WorkspaceOpenBufferError.conflictingWindows(url)
                }
            }
            result[url] = first
        }
        return result
    }

    func validateOpenBuffers(in plan: WorkspaceMovePlan, allowAppliedData: Bool = false) throws {
        let rootPath = plan.rootURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let currentKeys = Set(openBuffers.keys.filter {
            $0.path.hasPrefix(rootPrefix)
        })
        guard currentKeys == Set(plan.inspectedOpenDocuments.keys) else {
            throw WorkspaceFileOperationError.workspaceChanged
        }
        for (url, expected) in plan.inspectedOpenDocuments {
            let updated = plan.changes.first { $0.oldURL == url && $0.linkCount > 0 }?.updatedData
            guard let buffers = openBuffers[url], !buffers.isEmpty else {
                throw WorkspaceFileOperationError.openDocumentChanged(url)
            }
            if updated != nil, buffers.values.contains(where: { $0.isReadOnly() }) {
                throw WorkspaceOpenBufferError.readOnly(url)
            }
            for buffer in buffers.values {
                let document = buffer.document()
                if expected.matchesWorkspaceSnapshot(document) { continue }
                guard allowAppliedData, let updated, document.encoding == expected.encoding,
                      (try? document.encodedData()) == updated else {
                    throw WorkspaceFileOperationError.openDocumentChanged(url)
                }
            }
        }
    }

    func applyOpenBufferChanges(in plan: WorkspaceMovePlan) throws {
        try validateOpenBuffers(in: plan, allowAppliedData: true)
        for change in plan.changes {
            guard let updated = change.updatedOpenText, change.linkCount > 0,
                  let buffers = openBuffers[change.oldURL] else { continue }
            for buffer in buffers.values {
                buffer.updateText(updated)
            }
        }
    }

    func lockOpenDocuments(in plan: WorkspaceMovePlan) -> UUID {
        let id = UUID()
        documentLocks[id] = Set(plan.inspectedOpenDocuments.keys.map(\.path))
        lockedDocumentPaths = documentLocks.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        return id
    }

    func unlockOpenDocuments(_ id: UUID) {
        documentLocks.removeValue(forKey: id)
        lockedDocumentPaths = documentLocks.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    func isDocumentLocked(_ url: URL?) -> Bool {
        guard !lockedDocumentPaths.isEmpty, let url else { return false }
        let key = openBufferKeys[url.standardizedFileURL] ?? url.resolvingSymlinksInPath().standardizedFileURL
        return lockedDocumentPaths.contains(key.path)
    }

    func isDocumentReadOnly(_ url: URL) -> Bool {
        let key = openBufferKeys[url.standardizedFileURL] ?? url.resolvingSymlinksInPath().standardizedFileURL
        guard let buffers = openBuffers[key] else { return false }
        return buffers.values.contains { $0.isReadOnly() }
    }

    func registerOpenDocument(_ url: URL) {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        openDocuments[url, default: 0] += 1
    }

    func unregisterOpenDocument(_ url: URL) {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        guard let count = openDocuments[url] else { return }
        if count <= 1 { openDocuments.removeValue(forKey: url) }
        else { openDocuments[url] = count - 1 }
    }
}
