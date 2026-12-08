import Combine
import Foundation

/// 最近開いたフォルダと、フォルダごとに最後に選んでいた書類を保存する。
/// ブックマークはMacごとのアクセス権なので、設定の書き出し・読み込みの対象にしない。
@MainActor
final class WorkspaceFolderLibrary: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        /// セキュリティスコープ付き（作れないときは通常）のブックマーク。
        var bookmark: Data
        /// 正規化したルートのパス。表示と照合に使い、ブックマークを解決できないときの代わりにもする。
        var path: String
        /// ルートからの相対パス。
        var lastDocument: String?
        var id: String { path }
    }

    static let maximumCount = 10
    static let storageKey = "workspaceRecentFolders"
    /// 単一フォルダ時代のブックマーク。以前の版が読むため、移行後も消さない。
    static let legacyBookmarkKey = "workspaceFolderBookmark"

    /// 新しく開いた順。
    @Published private(set) var entries: [Entry]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey) {
            entries = Self.decode(data)
        } else {
            // Write the key even when nothing was migrated so a removed entry is never
            // resurrected from the legacy bookmark. The legacy key itself stays: an older
            // version of the app still reads it.
            entries = Self.migratedLegacyEntries(defaults)
            save()
        }
    }

    /// フォルダを開いたときに呼ぶ。ブックマークを作り直して先頭に移し、最後の書類は引き継ぐ。
    /// ブックマークを作れないときは何も変えずにエラーを投げる。
    func record(_ root: URL) throws {
        // Bookmark the URL as given: it may carry the access granted by the open panel.
        let bookmark = try WorkspaceStore.bookmarkData(for: root)
        let path = Self.normalized(root).path
        let lastDocument = entries.first { $0.path == path }?.lastDocument
        var updated = entries.filter { $0.path != path }
        updated.insert(Entry(bookmark: bookmark, path: path, lastDocument: lastDocument), at: 0)
        entries = Array(updated.prefix(Self.maximumCount))
        save()
    }

    /// 開くフォルダを求める。意味は `WorkspaceStore.restoreBookmark(_:)` と同じ。
    /// - 解決でき、古くない: そのまま使う。
    /// - 解決でき、古い（移動・名前変更）: 解決先を返す。フォルダがあれば、呼び出し側がアクセスを
    ///   始めた後に `refreshBookmark(for:resolvedURL:)` を呼ぶ。
    /// - 解決できない（削除・取り外し）: 記録されたパスを返す。ブックマークは書き換えない。
    ///   作り直すとセキュリティスコープ付きの情報を失い、ディスクが戻ったときに開けなくなる。
    func resolve(_ entry: Entry) -> (url: URL, isStale: Bool) {
        WorkspaceStore.restoreBookmark(entry.bookmark)
            ?? (URL(fileURLWithPath: entry.path, isDirectory: true), false)
    }

    /// 古いブックマークを、存在する解決先のフォルダから作り直す。移動先のパスに付け替え、
    /// 最後の書類は引き継ぐ。移動先がすでに一覧にあれば1件にまとめる。
    func refreshBookmark(for entry: Entry, resolvedURL: URL) throws {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let bookmark = try WorkspaceStore.bookmarkData(for: resolvedURL)
        let path = Self.normalized(resolvedURL).path
        var updated = entries
        updated[index] = Entry(bookmark: bookmark, path: path,
                               lastDocument: entries[index].lastDocument)
        updated = updated.enumerated().filter { $0.offset == index || $0.element.path != path }.map(\.element)
        entries = updated
        save()
    }

    /// ルートの中の書類だけを相対パスで記録する。`nil` やルートの外の書類は記録を消す。
    func setLastDocument(_ documentURL: URL?, for root: URL) {
        let root = Self.normalized(root)
        guard let index = entries.firstIndex(where: { $0.path == root.path }) else { return }
        let relative = documentURL.flatMap { Self.relativePath(of: $0, in: root) }
        guard entries[index].lastDocument != relative else { return }
        entries[index].lastDocument = relative
        save()
    }

    /// 最後に選んでいた書類。ファイルが無いとき、またはルートの外を指すときは `nil` を返し、
    /// 呼び出し側は一覧から書類を選ばせる。
    func lastDocumentURL(for root: URL) -> URL? {
        let root = Self.normalized(root)
        guard let relative = entries.first(where: { $0.path == root.path })?.lastDocument,
              !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return nil }
        let url = Self.normalized(root.appendingPathComponent(relative))
        // Symbolic links inside the root may still point outside it.
        guard Self.relativePath(of: url, in: root) != nil,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return nil
        }
        return url
    }

    func remove(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func removeAll() {
        entries = []
        save()
    }

    static func normalized(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func relativePath(of url: URL, in root: URL) -> String? {
        let parts = normalized(url).pathComponents
        let base = root.pathComponents
        guard parts.starts(with: base), parts.count > base.count else { return nil }
        return parts.dropFirst(base.count).joined(separator: "/")
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Skip entries this version cannot read instead of dropping the whole list.
    private static func decode(_ data: Data) -> [Entry] {
        struct LossyEntry: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
        }
        let decoded = (try? JSONDecoder().decode([LossyEntry].self, from: data)) ?? []
        return decoded.compactMap(\.entry)
    }

    private static func migratedLegacyEntries(_ defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: legacyBookmarkKey),
              let restored = WorkspaceStore.restoreBookmark(data) else { return [] }
        var bookmark = data
        // Same rule as `WorkspaceStore.init`: refresh a stale bookmark only while the folder exists,
        // and keep the original data for a folder that cannot be resolved.
        if restored.isStale, FileManager.default.fileExists(atPath: restored.url.path) {
            let accessing = restored.url.startAccessingSecurityScopedResource()
            defer { if accessing { restored.url.stopAccessingSecurityScopedResource() } }
            if let refreshed = try? WorkspaceStore.bookmarkData(for: restored.url) { bookmark = refreshed }
        }
        return [Entry(bookmark: bookmark, path: normalized(restored.url).path, lastDocument: nil)]
    }
}
