import SwiftUI
import os

/// Shared by FileDocument snapshots. Serialization is only a candidate for a save:
/// acknowledge the exact bytes (including trimming, BOM and line endings) once seen on disk.
final class DocumentDiskHistory: Sendable {
    private struct Version {
        let data: Data
        let contents: MarkdownDocument.Contents
    }

    private struct State {
        var accepted: Version?
        var serialized: Version?
        var revision = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var revision: Int { state.withLock { $0.revision } }

    func serialized(_ data: Data, contents: MarkdownDocument.Contents) {
        state.withLock {
            $0.revision += 1
            $0.serialized = Version(data: data, contents: contents)
        }
    }

    func recognize(_ data: Data) -> Bool {
        state.withLock {
            if $0.serialized?.data == data {
                $0.accepted = $0.serialized
                $0.serialized = nil
            }
            return $0.accepted?.data == data
        }
    }

    func accept(_ data: Data, contents: MarkdownDocument.Contents) {
        state.withLock {
            $0.accepted = Version(data: data, contents: contents)
            $0.serialized = nil
        }
    }

    func hasLocalChanges(_ contents: MarkdownDocument.Contents) -> Bool {
        state.withLock { $0.accepted?.contents } != contents
    }
}

@MainActor @Observable
final class ExternalDocumentChanges {
    struct Conflict: Identifiable {
        let id = UUID()
        let data: Data
        let disk: MarkdownDocument
    }

    private(set) var conflict: Conflict?
    var failure: String?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var task: Task<Void, Never>?

    func stop() {
        task?.cancel()
        task = nil
        conflict = nil
        failure = nil
    }

    func keep(_ change: Conflict, in document: MarkdownDocument) {
        guard conflict?.id == change.id else { return }
        document.diskHistory.accept(change.data, contents: change.disk.contents)
        conflict = nil
    }

    /// Recheck both sides after waiting for a save, a workspace operation or an IME commit.
    /// A choice made in the comparison sheet only applies to the versions shown there.
    @discardableResult
    func check(url: URL, document: Binding<MarkdownDocument>, session: MarkdownEditorSession,
               locked: @escaping () -> Bool, reload: Conflict? = nil) -> Task<Void, Never> {
        task?.cancel()
        let local = document.wrappedValue.contents
        let history = document.wrappedValue.diskHistory
        let next = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
                while session.hasMarkedText || locked() {
                    try await Task.sleep(for: .milliseconds(200))
                }
                let revision = history.revision
                let (data, modificationDate) = try await DocumentWork.perform {
                    // Materialize only a regular file, without mapping bytes that a writer can change.
                    let file = try FileWrapper(url: url.resolvingSymlinksInPath(), options: .withoutMapping)
                    guard file.isRegularFile, let bytes = file.regularFileContents else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return (bytes, file.fileAttributes[FileAttributeKey.modificationDate.rawValue] as? Date)
                }
                guard let self, !Task.isCancelled, document.wrappedValue.diskHistory === history,
                      let owner = window?.windowController?.document as? NSDocument,
                      owner.fileURL?.standardizedFileURL == url.standardizedFileURL,
                      let type = owner.fileType else { return }
                failure = nil
                if history.recognize(data) {
                    conflict = nil
                    return
                }
                let disk = try await DocumentWork.perform { try MarkdownDocument(data: data) }
                guard !Task.isCancelled, document.wrappedValue.diskHistory === history,
                      window?.windowController?.document as? NSDocument === owner,
                      owner.fileURL?.standardizedFileURL == url.standardizedFileURL else { return }
                if revision != history.revision || session.hasMarkedText || locked() {
                    check(url: url, document: document, session: session, locked: locked)
                    return
                }
                let current = document.wrappedValue.contents
                if history.recognize(data) || current == disk.contents {
                    // Folder operations also update their open buffers.
                    history.accept(data, contents: disk.contents)
                    conflict = nil
                    return
                }
                let localChanged = current != local
                let confirmed = reload != nil && conflict?.id == reload?.id && reload?.data == data
                    && !localChanged
                // SwiftUI bindings can already contain edits before NSDocument reports them.
                let needsReview = owner.isDocumentEdited || owner.hasUnautosavedChanges ||
                    history.hasLocalChanges(current) || localChanged || reload != nil
                if needsReview && !confirmed {
                    if conflict?.data != data { conflict = Conflict(data: data, disk: disk) }
                    return
                }
                // Reopening the path here can discard edits in favor of a different, unreviewed version.
                try owner.read(from: FileWrapper(regularFileWithContents: data), ofType: type)
                owner.fileModificationDate = modificationDate
                owner.updateChangeCount(.changeCleared)
                owner.undoManager?.removeAllActions()
                session.didReloadDocument()
                conflict = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                conflict = nil
                failure = error.localizedDescription
            }
        }
        task = next
        return next
    }
}

struct ExternalDocumentChangeBar: View {
    let changes: ExternalDocumentChanges
    @Binding var document: MarkdownDocument
    let reload: (ExternalDocumentChanges.Conflict) -> Void
    @State private var comparing = false

    var body: some View {
        if let change = changes.conflict {
            HStack {
                Label("ファイルが外部で変更されました", systemImage: "exclamationmark.triangle")
                Spacer()
                Button("編集中の内容を維持") { changes.keep(change, in: document) }
                Button("差分を確認…") { comparing = true }
            }
            .padding(10)
            .sheet(isPresented: $comparing) {
                ExternalDocumentComparison(local: document, change: change,
                    keep: { changes.keep(change, in: document) }, reload: { reload(change) })
                    .id(change.id)
            }
            Divider()
        } else if let failure = changes.failure {
            HStack {
                Label("ファイルを再読み込みできませんでした", systemImage: "exclamationmark.triangle")
                Text(failure).foregroundStyle(.secondary)
                Spacer()
                Button("閉じる") { changes.failure = nil }
            }
            .padding(10)
            Divider()
        }
    }
}

struct ExternalDocumentComparison: View {
    @Environment(\.dismiss) private var dismiss
    let local: MarkdownDocument
    let change: ExternalDocumentChanges.Conflict
    let keep: () -> Void
    let reload: () -> Void
    @State private var diff: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("外部変更の確認").font(.headline)
            Text("− 編集中の文書　＋ ディスク版")
            if let diff {
                GitDiffView(diff: diff, placeholder: String(localized: "本文は同じです。文字コードや改行が異なる可能性があります。"))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("再読み込みすると、未保存の編集は失われます。")
            HStack {
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("編集中の内容を維持") { dismiss(); keep() }
                Button("再読み込み", role: .destructive) { dismiss(); reload() }
                    .disabled(diff == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 420)
        .task(id: MarkdownSourceText(local.text)) {
            diff = nil
            let before = local.text, after = change.disk.text
            let result = try? await DocumentWork.perform { Self.comparison(before, after) }
            if !Task.isCancelled { diff = result }
        }
    }

    nonisolated static func comparison(_ before: String, _ after: String) -> String {
        guard !MarkdownTextFormat.identicalText(before, after) else { return "" }
        let old = before.components(separatedBy: "\n")
        let new = after.components(separatedBy: "\n")
        var result = ""
        for hunk in changedLines(old, new) {
            if Task.isCancelled { return "" }
            result += "@@ -\(hunk.snapshotRange.lowerBound + 1) +\(hunk.currentRange.lowerBound + 1) @@\n"
            for line in old[hunk.snapshotRange] { result += "- " + line + "\n" }
            for line in new[hunk.currentRange] { result += "+ " + line + "\n" }
        }
        return result
    }

    /// Limit the cost of comparing unrelated large files. Even the coarse replacement
    /// must exclude the unchanged lines before and after the edit.
    private nonisolated static func changedLines(_ old: [String], _ new: [String]) -> [WorkspaceSnapshotHunk] {
        let limit = 10_000
        guard old.count + new.count > limit else {
            return WorkspaceSnapshotDiff.hunks(oldLines: old, newLines: new)
        }
        var start = 0, oldEnd = old.count, newEnd = new.count
        while start < min(oldEnd, newEnd), MarkdownTextFormat.identicalText(old[start], new[start]) {
            start += 1
        }
        while start < min(oldEnd, newEnd), MarkdownTextFormat.identicalText(old[oldEnd - 1], new[newEnd - 1]) {
            oldEnd -= 1
            newEnd -= 1
        }
        let oldRange = start..<oldEnd, newRange = start..<newEnd
        guard oldRange.count + newRange.count <= limit else {
            return [WorkspaceSnapshotHunk(snapshotRange: oldRange, currentRange: newRange)]
        }
        func offset(_ range: Range<Int>) -> Range<Int> {
            (start + range.lowerBound)..<(start + range.upperBound)
        }
        return WorkspaceSnapshotDiff.hunks(oldLines: Array(old[oldRange]), newLines: Array(new[newRange])).map {
            WorkspaceSnapshotHunk(snapshotRange: offset($0.snapshotRange), currentRange: offset($0.currentRange))
        }
    }
}
