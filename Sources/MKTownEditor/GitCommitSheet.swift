import SwiftUI

struct GitCommitSheet: View {
    @Environment(\.dismiss) private var dismiss
    let fileURL: URL
    let openFile: (URL) -> Void
    @State private var status: GitCommitStatus?
    private var rootURL: URL? { status?.rootURL }
    private var entries: [GitStatusEntry] { status?.entries ?? [] }
    @State private var selected: Set<String> = []
    @State private var selectedPath: String?
    @State private var stagedPreview = false
    @State private var diff = ""
    @State private var diffError: String?
    @State private var diffTask: Task<Void, Never>?
    @State private var message = ""
    @State private var error: String?
    @State private var busy = false
    @AppStorage("gitCommitRunsHooks") private var runsHooks = true

    private var conflicts: [GitStatusEntry] { entries.filter(\.isConflicted) }
    private var changes: [GitStatusEntry] { entries.filter { !$0.isConflicted } }
    private var staged: [GitStatusEntry] { changes.filter(\.isStaged) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Gitのステージとコミット").font(.title2)
                Spacer()
                Button("更新", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .disabled(busy)
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("アプリは保存済みファイルをローカルで操作します。Gitフックは外部と通信する場合があります。")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if busy { ProgressView() }
            if let rootURL {
                Text(rootURL.path).font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("変更ファイル").font(.headline)
                        // The selected file's diff is shown on the right, so the arrow keys browse them (#60).
                        List(changes, selection: Binding(get: { selectedPath }, set: { path in
                            guard let path, path != selectedPath else { return }
                            selectedPath = path
                            reloadDiff()
                        })) { entry in
                            HStack {
                                Toggle("", isOn: Binding(
                                    get: { selected.contains(entry.path) },
                                    set: { if $0 { selected.insert(entry.path) }
                                           else { selected.remove(entry.path) } }
                                ))
                                .labelsHidden()
                                .accessibilityLabel("\(entry.path)をステージ対象にする")
                                Text(entry.path)
                                Spacer()
                                if entry.isStaged {
                                    Text("ステージ済み").font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        HStack {
                            Button("選択をステージ") { Task { await stageSelected() } }
                                .disabled(selected.isEmpty || busy)
                            Button("選択を戻す") { Task { await unstageSelected() } }
                                .disabled(selected.isEmpty || busy)
                        }
                        if !conflicts.isEmpty {
                            Divider()
                            Text("競合ファイル").font(.headline)
                            Text("編集して保存した後、別の操作で解消済みとしてステージします。")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(conflicts) { entry in
                                HStack {
                                    Text(entry.path).lineLimit(1)
                                    Spacer()
                                    Button("編集") {
                                        openFile(rootURL.appendingPathComponent(entry.path))
                                    }
                                    Button("解消済みとしてステージ") {
                                        Task { await stageResolved(entry.path) }
                                    }
                                    .disabled(busy)
                                }
                            }
                        }
                    }
                    .frame(width: 350)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(selectedPath ?? "差分を選択").font(.headline).lineLimit(1)
                            Spacer()
                            Toggle("ステージ済みの差分", isOn: $stagedPreview)
                                .toggleStyle(.checkbox)
                                .onChange(of: stagedPreview) { _, _ in
                                    reloadDiff()
                                }
                        }
                        GitDiffView(diff: diff,
                                    placeholder: diffError ?? String(localized: "差分なし（未追跡ファイルはステージ後に表示）"))
                            .background(Color.secondary.opacity(0.05))
                    }
                }
                Text("ステージ済み \(staged.count) 件")
                    .font(.headline)
                Text("ステージ済みの変更がすべてコミットされます。")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("コミットメッセージ", text: $message)
                    .textFieldStyle(.roundedBorder)
                Toggle("コミット時にGitフックを実行する", isOn: $runsHooks)
                    .toggleStyle(.checkbox)
                    .help("オフにすると、メッセージの編集やコミット後の処理を含め、コミット時のすべてのGitフックを省略します。")
                Button("ステージ済みの変更をコミット") {
                    Task { await commit() }
                }
                .disabled(!Self.canCommit(entries: entries, message: message) || busy)
            }
        }
        .padding(20)
        .frame(minWidth: 980, minHeight: 620)
        .task { await refresh() }
        .onDisappear { diffTask?.cancel() }
    }

    /// The commit records the whole index, so the staged list itself is what gets committed.
    static func canCommit(entries: [GitStatusEntry], message: String) -> Bool {
        entries.contains(where: \.isStaged) && !entries.contains(where: \.isConflicted) &&
            !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func refresh(notice: String? = nil) async {
        busy = true
        defer { busy = false }
        do {
            let url = fileURL
            let loaded = try await Task.detached(priority: .userInitiated) {
                try GitRepository.commitStatus(for: url)
            }.value
            status = loaded
            selected.formIntersection(Set(entries.map(\.path)))
            if let selectedPath, !entries.contains(where: { $0.path == selectedPath }) {
                self.selectedPath = nil
            }
            error = notice
            // The selected file may have changed on disk, so its diff is read again.
            reloadDiff()
        } catch {
            status = nil
            reloadDiff()
            self.error = error.localizedDescription
        }
    }

    /// Loads the selected file's diff. A newer request cancels this one, so holding an arrow
    /// key does not start one git process per row, and only the selected file's result is shown.
    private func reloadDiff() {
        diffTask?.cancel()
        diff = ""
        diffError = nil
        guard let path = selectedPath else { return }
        diffTask = Task { await loadDiff(path: path) }
    }

    private func loadDiff(path: String) async {
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard let status else { return }
        let staged = stagedPreview
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try GitRepository.diff(for: path, reviewing: status, staged: staged)
            }.value
            guard !Task.isCancelled, selectedPath == path else { return }
            diff = result
        } catch {
            guard !Task.isCancelled, selectedPath == path else { return }
            diffError = error.localizedDescription
        }
    }

    private func stageSelected() async {
        guard let rootURL else { return }
        let paths = Array(selected)
        await mutate {
            try GitRepository.stage(paths, in: rootURL)
        }
    }

    private func unstageSelected() async {
        guard let rootURL else { return }
        let paths = Array(selected)
        await mutate {
            try GitRepository.unstage(paths, in: rootURL)
        }
    }

    private func stageResolved(_ path: String) async {
        guard let rootURL else { return }
        await mutate {
            try GitRepository.stageResolvedConflict(path, in: rootURL)
        }
    }

    private func commit() async {
        guard let status else { return }
        let value = message
        let hooks = runsHooks
        let committed = await mutate(showHookHint: hooks) {
            try GitRepository.commit(message: value, reviewed: status, runsHooks: hooks)
        }
        if committed { message = "" }
    }

    @discardableResult
    private func mutate(showHookHint: Bool = false, _ operation: @escaping @Sendable () throws -> Void) async -> Bool {
        busy = true
        do {
            try await Task.detached(priority: .userInitiated, operation: operation).value
            busy = false
            selected.removeAll()
            await refresh()
            return true
        } catch GitRepositoryError.staleIndex {
            stagedPreview = true
            await refresh(notice: GitRepositoryError.staleIndex.localizedDescription)
            return false
        } catch {
            busy = false
            self.error = error.localizedDescription
            if showHookHint {
                self.error = error.localizedDescription + "\n" + String(localized: "フックが原因の場合は、「コミット時にGitフックを実行する」をオフにすると、コミット時のすべてのフックを省略できます。")
            }
            return false
        }
    }
}
