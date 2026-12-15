import AppKit
import SwiftUI

/// 書類を開いていないフォルダのウインドウ。ファイル一覧と「書類を選択」を表示し、空のフォルダでも
/// 最初の書類を作れるようにする。最後の書類を閉じると、このウインドウに戻る。
struct WorkspaceFolderHomeView: View {
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var settingsStore: EditorSettingsStore
    @EnvironmentObject private var documentLinkNavigation: DocumentLinkNavigation
    @Environment(\.workspaceWindowCoordinator) private var coordinator
    @Environment(\.workspaceFolderSession) private var session
    @State private var selectedFileURL: URL?
    @State private var showingQuickOpen = false
    @State private var showingWorkspaceSearch = false
    @State private var showingWorkspaceReplace = false
    @State private var showingDailyNote = false
    @State private var showingFolderSettings = false
    @State private var fileAction: WorkspaceFileAction?
    @State private var errorQueue = WorkspaceErrorQueue()

    var body: some View {
        NavigationSplitView {
            WorkspaceFileSidebar(currentDocumentURL: nil, selection: $selectedFileURL, actions: sidebarActions)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            ContentUnavailableView {
                Label("書類を選択", systemImage: "doc.text")
            } description: {
                Text("サイドバーで書類を選ぶか、新しいMarkdown書類を作成します。")
            } actions: {
                Button("新規Markdown書類…") {
                    if let root = workspaceStore.rootURL { fileAction = .createDocument(root) }
                }
                .disabled(workspaceStore.rootURL == nil || workspaceStore.isRootUnavailable)
            }
            // The same minimum as a document's detail column, so the first document that takes
            // this window's frame does not have to widen it.
            .frame(minWidth: 720, minHeight: 480)
        }
        .sheet(isPresented: $showingQuickOpen) {
            WorkspaceQuickOpenSheet { url in open(url) }
        }
        .sheet(isPresented: $showingWorkspaceSearch) {
            WorkspaceSearchSheet { result in
                documentLinkNavigation.requestPosition(in: result.url, range: result.sourceRange)
                open(result.url) { documentLinkNavigation.cancelPosition(for: result.url) }
            }
        }
        .sheet(isPresented: $showingWorkspaceReplace) {
            WorkspaceReplaceSheet(currentDocumentURL: nil) { workspaceStore.refresh(force: true) }
        }
        .sheet(isPresented: $showingDailyNote) {
            if let root = workspaceStore.rootURL {
                WorkspaceDailyNoteSheet(root: root) { url in
                    workspaceStore.refresh(force: true)
                    open(url)
                }
            }
        }
        .sheet(isPresented: $showingFolderSettings) {
            if let root = workspaceStore.rootURL {
                FolderEditorSettingsView(settingsStore: settingsStore, folderURL: root)
            }
        }
        .sheet(item: $fileAction) { action in
            if let root = workspaceStore.rootURL {
                WorkspaceFileOperationSheet(action: action, rootURL: root, currentDocumentURL: nil,
                                            onComplete: { failure in
                                                workspaceStore.refresh(force: true)
                                                if let failure { errorQueue.present(.snapshotMove(failure)) }
                                            },
                                            onCreateDocument: { url in open(url) })
            }
        }
        .alert(errorQueue.current?.title ?? "", isPresented: Binding(
            get: { errorQueue.current != nil },
            set: { if !$0 { dismissPresentedError() } }
        ), presenting: errorQueue.current) { _ in
            Button("OK") {}
                .keyboardShortcut(.defaultAction)
        } message: { error in
            Text(error.message)
        }
        .modifier(WorkspaceStoreErrorReceiver(store: workspaceStore) { errorQueue.present($0) })
        .focusedSceneObject(workspaceStore)
        .focusedSceneValue(\.openQuickFileAction) { showingQuickOpen = true }
        .focusedSceneValue(\.searchWorkspaceAction) { showingWorkspaceSearch = true }
        .focusedSceneValue(\.replaceWorkspaceAction) { showingWorkspaceReplace = true }
        .focusedSceneValue(\.closeFolderAction, closeFolderAction)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspaceStore.refreshIfRootUnavailable()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            // 取り外したディスクが戻ったら、同じウインドウで読み直す。
            workspaceStore.refreshIfRootUnavailable()
        }
    }

    private var closeFolderAction: (() -> Void)? {
        guard let coordinator, let session else { return nil }
        return { [weak session] in
            if let session { coordinator.closeFolder(session) }
        }
    }

    private var sidebarActions: WorkspaceFileSidebar.Actions {
        WorkspaceFileSidebar.Actions(
            openNode: openNode,
            fileAction: { fileAction = $0 },
            quickOpen: { showingQuickOpen = true },
            dailyNote: { showingDailyNote = true },
            tasks: nil,
            folderSettings: { showingFolderSettings = true },
            tags: nil,
            attachmentAudit: nil)
    }

    private func openNode(_ node: WorkspaceNode) {
        if node.isEditableDocument {
            open(node.url)
        } else if !NSWorkspace.shared.open(node.url) {
            errorQueue.present(.workspaceOpen(String(localized: "添付ファイルを開けませんでした。")))
        }
    }

    /// Opens a document of this folder as a tab of this folder's window.
    private func open(_ url: URL, onFailure: @escaping () -> Void = {}) {
        guard let coordinator else { return }
        let session = session
        Task {
            do {
                try await coordinator.openDocument(at: url, from: session)
                // The window comes back when the folder's last document closes; it then marks nothing.
                selectedFileURL = nil
            } catch {
                onFailure()
                errorQueue.present(.workspaceOpen(error.localizedDescription))
            }
        }
    }

    private func dismissPresentedError() {
        errorQueue.dismiss()
        // Show the next failure after this alert has gone, so it is presented as a new alert.
        DispatchQueue.main.async { errorQueue.advance() }
    }
}
