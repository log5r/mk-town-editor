import SwiftUI

struct CloudFileStatusSheet: View {
    @Environment(\.dismiss) private var dismiss
    let fileURL: URL
    @Binding var source: String
    let canEdit: () -> Bool
    let useText: (String, String) -> Bool
    @State private var load = CloudFileLoad()
    @State private var comparisonData: CloudFileComparison?
    @State private var isResolving = false
    @State private var selectedText: MarkdownSourceText?
    @State private var selectedTitle = "ディスク版"
    @State private var adoptedText: MarkdownSourceText?
    @State private var error: String?

    private var status: CloudFileStatus? { comparisonData?.status }
    private var versions: [CloudFileComparison.Version] { comparisonData?.versions ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("同期状態と競合版").font(.title2)
                Spacer()
                Button("更新", systemImage: "arrow.clockwise") { refresh() }
                Button("閉じる") { load.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(fileURL.path).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let status {
                HStack {
                    Text(status.isUbiquitous ? "iCloud管理のファイル" : "ローカルまたはファイルプロバイダのファイル")
                    if status.needsDownload { Text("未ダウンロード").foregroundStyle(.orange) }
                    else if status.isDownloading { Text("ダウンロード中").foregroundStyle(.secondary) }
                    if status.hasUnresolvedConflicts || !versions.isEmpty {
                        Text("競合あり").foregroundStyle(.orange)
                    }
                }
                if let date = status.modificationDate {
                    Text("ディスク更新: \(date.formatted())")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if status.needsDownload {
                    Button("ダウンロードを開始") {
                        refresh(requestDownload: true)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let comparisonData, !comparisonData.status.needsDownload, comparisonData.diskText != MarkdownSourceText(source) {
                Text("ディスクの内容が編集中の文書と異なります")
                    .foregroundStyle(.orange)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    Text("比較する版").font(.headline)
                    Button("ディスク版") {
                        load.cancel()
                        error = nil
                        selectedText = comparisonData?.diskText
                        selectedTitle = "ディスク版"
                        adoptedText = nil
                    }
                    .disabled(comparisonData == nil)
                    ForEach(Array(versions.enumerated()), id: \.offset) { index, version in
                        Button("競合版 \(index + 1) · \(version.modificationDate?.formatted() ?? "日時不明")") {
                            adoptedText = nil
                            selectedText = nil
                            selectedTitle = "競合版 \(index + 1)"
                            error = nil
                            load.start({ try CloudFileVersions.read(version) }) { result in
                                do { selectedText = MarkdownSourceText(try result.get()) }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                    Spacer()
                    Button("選択版を編集中の文書に採用") {
                        guard let selectedText else { return }
                        if useText(selectedText.text, source) {
                            adoptedText = selectedText
                            error = nil
                        } else {
                            adoptedText = nil
                            error = String(localized: "編集中の文書が変わりました。更新してから再試行してください。")
                        }
                    }
                    .disabled(!canEdit() || selectedText == nil || status == nil || status?.needsDownload == true)
                    Button("競合の解消を確定") {
                        guard !isResolving, canEdit(), let adoptedText, let snapshot = comparisonData?.snapshot else { return }
                        resolve(snapshot, selectedText: adoptedText.text)
                    }
                    .disabled(!canEdit() || versions.isEmpty || adoptedText == nil)
                    if load.isLoading { ProgressView().controlSize(.small) }
                    Text("採用後に文書を保存し、保存完了後に解消を確定してください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 270, alignment: .leading)
                comparison(title: "編集中の文書", content: source)
                comparison(title: selectedTitle, content: selectedText?.text ?? "")
            }
        }
        .padding(20)
        .frame(minWidth: 1000, minHeight: 620)
        .disabled(isResolving)
        .interactiveDismissDisabled(isResolving)
        .onAppear { refresh() }
        .onDisappear { load.cancel() }
    }

    private func comparison(title: String, content: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            ScrollView([.vertical, .horizontal]) {
                Text(content).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color.secondary.opacity(0.05))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resolve(_ snapshot: CloudConflictSnapshot, selectedText: String) {
        isResolving = true
        load.start({ [fileURL] in
            try CloudFileVersions.resolve(at: fileURL, compared: snapshot, selectedText: selectedText)
        }) { result in
            isResolving = false
            switch result {
            case .success:
                refresh()
            case .failure(let error):
                // A failed removal may have already marked some versions as resolved.
                if error as? CloudFileError != .saveNotFinished { refresh() }
                self.error = error.localizedDescription
            }
        }
    }

    private func refresh(requestDownload: Bool = false) {
        comparisonData = nil
        selectedText = nil
        selectedTitle = "ディスク版"
        adoptedText = nil
        error = nil
        load.start({ [fileURL] in
            if requestDownload { try CloudFileVersions.requestDownload(at: fileURL) }
            return try CloudFileComparison(at: fileURL)
        }) { result in
            do {
                let comparison = try result.get()
                comparisonData = comparison
                selectedText = comparison.diskText
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
