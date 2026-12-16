import Foundation

struct GitRevision: Equatable, Sendable, Identifiable {
    let hash: String
    let shortHash: String
    let subject: String
    var id: String { hash }
}

struct GitSnapshot: Sendable {
    let rootURL: URL
    let fileURL: URL
    let relativePath: String
    let status: String
    let diff: String
    let history: [GitRevision]
}

struct GitStatusEntry: Equatable, Sendable, Identifiable {
    let path: String
    let indexStatus: Character
    let worktreeStatus: Character
    var id: String { path }
    var isConflicted: Bool {
        indexStatus == "U" || worktreeStatus == "U" ||
            (indexStatus == "A" && worktreeStatus == "A") ||
            (indexStatus == "D" && worktreeStatus == "D")
    }
    var isStaged: Bool { indexStatus != " " && indexStatus != "?" && !isConflicted }
}

struct GitCommitStatus: Sendable {
    let rootURL: URL
    let entries: [GitStatusEntry]
    fileprivate let stagedChanges: Data
}

enum GitRepositoryError: LocalizedError {
    case invalidDocument
    case commandFailed(String)
    case timedOut
    case commitTimedOut
    case tooLarge
    case invalidSelection
    case staleIndex
    case unresolvedConflict

    var errorDescription: String? {
        switch self {
        case .invalidDocument: String(localized: "Git管理下の保存済み文書を選んでください。")
        case let .commandFailed(message): message
        case .timedOut: String(localized: "Gitの読み取りが時間切れになりました。")
        case .commitTimedOut: String(localized: "コミットが時間切れになりました。再試行する前に履歴を確認してください。")
        case .tooLarge: String(localized: "Gitの読み取り結果が大きすぎます。")
        case .invalidSelection: String(localized: "変更ファイルの選択を確認してください。")
        case .staleIndex: String(localized: "ステージ済みの内容が変わりました。変更一覧と差分を再確認してください。")
        case .unresolvedConflict: String(localized: "競合記号を解消し、保存してからステージしてください。")
        }
    }
}

enum GitRepository {
    private static func location(for documentURL: URL) throws -> (URL, URL, String) {
        guard documentURL.isFileURL else { throw GitRepositoryError.invalidDocument }
        let fileURL = documentURL.standardizedFileURL
        let folder = fileURL.deletingLastPathComponent()
        // Git reports the top level with symbolic links resolved, so the document's place in
        // the repository comes from Git's own prefix instead of comparing the two paths.
        let location = try run(in: folder, arguments: ["rev-parse", "--show-toplevel", "--show-prefix"])
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard location.count >= 2, !location[0].isEmpty, !fileURL.lastPathComponent.isEmpty
        else { throw GitRepositoryError.invalidDocument }
        let root = URL(fileURLWithPath: location[0], isDirectory: true).standardizedFileURL
        let relativePath = location[1] + fileURL.lastPathComponent
        return (root, fileURL, relativePath)
    }

    static func commitStatus(for documentURL: URL) throws -> GitCommitStatus {
        let (root, _, _) = try location(for: documentURL)
        // Don't pair an old file list with a newer index if another client stages during refresh.
        let changes = try stagedChanges(in: root)
        let entries = try statusEntries(in: root)
        guard try stagedChanges(in: root) == changes else { throw GitRepositoryError.staleIndex }
        return GitCommitStatus(rootURL: root, entries: entries, stagedChanges: changes)
    }

    // Compare paths, modes and full object IDs on both sides without loading any patch text.
    private static func stagedChanges(in root: URL, runsHooks: Bool = true) throws -> Data {
        try runData(in: root, arguments: hookOptions(runsHooks) + [
            "diff", "--cached", "--raw", "-z", "--no-abbrev", "--no-renames", "--no-ext-diff",
            "--ignore-submodules=none"
        ])
    }

    static func load(for documentURL: URL) throws -> GitSnapshot {
        let (root, fileURL, relativePath) = try location(for: documentURL)
        let status = try run(in: root, arguments: ["status", "--short", "--untracked-files=normal"])
        let hasHead = (try? run(in: root, arguments: ["rev-parse", "--verify", "HEAD"])) != nil
        let diff = hasHead ? try run(in: root,
            arguments: ["diff", "--no-ext-diff", "HEAD"], paths: [relativePath]) : ""
        let historyText = hasHead ? try run(in: root, arguments: [
            "log", "-n", "40", "--format=%H%x1f%h%x1f%s"
        ], paths: [relativePath]) : ""
        let history = historyText.split(separator: "\n").compactMap { line -> GitRevision? in
            let parts = line.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return GitRevision(hash: String(parts[0]), shortHash: String(parts[1]),
                               subject: String(parts[2]))
        }
        return GitSnapshot(rootURL: root, fileURL: fileURL, relativePath: relativePath,
                           status: status, diff: diff, history: history)
    }

    static func content(of revision: GitRevision, in snapshot: GitSnapshot) throws -> String {
        guard revision.hash.range(of: #"^[0-9a-f]{40,64}$"#, options: .regularExpression) != nil,
              snapshot.history.contains(revision) else { throw GitRepositoryError.invalidDocument }
        return try run(in: snapshot.rootURL,
                       arguments: ["show", "--no-ext-diff", "\(revision.hash):\(snapshot.relativePath)"],
                       decodeOutput: { try MarkdownDocument.decode($0) })
    }

    static func statusEntries(in root: URL, runsHooks: Bool = true) throws -> [GitStatusEntry] {
        let output = try run(in: root,
            arguments: hookOptions(runsHooks) + ["status", "--porcelain=v1", "-z", "--untracked-files=normal"])
        return parseStatus(output)
    }

    static func parseStatus(_ output: String) -> [GitStatusEntry] {
        let records = output.split(separator: "\0", omittingEmptySubsequences: true)
        var entries: [GitStatusEntry] = []
        var index = 0
        while index < records.count {
            let record = String(records[index])
            guard record.utf8.count >= 4 else { index += 1; continue }
            let flags = Array(record.prefix(2))
            let path = String(record.dropFirst(3))
            entries.append(GitStatusEntry(path: path, indexStatus: flags[0], worktreeStatus: flags[1]))
            index += 1
            if flags.contains("R") || flags.contains("C") { index += 1 }
        }
        return entries
    }

    // A lazy preview must still belong to the file list that the sheet is showing.
    static func diff(for path: String, reviewing status: GitCommitStatus, staged: Bool) throws -> String {
        let root = status.rootURL
        guard staged else { return try diff(for: path, in: root, staged: false) }
        guard try stagedChanges(in: root) == status.stagedChanges else { throw GitRepositoryError.staleIndex }
        let patch = try diff(for: path, in: root, staged: true)
        guard try stagedChanges(in: root) == status.stagedChanges else { throw GitRepositoryError.staleIndex }
        return patch
    }

    static func diff(for path: String, in root: URL, staged: Bool) throws -> String {
        try validate([path], in: root)
        let arguments = staged
            ? ["diff", "--cached", "--no-ext-diff"]
            : ["diff", "--no-ext-diff"]
        return try run(in: root, arguments: arguments, paths: [path])
    }

    static func stage(_ paths: [String], in root: URL) throws {
        try validate(paths, in: root)
        let conflicts = Set(try statusEntries(in: root).filter(\.isConflicted).map(\.path))
        guard paths.allSatisfy({ !conflicts.contains($0) }) else {
            throw GitRepositoryError.unresolvedConflict
        }
        _ = try run(in: root, arguments: ["add"], paths: paths)
    }

    static func unstage(_ paths: [String], in root: URL) throws {
        try validate(paths, in: root)
        let hasHead = (try? run(in: root, arguments: ["rev-parse", "--verify", "HEAD"])) != nil
        let arguments = hasHead ? ["reset", "-q", "HEAD"]
            : ["rm", "--cached"]
        _ = try run(in: root, arguments: arguments, paths: paths)
    }

    static func stageResolvedConflict(_ path: String, in root: URL) throws {
        try validate([path], in: root)
        guard try statusEntries(in: root).contains(where: {
            $0.path == path && $0.isConflicted
        }) else { throw GitRepositoryError.invalidSelection }
        let url = root.appendingPathComponent(path).standardizedFileURL
        guard let data = try? Data(contentsOf: url),
              let source = try? MarkdownDocument.decode(data),
              !source.components(separatedBy: .newlines).contains(where: {
                  $0.hasPrefix("<<<<<<< ") || $0.hasPrefix("=======") || $0.hasPrefix(">>>>>>> ")
              }) else { throw GitRepositoryError.unresolvedConflict }
        _ = try run(in: root, arguments: ["add"], paths: [path])
    }

    private static func hookOptions(_ runsHooks: Bool) -> [String] {
        // --no-verify still runs prepare-commit-msg and post-commit.
        runsHooks ? [] : ["-c", "core.hooksPath=/dev/null"]
    }

    static func commit(message: String, reviewed: GitCommitStatus, runsHooks: Bool = true) throws {
        let root = reviewed.rootURL
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = try statusEntries(in: root, runsHooks: runsHooks)
        guard try stagedChanges(in: root, runsHooks: runsHooks) == reviewed.stagedChanges,
              !entries.contains(where: \.isConflicted) else {
            throw GitRepositoryError.staleIndex
        }
        guard !trimmed.isEmpty, trimmed.count <= 2_000,
              entries.contains(where: \.isStaged) else {
            throw GitRepositoryError.invalidSelection
        }
        do {
            _ = try run(in: root, arguments: hookOptions(runsHooks) + ["commit", "-m", trimmed],
                        timeout: commitTimeout)
        } catch GitRepositoryError.timedOut {
            throw GitRepositoryError.commitTimedOut
        }
    }

    /// Hooks such as linters can take far longer than a read.
    static let commitTimeout: TimeInterval = 120

    private static func validate(_ paths: [String], in root: URL) throws {
        guard !paths.isEmpty else { throw GitRepositoryError.invalidSelection }
        let available = Set(try statusEntries(in: root).map(\.path))
        guard paths.allSatisfy({ available.contains($0) && !$0.isEmpty &&
            !$0.hasPrefix("/") && !$0.components(separatedBy: "/").contains("..") }) else {
            throw GitRepositoryError.invalidSelection
        }
    }

    /// Apps opened from Finder get only the system PATH, so hooks that call Homebrew tools
    /// such as npx or pre-commit would not find them.
    static func environment(_ base: [String: String]) -> [String: String] {
        var environment = base
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let current = (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"].filter { !current.contains($0) }
        environment["PATH"] = (current + extra).joined(separator: ":")
        return environment
    }

    // The separator ends option parsing, but Git still expands patterns such as note[1].md.
    private static func run(in folder: URL, arguments: [String], paths: [String]) throws -> String {
        try run(in: folder, arguments: ["--literal-pathspecs"] + arguments + ["--"] + paths)
    }

    private static func run(in folder: URL, arguments: [String], timeout: TimeInterval = 8,
                            decodeOutput: (Data) throws -> String = { String(decoding: $0, as: UTF8.self) }) throws -> String {
        try decodeOutput(runData(in: folder, arguments: arguments, timeout: timeout))
    }

    private static func runData(in folder: URL, arguments: [String], timeout: TimeInterval = 8) throws -> Data {
        let temporary = FileManager.default.temporaryDirectory
        let outputURL = temporary.appendingPathComponent("mktown-git-\(UUID().uuidString).out")
        let errorURL = temporary.appendingPathComponent("mktown-git-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        let output = try FileHandle(forWritingTo: outputURL)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? output.close(); try? errors.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path, "-c", "core.pager=cat", "-c", "core.quotepath=false"] + arguments
        process.environment = environment(ProcessInfo.processInfo.environment)
        // A hook that reads standard input must see its end instead of waiting until the time limit.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw GitRepositoryError.timedOut
        }
        try output.synchronize()
        try errors.synchronize()
        guard process.terminationStatus == 0 else {
            // Hooks and progress can write a lot to standard error; the end holds the failure.
            let reader = try FileHandle(forReadingFrom: errorURL)
            defer { try? reader.close() }
            let size = try reader.seekToEnd()
            try reader.seek(toOffset: size - min(size, 20_000))
            let errorData = try reader.read(upToCount: 20_000) ?? Data()
            let message = String(decoding: errorData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitRepositoryError.commandFailed(message.isEmpty
                ? String(localized: "Gitの読み取りに失敗しました。") : message)
        }
        let limit = 4_000_000
        guard try output.seekToEnd() <= UInt64(limit) else { throw GitRepositoryError.tooLarge }
        let reader = try FileHandle(forReadingFrom: outputURL)
        defer { try? reader.close() }
        let data = try reader.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw GitRepositoryError.tooLarge }
        return data
    }
}
