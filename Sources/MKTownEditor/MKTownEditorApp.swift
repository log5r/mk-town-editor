import AppKit
import SwiftUI

/// アプリ全体で1つの状態。書類ウインドウとフォルダのウインドウ（`WorkspaceWindowCoordinator`）の
/// 両方に渡す。フォルダのウインドウは書類ウインドウより先に、CLI から作られることがある。
@MainActor
enum AppSharedObjects {
    static let settingsStore = EditorSettingsStore()
    static let layoutActivation = WorkspaceLayoutActivation()
}

@main
struct MKTownEditorApp: App {
    @NSApplicationDelegateAdaptor(ExternalDocumentOpenAppDelegate.self) private var appDelegate
    @StateObject private var settingsStore = AppSharedObjects.settingsStore
    @StateObject private var documentLinkNavigation = DocumentLinkNavigation.shared
    @StateObject private var layoutActivation = AppSharedObjects.layoutActivation
    private var coordinator: WorkspaceWindowCoordinator { appDelegate.coordinator }

    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            MarkdownDocumentWindow(document: file.$document, fileURL: file.fileURL)
                .environmentObject(settingsStore)
                .environmentObject(documentLinkNavigation)
                // The fallback for a window outside every folder; the window resolves its own store.
                .environmentObject(coordinator.standaloneStore)
                .environmentObject(layoutActivation)
                .environment(\.workspaceWindowCoordinator, coordinator)
        }
        .commands {
            MarkdownCommands(settingsStore: settingsStore, coordinator: coordinator)
            FileOpenCommands(coordinator: coordinator, library: coordinator.library)
            ScriptCommands(controller: .shared)
            ToolbarCommands()
        }
        Settings {
            EditorPreferencesView(settingsStore: settingsStore)
        }
    }
}

struct MarkdownDocumentWindow: View {
    @Binding var document: MarkdownDocument
    let fileURL: URL?
    @EnvironmentObject private var navigation: DocumentLinkNavigation
    @EnvironmentObject private var settingsStore: EditorSettingsStore
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @Environment(\.workspaceWindowCoordinator) private var coordinator
    @State private var isReadOnly = false
    @State private var externalConfiguration: ExternalDocumentOpenTracker.Configuration?

    init(document: Binding<MarkdownDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
    }

    var body: some View {
        resolvingWorkspace(Group {
            if let data = document.pendingEncodingData {
                MarkdownEncodingPicker(sourceData: data, onOpen: { document = $0 })
            } else {
                EditorWorkspace(document: $document, fileURL: fileURL, isReadOnly: readOnlyBinding,
                                externalConfiguration: externalConfiguration)
            }
        })
        .background {
            if fileURL == nil {
                ExternalDocumentWindowReader { configuration in
                    externalConfiguration = configuration
                    if configuration.isReadOnly { isReadOnly = true }
                }
            }
        }
        .onChange(of: fileURL, initial: true) { receiveReadOnlyOpen() }
        .onChange(of: navigation.pendingReadOnlyOpens) { receiveReadOnlyOpen() }
        .onChange(of: workspaceStore.isDocumentLocked(fileURL)) { receiveReadOnlyOpen() }
        .onChange(of: saveWhitespaceOptions, initial: true) { _, options in
            document.saveWhitespaceConfiguration.update(options)
        }
        .onChange(of: ObjectIdentifier(document.saveWhitespaceConfiguration)) {
            document.saveWhitespaceConfiguration.update(saveWhitespaceOptions)
        }
    }

    /// Gives the window the store of the folder it belongs to. The coordinator is the same for the
    /// window's whole life, so the branch never changes; the store may, when a tab joins a folder.
    @ViewBuilder
    private func resolvingWorkspace<Content: View>(_ content: Content) -> some View {
        if let coordinator {
            content.modifier(WorkspaceWindowResolver(coordinator: coordinator, fileURL: fileURL))
        } else {
            content
        }
    }

    private var saveWhitespaceOptions: MarkdownSaveWhitespaceConfiguration.Options? {
        guard !readOnlyBinding.wrappedValue, !workspaceStore.isDocumentLocked(fileURL) else { return nil }
        let settings = settingsStore.whitespaceEditingOptions(for: fileURL)
        guard settings.trimsTrailingWhitespaceOnSave else { return nil }
        return .init(includingWhitespaceOnlyLines: settings.trimsWhitespaceOnlyLines,
                     dialect: settingsStore.markdownDialect(for: fileURL))
    }

    private var readOnlyBinding: Binding<Bool> {
        // A queued open can make the document read-only before this window's first layout.
        Binding(get: { isReadOnly || hasPendingReadOnlyOpen }, set: { isReadOnly = $0 })
    }

    private var hasPendingReadOnlyOpen: Bool {
        guard !navigation.pendingReadOnlyOpens.isEmpty, let fileURL,
              !workspaceStore.isDocumentLocked(fileURL) else { return false }
        return navigation.hasPendingReadOnlyOpen(for: fileURL)
    }

    private func receiveReadOnlyOpen() {
        guard let fileURL, hasPendingReadOnlyOpen else { return }
        isReadOnly = true
        navigation.finishReadOnlyOpen(for: fileURL)
    }
}

final class HostWindowReference {
    weak var window: NSWindow?
}

/// Finds the window that hosts the content and gives the content the store of that window's
/// folder. The window is held weakly: a closed document window must not outlive its document.
struct WorkspaceWindowResolver: ViewModifier {
    let coordinator: WorkspaceWindowCoordinator
    let fileURL: URL?
    @State private var hostWindow = HostWindowReference()
    @State private var hostWindowID: ObjectIdentifier?

    func body(content: Content) -> some View {
        content
            .modifier(WorkspaceWindowEnvironment(coordinator: coordinator, hostWindow: hostWindow,
                                                 windowID: hostWindowID, fileURL: fileURL))
            .background {
                HostWindowReader { window in
                    hostWindow.window = window
                    hostWindowID = window.map(ObjectIdentifier.init)
                }
            }
    }
}

/// Resolves the folder of a document window: by its window once it is known, and by the
/// document's URL before that. Registration of open documents lives in the shared registry, so
/// moving a window to another folder's store needs no re-registration.
private struct WorkspaceWindowEnvironment: ViewModifier {
    @ObservedObject var coordinator: WorkspaceWindowCoordinator
    /// Read weakly on every evaluation. A modifier that stored the window itself would keep the
    /// window alive through its own view graph after it closes, and reopening the same file
    /// would then crash in NSToolbar, whose identifier derives from the document's URL.
    let hostWindow: HostWindowReference
    /// Re-evaluates the modifier when the window becomes known.
    let windowID: ObjectIdentifier?
    let fileURL: URL?

    func body(content: Content) -> some View {
        let session = if let window = hostWindow.window {
            coordinator.session(for: window)
        } else {
            coordinator.session(containingDocumentAt: fileURL)
        }
        let store = session?.store ?? coordinator.standaloneStore
        let closeFolder: (() -> Void)? = session.map { session in
            { [weak session, weak coordinator] in
                if let session { coordinator?.closeFolder(session) }
            }
        }
        content
            // A subtitle set only on the NSWindow of a document window was not shown (macOS 27.0.1).
            .navigationSubtitle(session?.displayName ?? "")
            .environmentObject(store)
            .environment(\.workspaceFolderSession, session)
            .focusedSceneObject(store)
            .focusedSceneValue(\.closeFolderAction, closeFolder)
    }
}

/// Reports the hosting window. The view itself references the window only weakly.
struct HostWindowReader: NSViewRepresentable {
    let receive: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView(receive: receive) }

    func updateNSView(_ view: ReaderView, context: Context) { view.receive = receive }

    final class ReaderView: NSView {
        var receive: (NSWindow?) -> Void

        init(receive: @escaping (NSWindow?) -> Void) {
            self.receive = receive
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Report after the current update; state cannot change while SwiftUI lays out.
            Task { @MainActor [weak self] in
                guard let self else { return }
                receive(window)
            }
        }
    }
}

private struct ExternalDocumentWindowReader: NSViewRepresentable {
    let receive: (ExternalDocumentOpenTracker.Configuration) -> Void

    func makeNSView(context: Context) -> WindowReader {
        WindowReader(receive: receive)
    }

    func updateNSView(_ view: WindowReader, context: Context) {
        view.receive = receive
    }

    final class WindowReader: NSView {
        var receive: (ExternalDocumentOpenTracker.Configuration) -> Void

        init(receive: @escaping (ExternalDocumentOpenTracker.Configuration) -> Void) {
            self.receive = receive
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit finishes assigning the document's window controller during this update.
            Task { @MainActor [weak self] in
                guard let self, let window,
                      let configuration = ExternalDocumentOpenTracker.shared.takeConfiguration(for: window)
                else { return }
                receive(configuration)
            }
        }
    }
}

/// ファイルメニューの、書類とフォルダを開く項目。
private struct FileOpenCommands: Commands {
    let coordinator: WorkspaceWindowCoordinator
    @ObservedObject var library: WorkspaceFolderLibrary
    @FocusedValue(\.closeFolderAction) private var closeFolderAction

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("読み取り専用で開く…", action: showOpenPanel)
            Button("フォルダを開く…") { coordinator.chooseFolder() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Menu("最近使ったフォルダ") {
                let entries = library.entries
                let titles = WorkspaceWindowCoordinator.menuTitles(forPaths: entries.map(\.path))
                ForEach(Array(zip(entries, titles)), id: \.0.id) { entry, title in
                    Button(title) { coordinator.openRecent(entry) }
                }
                if !entries.isEmpty { Divider() }
                Button("メニューを消去") { library.removeAll() }
                    .disabled(entries.isEmpty)
            }
            Button("フォルダを閉じる") { closeFolderAction?() }
                .disabled(closeFolderAction == nil)
        }
    }

    private func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MarkdownDocument.readableContentTypes
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "読み取り専用で開く")
        panel.beginAttached { response in
            guard response == .OK else { return }
            for url in panel.urls {
                ExternalDocumentOpenRequest(fileURL: url, isReadOnly: true).open(in: NSApp)
            }
        }
    }
}
