import Foundation

struct CloudFileStatus: Equatable, Sendable {
    let isUbiquitous: Bool
    let downloadStatus: URLUbiquitousItemDownloadingStatus?
    let isDownloading: Bool
    let hasUnresolvedConflicts: Bool
    let modificationDate: Date?

    var needsDownload: Bool { isUbiquitous && downloadStatus == .notDownloaded }

    static func read(at url: URL) throws -> Self {
        let values = try url.resourceValues(forKeys: [
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey, .ubiquitousItemHasUnresolvedConflictsKey,
            .contentModificationDateKey
        ])
        return Self(isUbiquitous: values.isUbiquitousItem ?? false,
                    downloadStatus: values.ubiquitousItemDownloadingStatus,
                    isDownloading: values.ubiquitousItemIsDownloading ?? false,
                    hasUnresolvedConflicts: values.ubiquitousItemHasUnresolvedConflicts ?? false,
                    modificationDate: values.contentModificationDate)
    }
}

enum CloudFileError: LocalizedError {
    case unsupportedDownload
    case contentsUnavailable
    case noConflicts
    case conflictsChanged
    case saveNotFinished
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unsupportedDownload: String(localized: "このファイルはiCloudのダウンロード対象ではありません。")
        case .contentsUnavailable: String(localized: "ファイルの内容を読み取れません。")
        case .noConflicts: String(localized: "解消する競合版はありません。")
        case .conflictsChanged: String(localized: "競合版が変わったため、解消を中止しました。最新の状態を確認してください。")
        case .saveNotFinished: String(localized: "選択版がディスクに保存されるまで待ってから確定してください。")
        case .tooLarge: String(localized: "比較できるファイルサイズは4MBまでです。")
        }
    }
}

protocol CloudConflictVersion: AnyObject {
    var persistentIdentifier: any NSCoding { get }
    var isResolved: Bool { get set }
    func remove() throws
}

extension NSFileVersion: CloudConflictVersion {}

// Only private copies of the Foundation identifiers cross to the writer, never the mutable versions.
struct CloudConflictSnapshot: Equatable, @unchecked Sendable {
    private let identifiers: Set<NSObject>

    init(_ versions: [any CloudConflictVersion]) throws {
        var ids = Set<NSObject>()
        for version in versions {
            guard let identifier = version.persistentIdentifier as? NSCopying,
                  let id = identifier.copy(with: nil) as? NSObject, ids.insert(id).inserted else {
                throw CloudFileError.conflictsChanged
            }
        }
        identifiers = ids
    }
}

enum CloudFileVersions {
    static func requestDownload(at url: URL) throws {
        guard try CloudFileStatus.read(at: url).isUbiquitous else {
            throw CloudFileError.unsupportedDownload
        }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    static func unresolved(at url: URL) -> [NSFileVersion] {
        NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
    }

    static func readCurrent(at url: URL) throws -> String {
        try coordinatedText(at: url)
    }

    static func read(_ version: NSFileVersion) throws -> String {
        guard version.hasLocalContents else { throw CloudFileError.contentsUnavailable }
        return try coordinatedText(at: version.url)
    }

    static func resolve(at url: URL, compared: CloudConflictSnapshot, selectedText: String,
                        unresolved: (URL) -> [any CloudConflictVersion] = { unresolved(at: $0) }) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinateError: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: url, options: [], error: &coordinateError) { coordinatedURL in
            result = Result {
                let versions = unresolved(coordinatedURL)
                guard try CloudConflictSnapshot(versions) == compared else {
                    throw CloudFileError.conflictsChanged
                }
                guard !versions.isEmpty else { throw CloudFileError.noConflicts }
                guard try MarkdownTextFormat.identicalText(readText(at: coordinatedURL), selectedText) else {
                    throw CloudFileError.saveNotFinished
                }
                for version in versions {
                    version.isResolved = true
                    try version.remove()
                }
            }
        }
        if let coordinateError { throw coordinateError }
        guard let result else { throw CloudFileError.contentsUnavailable }
        try result.get()
    }

    private static func coordinatedText(at url: URL) throws -> String {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinateError: NSError?
        var result: Result<String, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinateError) { coordinatedURL in
            result = Result { try readText(at: coordinatedURL) }
        }
        if let coordinateError { throw coordinateError }
        guard let result else { throw CloudFileError.contentsUnavailable }
        return try result.get()
    }

    private static func readText(at coordinatedURL: URL) throws -> String {
        let data = try Data(contentsOf: coordinatedURL)
        guard data.count <= 4_000_000 else { throw CloudFileError.tooLarge }
        guard let text = try? MarkdownDocument.decode(data) else {
            throw CloudFileError.contentsUnavailable
        }
        return text
    }
}
