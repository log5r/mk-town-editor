import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Keeps AppKit toolbar customization families separate for simultaneous document windows.
struct EditorToolbarInstanceID: Equatable {
    let rawValue: String

    init(documentURL: URL?, uuid: UUID = UUID()) {
        if let documentURL {
            let path = documentURL.standardizedFileURL.path
            let digest = SHA256.hash(data: Data(path.utf8))
            rawValue = "mktown-editor-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        } else {
            rawValue = "mktown-editor-\(uuid.uuidString)"
        }
    }
}

/// The window toolbar's items other than formatting commands. Each has its own symbol so no two
/// items look alike, and only the frequent ones are shown before the user customizes (#23).
enum WorkspaceToolbarItem: String, CaseIterable {
    case displayMode = "display-mode"
    case splitLayout = "split-layout"
    case detachedPreview = "detached-preview"
    case previewUpdates = "preview-updates"
    case exportMenu = "export-publish"
    case historyMenu = "history"
    case writingTools = "writing-tools"
    case linkDiagnostics = "link-diagnostics"
    case snapshots
    case slides
    case gitHistory = "git-history"
    case gitCommit = "git-commit"
    case cloudStatus = "cloud-status"
    case publication
    case collaboration
    case aiSuggestion = "ai-suggestion"
    case readOnly = "read-only"

    var title: String {
        switch self {
        case .displayMode: String(localized: "表示")
        case .splitLayout: String(localized: "分割配置")
        case .detachedPreview: String(localized: "プレビューを別ウインドウで開く")
        case .previewUpdates: String(localized: "プレビューの自動更新を一時停止")
        case .exportMenu: String(localized: "書き出し・公開")
        case .historyMenu: String(localized: "履歴")
        case .writingTools: String(localized: "文章ツール")
        case .linkDiagnostics: String(localized: "リンク診断")
        case .snapshots: String(localized: "明示スナップショット")
        case .slides: String(localized: "スライド表示")
        case .gitHistory: String(localized: "Gitの差分と履歴")
        case .gitCommit: String(localized: "Gitのステージとコミット")
        case .cloudStatus: String(localized: "同期状態と競合版")
        case .publication: String(localized: "ブログ・静的サイトへ公開")
        case .collaboration: String(localized: "共同編集とコメント")
        case .aiSuggestion: String(localized: "選択範囲をAIで推敲・翻訳")
        case .readOnly: String(localized: "読み取り専用")
        }
    }

    var symbolName: String {
        switch self {
        case .displayMode: "rectangle.split.2x1"
        case .splitLayout: "rectangle.2.swap"
        case .detachedPreview: "rectangle.on.rectangle"
        case .previewUpdates: "pause.circle"
        case .exportMenu: "arrow.up.doc"
        case .historyMenu: "clock"
        case .writingTools: "text.badge.checkmark"
        case .linkDiagnostics: "link.circle"
        case .snapshots: "camera.on.rectangle"
        case .slides: "play.rectangle"
        case .gitHistory: "arrow.triangle.branch"
        case .gitCommit: "checkmark.circle"
        case .cloudStatus: "icloud"
        case .publication: "paperplane"
        case .collaboration: "person.2"
        case .aiSuggestion: "sparkles"
        case .readOnly: "lock"
        }
    }

    var showsByDefault: Bool {
        switch self {
        case .displayMode, .splitLayout, .detachedPreview, .exportMenu, .historyMenu, .writingTools: true
        default: false
        }
    }
}

/// ウインドウのツールバーの背景の方針。判断と検証は docs/hig-ux-decisions.md の「ツールバー」を参照。
enum WorkspaceToolbarBackground: Equatable {
    /// macOS 14・15：左右のペイン（紺のエディタと白いプレビュー）にまたがる1枚の不透明な帯にする。
    case opaqueWindowBackground
    /// macOS 26以降：背景を指定せず、システムのLiquid Glassのツールバーに任せる。
    /// 不透明な色を指定すると、システムが描く半透明の帯とスクロールエッジ効果を色で塗りつぶすため指定しない。
    /// ボタン・メニュー・表示モードのセグメントのガラスもシステムが描くため、独自のガラスは重ねない。
    case systemGlass

    static func policy(usesLiquidGlass: Bool) -> Self {
        usesLiquidGlass ? .systemGlass : .opaqueWindowBackground
    }

    /// 実行中のmacOSでの方針。Liquid GlassはmacOS 26以降のSDKでリンクしたアプリだけに描かれる
    /// （docs/swiftpm-sdk-version.md）。
    static var current: Self {
        if #available(macOS 26, *) { return policy(usesLiquidGlass: true) }
        return policy(usesLiquidGlass: false)
    }
}

/// `WorkspaceToolbarBackground` をウインドウのツールバーに適用する。
struct WorkspaceToolbarBackgroundModifier: ViewModifier {
    var background: WorkspaceToolbarBackground = .current

    func body(content: Content) -> some View {
        switch background {
        case .opaqueWindowBackground:
            content
                .toolbarBackground(Color(nsColor: .windowBackgroundColor), for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
        case .systemGlass:
            content
        }
    }
}

/// ForEach cannot provide individually customizable toolbar items.
/// Keep these declarations in the same order as EditorCommand.toolbar.
struct EditorFormattingToolbar<Content: View>: CustomizableToolbarContent {
    @ViewBuilder let button: (EditorCommand) -> Content

    var body: some CustomizableToolbarContent {
        Group {
            item(.bold)
            item(.italic)
            item(.link)
            item(.strikethrough)
            item(.inlineCode)
            item(.heading(level: 1))
            item(.quote)
            item(.unorderedList)
        }
        Group {
            item(.orderedList)
            item(.taskList)
            item(.codeBlock(language: nil))
            item(.horizontalRule)
            item(.image)
            item(.table)
            item(.footnote)
        }
    }

    private func item(_ command: EditorCommand) -> some CustomizableToolbarContent {
        ToolbarItem(id: "command-\(command.toolbarIdentifier)", placement: .primaryAction,
                    showsByDefault: EditorCommand.defaultToolbar.contains(command)) {
            button(command)
        }
    }
}

struct EditorWorkspace: View {
    @Binding var document: MarkdownDocument
    @Binding var isReadOnly: Bool
    let fileURL: URL?
    private let externalConfiguration: ExternalDocumentOpenTracker.Configuration?

    init(document: Binding<MarkdownDocument>, fileURL: URL?, isReadOnly: Binding<Bool> = .constant(false),
         externalConfiguration: ExternalDocumentOpenTracker.Configuration? = nil) {
        _document = document
        _isReadOnly = isReadOnly
        self.fileURL = fileURL
        self.externalConfiguration = externalConfiguration
        _toolbarInstanceID = State(initialValue: EditorToolbarInstanceID(documentURL: fileURL))
    }

    @EnvironmentObject private var settingsStore: EditorSettingsStore
    @EnvironmentObject private var documentLinkNavigation: DocumentLinkNavigation
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var layoutActivation: WorkspaceLayoutActivation
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openDocument) private var openDocument
    @Environment(\.openSettings) private var openSettings
    @StateObject private var editorModel = MarkdownEditorModel()
    @State private var sourceEditorSession = MarkdownEditorSession()
    @State private var deferredPaletteCommand: EditorCommand?
    /// スクロール・選択のたびに書き換わる補助状態。変更でビュー全体を再評価しないよう参照型で保持する。
    @State private var transientState = EditorWorkspaceTransientState()
    @State private var cloudMonitor: WorkspaceDirectoryMonitor?
    @StateObject private var analysisStore = DocumentAnalysisStore()
    /// 選択範囲・節の統計はステータスバーの子ビューだけが監視する。
    @State private var statusStore = DocumentStatusStore()
    @State private var inspectorItemsCache = DerivedValueCache<MarkdownAnalysis.Identity, [MarkdownContentItem]>()
    @State private var previewTaskUndoTarget = PreviewTaskUndoTarget()
    @StateObject private var detachedPreview = DetachedPreviewWindowManager()
    @StateObject private var slideWindow = MarkdownSlideWindowManager()
    @StateObject private var previewUpdates = PreviewUpdateController()
    @SceneStorage("editorMode") private var legacyMode: String?
    @State private var unsavedMode: EditorMode = .split
    @State private var sessionMode = EditorSessionMode()
    @State private var toolbarInstanceID: EditorToolbarInstanceID
    @State private var pasteNeedsSave = false
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var focusMode = FocusModeState()
    @State private var splitRatio = 0.5
    @State private var splitOrientation: EditorSplitOrientation = .sideBySide
    @State private var previewFirst = false
    @State private var splitDragStart: Double?
    @State private var showsSourceSplit = false
    @State private var sourceSplitOrientation: EditorSplitOrientation = .sideBySide
    @State private var sourceSplitRatio = 0.5
    @State private var sourceSplitDragStart: Double?
    @State private var previewNavigationTarget: PreviewNavigationTarget?
    @State private var navigationSequence = 0
    @State private var showingGoToLine = false
    @State private var showingGoToHeading = false
    @State private var navigationHistory = NavigationHistory()
    @State private var errorQueue = WorkspaceErrorQueue()
    @State private var showingLinkDiagnostics = false
    @State private var isCheckingLinks = false
    @State private var linkDiagnostics: [MarkdownLinkDiagnostic] = []
    @State private var externalLinkChecks: [MarkdownExternalLinkCheck] = []
    @State private var isCheckingExternalLinks = false
    @State private var externalLinkTask: Task<Void, Never>?
    @State private var showingMarkdownLint = false
    @State private var showingWorkspaceTags = false
    @State private var showingBacklinks = false
    @State private var showingWikiLinks = false
    @State private var wikiSelection = NSRange(location: 0, length: 0)
    @State private var showingFrontMatterProperties = false
    @State private var isCheckingMarkdownLint = false
    @State private var markdownLintDiagnostics: [MarkdownLintDiagnostic] = []
    @State private var showingTerminology = false
    @State private var isCheckingTerminology = false
    @State private var terminologyIssues: [TerminologyIssue] = []
    @State private var terminologySource = ""
    @State private var terminologyTask: Task<[TerminologyIssue], Never>?
    @State private var showingAutoFormat = false
    private struct DocumentSearchPresentation: Identifiable {
        let id = UUID()
        let initialMode: DocumentSearchMode
        let initialScope: NSRange
    }
    @State private var documentSearchPresentation: DocumentSearchPresentation?
    private struct ReplacementSetPresentation: Identifiable {
        let id = UUID()
        let selection: NSRange?
        let source: String
    }
    @State private var replacementSetPresentation: ReplacementSetPresentation?
    @State private var documentOperation: Task<Void, Never>?
    @State private var documentOperationRunning = false
    @State private var showingPrintSettings = false
    @State private var printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
    @State private var printSettings = MarkdownPrintSettings()
    @State private var printRequested = false
    @State private var showingPlainExport = false
    @State private var showingExternalExport = false
    @State private var showingRichImport = false
    @State private var showingPortablePackage = false
    @State private var showingBatchExport = false
    @State private var plainExportRequested = false
    @State private var plainOptions = MarkdownPlainTextOptions()
    @State private var exportFormat: MarkdownExportFormat?
    @State private var pendingExport: (MarkdownExportFormat, MarkdownExportPreset)?
    @State private var sidebarTab: SidebarTab = .outline
    @State private var selectedBookmarkID: DocumentBookmark.ID?
    private enum InspectorSelection: Hashable {
        case content(MarkdownContentItem.ID)
        case warning(DocumentSaveWarnings.Item.ID)
    }
    @State private var selectedInspectorItemID: InspectorSelection?
    @State private var selectedFileURL: URL?
    @State private var showingQuickOpen = false
    @State private var showingDailyNote = false
    @State private var showingWorkspaceTasks = false
    @State private var showingLinkGraph = false
    @State private var showingNoteSplit = false
    @State private var splitHeadingLocation: Int?
    @State private var showingNoteMerge = false
    @State private var showingNamedLayouts = false
    @State private var showingWorkspaceSearch = false
    @State private var showingWorkspaceReplace = false
    @State private var showingAttachmentAudit = false
    @State private var showingSnapshotHistory = false
    @State private var showingGitHistory = false
    @State private var showingGitCommit = false
    @State private var showingCloudStatus = false
    @State private var showingPublication = false
    @State private var showingCollaboration = false
    @State private var showingAISuggestion = false
    @StateObject private var collaboration = CollaborationSession()
    @State private var pendingCollaborativeText: String?
    @State private var cloudStatus: CloudFileStatus?
    @State private var showingFolderSettings = false
    @State private var showingPreviewSearch = false
    @State private var previewSearchQuery = ""
    @State private var previewSearchCaseSensitive = false
    @State private var previewSearchRange: NSRange?
    @State private var showingStatistics = false
    @State private var writingGoalInput = ""
    @State private var sessionBaseline: WritingSessionBaseline?
    @State private var unsavedSessionCount: WritingSessionCount?

    private struct SessionCountRequest: Equatable {
        let baseline: WritingSessionBaseline
        let options: DocumentCountOptions
        let dialect: MarkdownDialect
        let fileURL: URL?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.baseline.id == rhs.baseline.id && lhs.options == rhs.options &&
                lhs.dialect == rhs.dialect && lhs.fileURL == rhs.fileURL
        }
    }
    @State private var fileAction: WorkspaceFileAction?
    @State private var encodingImport: EncodingImport?
    @State private var reloadedFileURL: URL?
    @State private var showingMixedNewlinePrompt = false
    @State private var saveWarnings: DocumentSaveWarnings?
    private var currentSaveWarnings: DocumentSaveWarnings? {
        guard let saveWarnings, saveWarnings.input == DocumentSaveWarnings.Input(document: document) else { return nil }
        return saveWarnings
    }
    private var encodingLoss: MarkdownEncodingLoss? { currentSaveWarnings?.encodingLoss }
    @State private var showingEncodingLoss = false
    @State private var workspaceViewActive = false
    @State private var openBufferID = UUID()

    private var canEditDocument: Bool {
        !isReadOnly && !workspaceStore.isDocumentLocked(fileURL)
    }

    // Read the live window state even when a sheet, async edit or undo retains this binding.
    private var editableDocument: Binding<MarkdownDocument> {
        Binding(get: { document }, set: { if canEditDocument { document = $0 } })
    }

    private func toggleReadOnly() {
        guard !workspaceStore.isDocumentLocked(fileURL) else { return }
        isReadOnly.toggle()
        editorModel.updateEditorEditability(canEditDocument)
    }

    enum SidebarTab: String, CaseIterable {
        case outline
        case inspector
        case bookmarks
        case files

        /// Earlier versions stored the Japanese titles as raw values.
        init?(storedValue: String) {
            switch storedValue {
            case "アウトライン": self = .outline
            case "インスペクタ": self = .inspector
            case "ブックマーク": self = .bookmarks
            case "ファイル": self = .files
            default: self.init(rawValue: storedValue)
            }
        }

        var symbolName: String {
            switch self {
            case .outline: "list.bullet.indent"
            case .inspector: "info.circle"
            case .bookmarks: "bookmark"
            case .files: "folder"
            }
        }

        var title: String {
            switch self {
            case .outline: String(localized: "アウトライン")
            case .inspector: String(localized: "インスペクタ")
            case .bookmarks: String(localized: "ブックマーク")
            case .files: String(localized: "ファイル")
            }
        }
    }

    private struct EncodingImport: Identifiable {
        let id = UUID()
        let url: URL
        let data: Data
        let isReload: Bool
    }

    private var displayedMode: EditorMode {
        let saved = fileURL.map(settingsStore.mode(for:)) ?? unsavedMode
        return sessionMode.resolve(saved: saved, opening: openingMode,
                                   usesSavedMode: opensWithSavedMode)
    }

    /// The opening setting for a saved document; untitled documents keep the app's default mode.
    private var openingMode: DocumentOpeningMode? {
        fileURL == nil ? nil : settingsStore.app.effectiveDocumentOpeningMode
    }

    private var opensWithSavedMode: Bool {
        guard let fileURL else { return false }
        return documentLinkNavigation.hasPendingEditorPosition(for: fileURL)
            || layoutActivation.isOpening(fileURL)
    }

    private var mode: Binding<EditorMode> {
        Binding(
            get: { displayedMode },
            set: { newMode in
                if displayedMode != .preview, newMode == .preview { editorModel.prepareForViewTransition() }
                sessionMode.select()
                if let fileURL {
                    settingsStore.setMode(newMode, for: fileURL)
                } else {
                    unsavedMode = newMode
                }
            }
        )
    }

    private var statistics: DocumentStatistics {
        analysisStore.snapshot?.statistics ?? .empty
    }

    private var statisticsPreferences: DocumentStatisticsPreferences {
        settingsStore.app.statisticsPreferences
    }

    private var countOptions: DocumentCountOptions { statisticsPreferences.count }

    private var configuredSessionCount: WritingSessionCount? {
        let count = if let fileURL {
            settingsStore.displayState(for: fileURL)?.sessionBaselineCount
        } else {
            unsavedSessionCount
        }
        guard count?.options == countOptions, count?.dialect == documentContext.markdownDialect else { return nil }
        return count
    }

    private var sessionCountRequest: SessionCountRequest? {
        guard let sessionBaseline, countOptions != DocumentCountOptions() else { return nil }
        return SessionCountRequest(baseline: sessionBaseline, options: countOptions,
                                   dialect: documentContext.markdownDialect, fileURL: fileURL)
    }

    private var wordCountMode: WordCountMode {
        settingsStore.app.wordCountMode ?? .whitespace
    }

    private var displayedWordCount: Int {
        analysisStore.snapshot?.wordCounts[wordCountMode] ?? 0
    }

    private var wordCountBinding: Binding<WordCountMode> {
        Binding(get: { wordCountMode }, set: { mode in
            var settings = settingsStore.app
            settings.wordCountMode = mode
            settingsStore.setAppSettings(settings)
        })
    }

    private var readingEstimate: ReadingEstimateSettings {
        settingsStore.app.readingEstimate ?? ReadingEstimateSettings()
    }

    private func updateReadingEstimate(_ update: (inout ReadingEstimateSettings) -> Void) {
        var value = readingEstimate
        update(&value)
        var settings = settingsStore.app
        settings.readingEstimate = value
        settingsStore.setAppSettings(settings)
    }

    private var readingLanguageBinding: Binding<ReadingLanguage> {
        Binding(get: { readingEstimate.language },
                set: { language in updateReadingEstimate { $0.language = language } })
    }

    private func rateBinding(spoken: Bool) -> Binding<Int> {
        Binding(get: { spoken ? readingEstimate.speakingRate : readingEstimate.readingRate },
                set: { rate in
                    updateReadingEstimate { value in
                        switch (value.language, spoken) {
                        case (.japanese, false): value.japaneseReadingRate = rate
                        case (.japanese, true): value.japaneseSpeakingRate = rate
                        case (.english, false): value.englishReadingRate = rate
                        case (.english, true): value.englishSpeakingRate = rate
                        }
                    }
                })
    }

    private var documentContext: DocumentContext {
        DocumentContext(fileURL: fileURL,
                        attachmentDirectory: settingsStore.attachmentDirectory(for: fileURL),
                        markdownDialect: settingsStore.markdownDialect(for: fileURL),
                        preservesSoftLineBreaks: settingsStore.app.preservesSoftLineBreaksInPreview ?? false)
    }

    private var navigationView: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            workspaceSidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            VStack(spacing: 0) {
                editorContent
                if !focusMode.isActive {
                    Divider()
                    statusBar
                } else if isReadOnly {
                    Divider()
                    readOnlyStatus
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
            .frame(minWidth: 720, minHeight: 480)
            .overlay(alignment: .bottom) {
                TransientNoticeBanner(model: editorModel)
                    .padding(.bottom, focusMode.isActive ? 12 : 34)
            }
            .overlay(alignment: .topTrailing) {
                if focusMode.isActive {
                    Button("集中モードを終了", systemImage: "arrow.down.right.and.arrow.up.left") {
                        toggleFocusMode()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .padding(12)
                    .help("集中モードを終了")
                }
            }
        }
        // NavigationSplitView supplies the standard sidebar toggle.
        .toolbar(id: toolbarInstanceID.rawValue) { workspaceToolbar }
        .toolbar(focusMode.isActive ? .hidden : .automatic, for: .windowToolbar)
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some CustomizableToolbarContent {
        // Only frequent actions are shown by default; related actions share a menu, and the
        // single-purpose buttons stay available in "Customize Toolbar…" (#23).
        Group {
            EditorFormattingToolbar { command in
                formatButton(command)
            }
            toolbarItem(.displayMode, placement: .principal) {
                Picker("表示", selection: mode) {
                    ForEach(EditorMode.allCases) { value in
                        Label(value.label, systemImage: value.symbolName)
                            .accessibilityLabel(value.label)
                            .tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
            toolbarItem(.splitLayout) {
                Menu(WorkspaceToolbarItem.splitLayout.title,
                     systemImage: WorkspaceToolbarItem.splitLayout.symbolName) {
                    Picker("方向", selection: $splitOrientation) {
                        ForEach(EditorSplitOrientation.allCases, id: \.self) { orientation in
                            Text(orientation.title).tag(orientation)
                        }
                    }
                    Toggle("プレビューを先に表示", isOn: $previewFirst)
                }
                .disabled(mode.wrappedValue != .split)
                .help("分割の方向と並び順")
            }
            toolbarItem(.detachedPreview) {
                toolbarButton(.detachedPreview) { openDetachedPreview() }
                    .help("現在の書類のプレビューを別ウインドウで表示")
            }
            toolbarItem(.previewUpdates) {
                Toggle(isOn: Binding(get: { previewUpdates.state.isPaused },
                                     set: { _ in togglePreviewUpdates() })) {
                    Label(WorkspaceToolbarItem.previewUpdates.title,
                          systemImage: WorkspaceToolbarItem.previewUpdates.symbolName)
                }
                .help("プレビューの自動更新を一時停止・再開")
            }
            toolbarItem(.exportMenu) {
                Menu(WorkspaceToolbarItem.exportMenu.title,
                     systemImage: WorkspaceToolbarItem.exportMenu.symbolName) {
                    Button("HTML…") { exportHTML() }
                    Button("PDF…") { exportPDF() }
                    Button("DOCX・ODT・EPUB…") { showingExternalExport = true }
                    Button("テキスト…") { showingPlainExport = true }
                    Button("添付を含むパッケージ…") { showingPortablePackage = true }
                    Divider()
                    Button("ブログ・静的サイトへ公開…") { showingPublication = true }
                    Button("共同編集とコメント…") { showingCollaboration = true }
                        .disabled(!canEditDocument)
                    Button("スライド表示") { showSlidePresentation() }
                }
                .help("書き出し・公開・共有")
            }
            toolbarItem(.historyMenu) {
                Menu(WorkspaceToolbarItem.historyMenu.title,
                     systemImage: WorkspaceToolbarItem.historyMenu.symbolName) {
                    Button("明示スナップショット…") { showingSnapshotHistory = true }
                    Divider()
                    Button("Gitの差分と履歴…") { showingGitHistory = true }
                    Button("Gitのステージとコミット…") { showingGitCommit = true }
                    Divider()
                    Button(cloudStatusTitle + "…") { showingCloudStatus = true }
                }
                .disabled(fileURL == nil)
                .help("スナップショット・Git・iCloudの履歴")
            }
            toolbarItem(.writingTools) {
                let hasActiveEditor = editorModel.hasActiveEditor
                EditorSelectionReader(selection: editorModel.selectionState) { selection in
                    Menu(WorkspaceToolbarItem.writingTools.title,
                         systemImage: WorkspaceToolbarItem.writingTools.symbolName) {
                        Button("リンク診断") { showLinkDiagnostics() }
                        Button("Markdown診断") {
                            showingMarkdownLint = true
                            checkMarkdownLint()
                        }
                        Button("用語の表記を確認") {
                            showingTerminology = true
                            checkTerminology()
                        }
                        Button("自動整形…") { showingAutoFormat = true }
                            .disabled(!canEditDocument)
                        Divider()
                        Button("選択範囲をAIで推敲・翻訳…") { showingAISuggestion = true }
                            .disabled(!hasActiveEditor || selection.length == 0)
                    }
                    .help("リンク・Markdown診断、用語確認、自動整形、AI推敲")
                }
            }
        }
        Group {
            toolbarItem(.linkDiagnostics) {
                toolbarButton(.linkDiagnostics) { showLinkDiagnostics() }
                    .help("ローカルリンクの参照先を確認")
            }
            toolbarItem(.snapshots) {
                toolbarButton(.snapshots) { showingSnapshotHistory = true }
                    .disabled(fileURL == nil)
                    .help("名前を付けた本文履歴を保存・比較・復元")
            }
            toolbarItem(.slides) {
                toolbarButton(.slides) { showSlidePresentation() }
                    .help("区切り線をスライド境界として全画面表示")
            }
            toolbarItem(.gitHistory) {
                toolbarButton(.gitHistory) { showingGitHistory = true }
                    .disabled(fileURL == nil)
            }
            toolbarItem(.gitCommit) {
                toolbarButton(.gitCommit) { showingGitCommit = true }
                    .disabled(fileURL == nil)
            }
            toolbarItem(.cloudStatus) {
                Button(cloudStatusTitle, systemImage: cloudStatus?.hasUnresolvedConflicts == true
                           ? "exclamationmark.icloud" : WorkspaceToolbarItem.cloudStatus.symbolName) {
                    showingCloudStatus = true
                }
                .disabled(fileURL == nil)
            }
            toolbarItem(.publication) {
                toolbarButton(.publication) { showingPublication = true }
            }
            toolbarItem(.collaboration) {
                toolbarButton(.collaboration) { showingCollaboration = true }
                    .disabled(!canEditDocument)
            }
            toolbarItem(.readOnly) {
                Button(isReadOnly ? "編集を許可" : "編集を禁止",
                       systemImage: isReadOnly ? "lock.open" : WorkspaceToolbarItem.readOnly.symbolName,
                       action: toggleReadOnly)
                    .disabled(workspaceStore.isDocumentLocked(fileURL))
            }
            toolbarItem(.aiSuggestion) {
                let hasActiveEditor = editorModel.hasActiveEditor
                EditorSelectionReader(selection: editorModel.selectionState) { selection in
                    toolbarButton(.aiSuggestion) { showingAISuggestion = true }
                        .disabled(!hasActiveEditor || selection.length == 0)
                }
            }
        }
    }

    private func toolbarItem<Content: View>(_ item: WorkspaceToolbarItem,
                                            placement: ToolbarItemPlacement = .primaryAction,
                                            @ViewBuilder content: () -> Content) -> some CustomizableToolbarContent {
        ToolbarItem(id: item.rawValue, placement: placement, showsByDefault: item.showsByDefault,
                    content: content)
    }

    private func toolbarButton(_ item: WorkspaceToolbarItem, action: @escaping () -> Void) -> some View {
        Button(item.title, systemImage: item.symbolName, action: action)
    }

    private var cloudStatusTitle: String {
        cloudStatus?.hasUnresolvedConflicts == true ? String(localized: "競合版あり")
            : String(localized: "同期状態と競合版")
    }

    private func showLinkDiagnostics() {
        showingLinkDiagnostics = true
        checkLinks()
    }

    private func openDetachedPreview() {
        detachedPreview.show(document: $document, documentURL: fileURL,
                             settingsStore: settingsStore,
                             workspaceStore: workspaceStore, updates: previewUpdates)
    }

    private func togglePreviewUpdates() {
        previewUpdates.togglePause(source: document.text,
                                   dialect: documentContext.markdownDialect,
                                   preferredSnapshot: analysisStore.snapshot)
    }

    private func showDocumentSearch(_ searchMode: DocumentSearchMode) {
        let initialScope = editorModel.selectedRange
        if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
        documentSearchPresentation = DocumentSearchPresentation(initialMode: searchMode, initialScope: initialScope)
    }

    private var documentSearchActions: DocumentSearchActions {
        let clearHighlights: (() -> Void)? = editorModel.hasDocumentSearchHighlights
            ? { editorModel.clearDocumentSearchHighlights() } : nil
        return DocumentSearchActions(show: showDocumentSearch, showReplacementSets: showReplacementSets,
                                     clearHighlights: clearHighlights)
    }

    private func showReplacementSets() {
        let ranges = editorModel.selectedRanges
        let selection = ranges.count == 1 && ranges[0].length > 0 ? ranges[0] : nil
        if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
        replacementSetPresentation = ReplacementSetPresentation(selection: selection, source: document.text)
    }

    private func replacementSetSheet(_ presentation: ReplacementSetPresentation) -> some View {
        ReplacementSetSheet(source: document.text, selectedRange: presentation.selection,
            selectionSource: presentation.source, canApply: canEditDocument,
            dialect: documentContext.markdownDialect, onApply: { plan in
                canEditDocument && MarkdownTextFormat.identicalText(document.text, plan.source) &&
                    editorModel.applyReplacementSet(plan)
            }, onHighlight: { expectedSource, ranges in
                MarkdownTextFormat.identicalText(document.text, expectedSource) &&
                    editorModel.showDocumentSearchHighlights(ranges, expectedSource: expectedSource)
            })
    }

    private func documentSearchSheet(_ presentation: DocumentSearchPresentation) -> some View {
        // 一致を選ぶと選択範囲が変わるため、次の一致は最新の選択範囲から求める。
        EditorSelectionReader(selection: editorModel.selectionState) { selection in
            RegexSearchSheet(source: document.text, selectedRange: selection,
                             initialScope: presentation.initialScope, canReplace: canEditDocument,
                             initialMode: presentation.initialMode,
                             isHighlighting: editorModel.hasDocumentSearchHighlights,
                             onSelect: selectSearchResult, onReplace: replaceSearchResult,
                             onHighlight: highlightSearchResults,
                             onClearHighlights: { editorModel.clearDocumentSearchHighlights() })
        }
    }

    private func selectSearchResult(_ range: NSRange, source: String) {
        let origin = currentNavigationPoint
        guard MarkdownTextFormat.identicalText(document.text, source),
              editorModel.selectDocumentSearchResult(range, expectedSource: source) else { return }
        let destination = NavigationPoint(documentURL: fileURL, utf16Location: range.location)
        navigationHistory.recordJump(from: origin, to: destination)
    }

    private func replaceSearchResult(_ edit: MarkdownEdit, source: String) -> Bool {
        canEditDocument && MarkdownTextFormat.identicalText(document.text, source) &&
            editorModel.applyRegexEdit(edit, expectedSource: source)
    }

    private func highlightSearchResults(_ ranges: [NSRange], source: String) {
        guard MarkdownTextFormat.identicalText(document.text, source) else { return }
        editorModel.showDocumentSearchHighlights(ranges, expectedSource: source)
    }

    // Opaque return types bound type-checking work for each modifier chain.
    private var navigationActionsView: some View {
        navigationView
        .focusedSceneValue(\.focusModeActions, FocusModeActions(
            isActive: focusMode.isActive, toggle: toggleFocusMode))
        .focusedSceneValue(\.markdownEditorModel, editorModel)
        .focusedSceneValue(\.documentSearchActions, documentSearchActions)
        .background {
            EditorSelectionReader(selection: editorModel.selectionState) { _ in
                Color.clear.focusedSceneValue(\.editorSelectedRanges, editorModel.selectionState.selectedRanges)
            }
        }
        .focusedSceneValue(\.goToLineAction) { showingGoToLine = true }
        .focusedSceneValue(\.goToHeadingAction) { showingGoToHeading = true }
        .focusedSceneValue(\.navigationHistoryActions, NavigationHistoryActions(
            canGoBack: navigationHistory.canGoBack,
            canGoForward: navigationHistory.canGoForward,
            goBack: { goBack() }, goForward: { goForward() }
        ))
        .focusedSceneValue(\.zoomActions, ZoomActions(
            adjust: { surface, amount in settingsStore.adjustZoom(for: surface, by: amount) },
            reset: { surface in settingsStore.resetZoom(for: surface) }
        ))
    }

    private var documentActionsView: some View {
        navigationActionsView
        .focusedSceneValue(\.exportHTMLAction) { exportHTML() }
        .focusedSceneValue(\.exportPDFAction) { exportPDF() }
        .focusedSceneValue(\.exportExternalAction) { showingExternalExport = true }
        .focusedSceneValue(\.exportPortablePackageAction) { showingPortablePackage = true }
        .focusedSceneValue(\.exportWorkspaceBatchAction) { showingBatchExport = true }
        .focusedSceneValue(\.pageSetupAction) { pageSetup() }
        .focusedSceneValue(\.printDocumentAction) { showingPrintSettings = true }
        .focusedSceneValue(\.copyRichAction) { copyRichSelection() }
        .focusedSceneValue(\.exportPlainTextAction) { showingPlainExport = true }
        .focusedSceneValue(\.openQuickFileAction) { showingQuickOpen = true }
        .focusedSceneValue(\.searchWorkspaceAction) { showingWorkspaceSearch = true }
        .focusedSceneValue(\.replaceWorkspaceAction) { showingWorkspaceReplace = true }
        .focusedSceneValue(\.previewSearchActions,
            mode.wrappedValue == .preview ? PreviewSearchActions(
                show: { showingPreviewSearch = true },
                next: { navigatePreviewSearch(backwards: false) },
                previous: { navigatePreviewSearch(backwards: true) }
            ) : nil)
        .focusedSceneValue(\.previewUpdateActions, PreviewUpdateActions(
                isPaused: previewUpdates.state.isPaused, isStale: previewUpdates.state.isStale,
                togglePause: { togglePreviewUpdates() },
                refresh: {
                    previewUpdates.refresh(source: document.text,
                                           dialect: documentContext.markdownDialect,
                                           preferredSnapshot: analysisStore.snapshot)
                }))
        .focusedSceneValue(\.sourceSplitActions, SourceSplitActions(
            isSplit: showsSourceSplit, orientation: sourceSplitOrientation,
            toggle: toggleSourceSplit, setOrientation: setSourceSplitOrientation))
        .focusedSceneValue(\.openEncodingImportAction) { chooseEncodingImport() }
    }

    private var textFormatActions: TextFormatActions {
        let reopen: (() -> Void)? = fileURL != nil && canEditDocument ? {
            if let fileURL { showEncodingPicker(for: fileURL, isReload: true) }
        } : nil
        let reviewLoss: (() -> Void)? = encodingLoss == nil ? nil : { showingEncodingLoss = true }
        return TextFormatActions(
            format: document.format,
            encoding: document.encoding,
            canEdit: canEditDocument,
            reopen: reopen,
            reviewLoss: reviewLoss,
            setNewline: { if canEditDocument { document.format.newline = $0 } },
            setBOM: { if canEditDocument { document.format.hasUTF8BOM = $0 } }
        )
    }

    private var editingActionsView: some View {
        let importRichText: (() -> Void)? = canEditDocument ? { showingRichImport = true } : nil
        let editing = DocumentEditingActions(isReadOnly: isReadOnly,
            canToggle: !workspaceStore.isDocumentLocked(fileURL), toggle: toggleReadOnly)
        return documentActionsView
            .focusedSceneValue(\.documentEditingActions, editing)
            .focusedSceneValue(\.importRichTextAction, importRichText)
            .focusedSceneValue(\.textFormatActions, textFormatActions)
    }

    private var sheetView: some View {
        editingActionsView
            .overlay {
                if documentOperationRunning {
                    VStack(spacing: 12) {
                        ProgressView("処理中…")
                        Button("中止") { documentOperation?.cancel() }
                    }
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .contain)
                }
            }
            .onDisappear { documentOperation?.cancel() }
            // macOS 14・15は左右のペインで1枚の不透明な帯、macOS 26以降はシステムのLiquid Glassにする。
            .modifier(WorkspaceToolbarBackgroundModifier())
        .sheet(isPresented: $showingGitHistory) {
            if let fileURL { GitHistorySheet(fileURL: fileURL) }
        }
        .sheet(isPresented: $showingGitCommit) {
            if let fileURL {
                GitCommitSheet(fileURL: fileURL) { url in
                    Task {
                        do { try await openDocument(at: url) }
                        catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                    }
                }
            }
        }
        .sheet(isPresented: $showingCloudStatus) {
            if let fileURL {
                CloudFileStatusSheet(fileURL: fileURL, source: $document.text,
                                     canEdit: { canEditDocument }) { selected, expected in
                    guard canEditDocument, document.text == expected else { return false }
                    if editorModel.hasActiveEditor {
                        let range = NSRange(location: 0, length: (expected as NSString).length)
                        return editorModel.applyRegexEdit(MarkdownEdit(range: range,
                            replacement: selected, selection: NSRange(location: 0, length: 0)),
                            expectedSource: expected)
                    }
                    replaceTextWithUndo(selected, actionName: String(localized: "競合版を採用"))
                    return true
                }
            }
        }
        .sheet(isPresented: $showingPublication) {
            PublicationSheet(source: $document.text, documentURL: fileURL)
        }
        .sheet(isPresented: $showingCollaboration) {
            if !isReadOnly {
                CollaborationSheet(session: collaboration, editorModel: editorModel,
                                   source: editableDocument.text,
                                   documentTitle: fileURL?.lastPathComponent ?? String(localized: "無題"))
            }
        }
        .sheet(isPresented: $showingAISuggestion) {
            AISuggestionSheet(editorModel: editorModel, source: $document.text, canApply: { canEditDocument })
        }
        .sheet(isPresented: $showingGoToLine) {
            let index = MarkdownLineIndex(document.text)
            GoToLineSheet(lineCount: index.lineCount,
                          initialLine: index.line(containingUTF16Offset: editorModel.selectedRange.location)) { line in
                goToLine(line)
            }
        }
        .sheet(isPresented: $showingPrintSettings, onDismiss: {
            guard printRequested else { return }
            printRequested = false
            printDocument()
        }) {
            MarkdownPrintSettingsSheet(settings: printSettings, paperSize: printInfo.paperSize) { settings in
                printSettings = settings
                printRequested = true
            }
        }
        .sheet(isPresented: $showingPlainExport, onDismiss: {
            guard plainExportRequested else { return }
            plainExportRequested = false
            exportPlainText()
        }) {
            MarkdownPlainTextExportSheet(options: plainOptions) { options in
                plainOptions = options
                plainExportRequested = true
            }
        }
        .sheet(isPresented: $showingExternalExport) {
            ExternalConversionSheet(markdown: document.text, documentURL: fileURL,
                dialect: settingsStore.markdownDialect(for: fileURL))
        }
        .sheet(isPresented: $showingRichImport) {
            RichTextImportSheet(currentText: $document.text) { imported, expected in
                guard canEditDocument, document.text == expected else { return false }
                if editorModel.hasActiveEditor {
                    let range = NSRange(location: 0, length: (expected as NSString).length)
                    let edit = MarkdownEdit(range: range, replacement: imported,
                        selection: NSRange(location: 0, length: 0))
                    return editorModel.applyRegexEdit(edit, expectedSource: expected)
                }
                replaceTextWithUndo(imported, actionName: String(localized: "HTML・RTFを取り込む"))
                return true
            }
        }
        .sheet(isPresented: $showingPortablePackage) {
            PortablePackageSheet(source: document.text, documentURL: fileURL,
                                 dialect: settingsStore.markdownDialect(for: fileURL))
        }
        .sheet(isPresented: $showingBatchExport) { WorkspaceBatchExportSheet() }
        .sheet(item: $exportFormat, onDismiss: {
            guard let request = pendingExport else { return }
            pendingExport = nil
            switch request.0 {
            case .html: saveHTML(preset: request.1)
            case .pdf: savePDF(preset: request.1)
            }
        }) { format in
            MarkdownExportPresetSheet(format: format) { preset in
                pendingExport = (format, preset)
            }
        }
        .sheet(isPresented: $showingQuickOpen) {
            WorkspaceQuickOpenSheet { url in
                Task {
                    do { try await openDocument(at: url) }
                    catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                }
            }
        }
        .sheet(isPresented: $showingWorkspaceSearch) {
            WorkspaceSearchSheet { result in openWorkspaceSearchResult(result) }
        }
        .sheet(isPresented: $showingWorkspaceReplace) {
            WorkspaceReplaceSheet(currentDocumentURL: fileURL) {
                workspaceStore.refresh(force: true)
            }
        }
        .sheet(isPresented: $showingAttachmentAudit) {
            if let root = workspaceStore.rootURL {
                WorkspaceAttachmentAuditSheet(root: root) { url in
                    Task {
                        do { try await openDocument(at: url) }
                        catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                    }
                }
            }
        }
        .sheet(isPresented: $showingSnapshotHistory) {
            if let fileURL {
                WorkspaceSnapshotHistorySheet(documentURL: fileURL,
                    currentText: $document.text, canRestore: canEditDocument) { restored, expected in
                    guard canEditDocument, document.text == expected else { return false }
                    if editorModel.hasActiveEditor {
                        let range = NSRange(location: 0, length: (expected as NSString).length)
                        let edit = MarkdownEdit(range: range, replacement: restored,
                            selection: NSRange(location: 0, length: 0))
                        return editorModel.applyRegexEdit(edit, expectedSource: expected)
                    }
                    replaceTextWithUndo(restored, actionName: String(localized: "スナップショットを復元"))
                    return true
                }
            }
        }
        .sheet(isPresented: $showingFolderSettings) {
            if let root = workspaceStore.rootURL {
                FolderEditorSettingsView(settingsStore: settingsStore, folderURL: root)
            }
        }
        .sheet(isPresented: $showingPreviewSearch) {
            // 検索語の変更と同時に古い一致位置を消し、直後の移動で設定した位置を残す。
            PreviewSearchSheet(query: Binding(get: { previewSearchQuery }, set: { query in
                                   guard query != previewSearchQuery else { return }
                                   previewSearchQuery = query
                                   previewSearchRange = nil
                               }),
                               caseSensitive: $previewSearchCaseSensitive,
                               source: document.text,
                               selectedLocation: previewSearchRange?.location,
                               onNavigate: navigatePreviewMatch)
        }
        .sheet(item: $fileAction) { action in
            if let root = workspaceStore.rootURL {
                WorkspaceFileOperationSheet(action: action, rootURL: root,
                                            currentDocumentURL: fileURL) {
                    workspaceStore.refresh(force: true)
                }
            }
        }
        .sheet(item: $encodingImport, onDismiss: {
            if let reloadedFileURL, reloadedFileURL == fileURL {
                showingMixedNewlinePrompt = settingsStore.shouldAskAboutMixedNewlines(in: document.format, at: reloadedFileURL)
            }
            reloadedFileURL = nil
        }) { input in
            if input.isReload {
                MarkdownEncodingPicker(sourceData: input.data, initialEncoding: document.encoding, isReload: true,
                    onOpen: { reloaded in
                        if fileURL == input.url, canEditDocument {
                            document = reloaded
                            reloadedFileURL = input.url
                        }
                        encodingImport = nil
                    }, onCancel: { encodingImport = nil })
            } else {
                MarkdownEncodingImportSheet(sourceURL: input.url, sourceData: input.data) { url in
                    Task {
                        do { try await openDocument(at: url) }
                        catch { errorQueue.present(.encodingImport(error.localizedDescription)) }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEncodingLoss) {
            MarkdownEncodingLossSheet(loss: encodingLoss, isLocked: !canEditDocument,
                                      onResolve: resolveEncodingLoss)
        }
        .sheet(isPresented: $showingGoToHeading) {
            GoToHeadingSheet(entries: currentAnalysisSnapshot?.outlineEntries ?? []) {
                navigate(to: $0)
            }
        }
        .sheet(item: $documentSearchPresentation) { presentation in
            documentSearchSheet(presentation)
        }
        .sheet(item: $replacementSetPresentation) { presentation in
            replacementSetSheet(presentation)
        }
        .sheet(isPresented: $showingLinkDiagnostics) {
            LinkDiagnosticsSheet(diagnostics: linkDiagnostics, isChecking: isCheckingLinks,
                                 externalChecks: externalLinkChecks,
                                 isCheckingExternal: isCheckingExternalLinks,
                                 source: document.text,
                                 onCheckExternal: checkExternalLinks,
                                 onSelect: { range in
                                     showingLinkDiagnostics = false
                                     if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                                     navigate(to: range.location)
                                 })
                .onDisappear {
                    externalLinkTask?.cancel()
                    isCheckingExternalLinks = false
                }
        }
        .sheet(isPresented: $showingMarkdownLint) {
            MarkdownLintSheet(diagnostics: markdownLintDiagnostics,
                              isChecking: isCheckingMarkdownLint,
                              source: document.text,
                              disabledRules: settingsStore.app.disabledLintRules ?? [],
                              onToggleRule: { rule, isEnabled in
                                  var settings = settingsStore.app
                                  var disabled = settings.disabledLintRules ?? []
                                  if isEnabled { disabled.remove(rule) } else { disabled.insert(rule) }
                                  settings.disabledLintRules = disabled
                                  settingsStore.setAppSettings(settings)
                                  checkMarkdownLint()
                              }, onSelect: { diagnostic in
                                  showingMarkdownLint = false
                                  if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                                  navigate(to: diagnostic.sourceRange.location)
                              })
        }
        .sheet(isPresented: $showingWorkspaceTags) {
            if let root = workspaceStore.rootURL {
                WorkspaceTagsSheet(root: root, nodes: workspaceStore.nodes,
                                   isTruncated: workspaceStore.isTruncated,
                                   loadOpenBuffers: {
                                       try workspaceStore.openBufferSnapshots(under: root)
                                   }, onOpen: { url in
                                       showingWorkspaceTags = false
                                       Task {
                                           do { try await openDocument(at: url) }
                                           catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                                       }
                                   })
            }
        }
        .sheet(isPresented: $showingBacklinks) {
            if let root = workspaceStore.rootURL, let target = fileURL {
                WorkspaceBacklinksSheet(root: root, targetURL: target,
                    nodes: workspaceStore.nodes, isTruncated: workspaceStore.isTruncated,
                    loadOpenBuffers: {
                        try workspaceStore.openBufferSnapshots(under: root)
                    }, onOpen: { backlink in
                        showingBacklinks = false
                        if backlink.sourceURL.resolvingSymlinksInPath().standardizedFileURL ==
                            target.resolvingSymlinksInPath().standardizedFileURL {
                            if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                            navigate(to: backlink.sourceRange.location)
                        } else {
                            documentLinkNavigation.requestPosition(in: backlink.sourceURL,
                                range: backlink.sourceRange)
                            Task {
                                do { try await openDocument(at: backlink.sourceURL) }
                                catch {
                                    documentLinkNavigation.cancelPosition(for: backlink.sourceURL)
                                    errorQueue.present(.workspaceOpen(error.localizedDescription))
                                }
                            }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingWikiLinks) {
            if workspaceStore.rootURL != nil, let fileURL {
                WorkspaceWikiLinkSheet(index: workspaceStore.quickOpenIndex,
                    documentURL: fileURL, source: document.text,
                    selection: wikiSelection, onApply: { edit, expectedSource in
                        guard canEditDocument, document.text == expectedSource else { return false }
                        if editorModel.hasActiveEditor {
                            return editorModel.applyRegexEdit(edit, expectedSource: expectedSource)
                        }
                        replaceTextWithUndo(edit.applying(to: expectedSource),
                                            actionName: String(localized: "Wikiリンクを変更"))
                        return true
                    }, onOpen: { url in
                        if url.resolvingSymlinksInPath().standardizedFileURL ==
                            fileURL.resolvingSymlinksInPath().standardizedFileURL { return }
                        Task {
                            do { try await openDocument(at: url) }
                            catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingDailyNote) {
            if let root = workspaceStore.rootURL {
                WorkspaceDailyNoteSheet(root: root) { url in
                    workspaceStore.refresh(force: true)
                    Task {
                        do { try await openDocument(at: url) }
                        catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                    }
                }
            }
        }
        .sheet(isPresented: $showingWorkspaceTasks) {
            if let root = workspaceStore.rootURL {
                WorkspaceTaskSheet(root: root, nodes: workspaceStore.nodes,
                    isTruncated: workspaceStore.isTruncated,
                    loadOpenBuffers: {
                        try workspaceStore.openBufferSnapshots(under: root)
                    }, canToggle: { task in
                        !workspaceStore.isDocumentReadOnly(task.sourceURL)
                    }, onToggle: { task in
                        guard !workspaceStore.isDocumentReadOnly(task.sourceURL) else { return }
                        if task.sourceURL.resolvingSymlinksInPath().standardizedFileURL ==
                            fileURL?.resolvingSymlinksInPath().standardizedFileURL {
                            applyWorkspaceTask(task)
                        } else {
                            documentLinkNavigation.requestTaskToggle(task)
                            Task {
                                do { try await openDocument(at: task.sourceURL) }
                                catch {
                                    documentLinkNavigation.cancelTaskToggle(for: task.sourceURL)
                                    errorQueue.present(.workspaceOpen(error.localizedDescription))
                                }
                            }
                        }
                    }, onOpen: { task in
                        if task.sourceURL.resolvingSymlinksInPath().standardizedFileURL ==
                            fileURL?.resolvingSymlinksInPath().standardizedFileURL {
                            if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                            navigate(to: task.sourceLocation)
                        } else {
                            documentLinkNavigation.requestPosition(in: task.sourceURL,
                                range: NSRange(location: task.sourceLocation, length: 0))
                            Task {
                                do { try await openDocument(at: task.sourceURL) }
                                catch {
                                    documentLinkNavigation.cancelPosition(for: task.sourceURL)
                                    errorQueue.present(.workspaceOpen(error.localizedDescription))
                                }
                            }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingLinkGraph) {
            if let root = workspaceStore.rootURL {
                WorkspaceLinkGraphSheet(root: root, focusURL: fileURL,
                    nodes: workspaceStore.nodes,
                    isTruncated: workspaceStore.isTruncated,
                    loadOpenBuffers: {
                        try workspaceStore.openBufferSnapshots(under: root)
                    }, onOpen: { url in
                        guard url.resolvingSymlinksInPath().standardizedFileURL !=
                            fileURL?.resolvingSymlinksInPath().standardizedFileURL else { return }
                        Task {
                            do { try await openDocument(at: url) }
                            catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingNoteSplit) {
            if let root = workspaceStore.rootURL, let fileURL,
               let headingLocation = splitHeadingLocation {
                WorkspaceNoteSplitSheet(root: root, sourceURL: fileURL,
                    source: document.text, headingLocation: headingLocation,
                    workspaceDocuments: workspaceStore.quickOpenIndex.rankedDocumentURLs,
                    onCreate: { plan, destination, expectedSource in
                        guard canEditDocument, document.text == expectedSource else {
                            throw WorkspaceNoteOperationError.sourceChanged
                        }
                        return try WorkspaceNoteOperations.applySplit(plan,
                            destinationURL: destination, root: root) {
                            if editorModel.hasActiveEditor {
                                return editorModel.applyRegexEdit(plan.sourceEdit,
                                    expectedSource: expectedSource)
                            }
                            replaceTextWithUndo(plan.sourceEdit.applying(to: expectedSource),
                                                actionName: String(localized: "セクションを分割"))
                            return true
                        }
                    }, onOpen: { url in
                        workspaceStore.refresh(force: true)
                        Task {
                            do { try await openDocument(at: url) }
                            catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingNoteMerge) {
            if let root = workspaceStore.rootURL {
                WorkspaceNoteMergeSheet(root: root, index: workspaceStore.quickOpenIndex,
                    loadOpenBuffers: {
                        try workspaceStore.openBufferSnapshots(under: root)
                    }, onOpen: { url in
                        workspaceStore.refresh(force: true)
                        Task {
                            do { try await openDocument(at: url) }
                            catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                        }
                    })
            }
        }
        .sheet(isPresented: $showingNamedLayouts) {
            if let root = workspaceStore.rootURL {
                WorkspaceNamedLayoutSheet(root: root,
                    current: WorkspaceNamedLayout.capture(name: "", root: root,
                        openDocuments: workspaceStore.openDocumentURLs,
                        activeDocument: fileURL, mode: mode.wrappedValue,
                        sidebarTab: sidebarTab.rawValue,
                        sidebarVisible: (focusMode.savedSidebarVisibility ?? sidebarVisibility) != .detailOnly,
                        splitRatio: splitRatio, splitOrientation: splitOrientation,
                        previewFirst: previewFirst),
                    onApply: applyNamedLayout)
            }
        }
        .sheet(isPresented: $showingFrontMatterProperties) {
            FrontMatterPropertiesSheet(source: document.text,
                canEdit: canEditDocument) { edit, expectedSource in
                    guard canEditDocument, document.text == expectedSource else { return false }
                    if editorModel.hasActiveEditor {
                        return editorModel.applyRegexEdit(edit, expectedSource: expectedSource)
                    }
                    replaceTextWithUndo(edit.applying(to: expectedSource),
                                        actionName: String(localized: "文書プロパティを変更"))
                    return true
                }
        }
        .sheet(isPresented: $showingTerminology) {
            TerminologySheet(issues: terminologyIssues, isChecking: isCheckingTerminology,
                             source: terminologySource, canReplace: canEditDocument && editorModel.canExecuteCommand,
                             hasEntries: !(settingsStore.app.terminologyEntries ?? []).isEmpty,
                             onSelect: { issue in
                                 showingTerminology = false
                                 if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                                 navigate(to: issue.range.location)
                             }, onReplace: { issue in
                                 guard canEditDocument, document.text == terminologySource,
                                       let edit = issue.replacement(in: terminologySource) else { return false }
                                 return editorModel.applyRegexEdit(edit, expectedSource: terminologySource)
                             })
                .onDisappear {
                    terminologyTask?.cancel()
                    terminologyTask = nil
                    isCheckingTerminology = false
                }
        }
        .sheet(isPresented: $showingAutoFormat) {
            MarkdownAutoFormatSheet(source: document.text,
                                    selectedRange: editorModel.selectedRange) { plan in
                guard canEditDocument, document.text == plan.source else { return false }
                if editorModel.hasActiveEditor {
                    return editorModel.applyRegexEdit(plan.edit, expectedSource: plan.source)
                }
                replaceTextWithUndo(plan.edit.applying(to: plan.source), actionName: String(localized: "Markdownを自動整形"))
                return true
            }
        }
    }

    private func dismissPresentedError() {
        errorQueue.dismiss()
        // Show the next failure after this alert has gone, so it is presented as a new alert.
        DispatchQueue.main.async { errorQueue.advance() }
    }

    private var alertView: some View {
        sheetView
        // One alert for every failure, so two failures never compete for presentation (#29).
        // A failure that arrives while another is shown waits for it to be dismissed (#61).
        .alert(errorQueue.current?.title ?? "", isPresented: Binding(
            get: { errorQueue.current != nil },
            set: { if !$0 { dismissPresentedError() } }
        ), presenting: errorQueue.current) { _ in
            // Dismissing goes only through the binding, so one alert is never dismissed twice.
            Button("OK") {}
                .keyboardShortcut(.defaultAction)
        } message: { error in
            Text(error.message)
        }
        .modifier(WorkspaceStoreErrorReceiver(store: workspaceStore) { errorQueue.present($0) })
        .sheet(item: $editorModel.linkDraft) { draft in
            LinkEditorSheet(draft: draft, documentContext: documentContext,
                            analysis: currentAnalysisSnapshot?.analysis,
                            onSave: { label, destination, title in
                                editorModel.commitLink(label: label, destination: destination, title: title)
                            }, onSaveReference: { label, referenceID in
                                editorModel.commitReferenceLink(label: label, referenceID: referenceID)
                            }, onAttach: { label, url, mode in
                                let context = documentContext
                                try await AttachmentInsertionService.insert(label: label,
                                    fileURL: url, mode: mode, context: context,
                                    model: editorModel, currentContext: { documentContext })
                            })
        }
        .sheet(item: $editorModel.imageDraft) { draft in
            ImageEditorSheet(draft: draft, documentContext: documentContext) { alt, input, title, width, transform in
                try await insertImage(alt: alt, input: input, title: title,
                                      width: width, transform: transform)
            }
        }
        .sheet(item: $editorModel.tableDraft) { _ in
            TableInsertionSheet { rows, columns in
                editorModel.commitTable(rows: rows, columns: columns)
            }
        }
        .sheet(item: $editorModel.tableGridDraft) { draft in
            TableGridSheet(draft: draft) { header, rows, alignments in
                editorModel.commitTableGrid(header: header, rows: rows, alignments: alignments)
            }
        }
        .sheet(isPresented: $editorModel.showingSnippetPicker) {
            SnippetPickerView(snippets: editorModel.snippets) { snippet in
                editorModel.insertSnippet(snippet)
            }
        }
        .sheet(item: $editorModel.unicodeInsertionDraft) { draft in
            EditorUnicodeInsertionSheet { scalar in
                canEditDocument && editorModel.commitUnicodeInsertion(scalar, draft: draft)
            }
        }
        .sheet(item: $editorModel.lineSortDraft) { draft in
            EditorLineSortSheet(draft: draft) { edit in
                canEditDocument && editorModel.commitLineSort(edit, draft: draft)
            }
        }
        .sheet(isPresented: $editorModel.showingCommandPalette, onDismiss: {
            let command = deferredPaletteCommand
            deferredPaletteCommand = nil
            command?.perform(on: editorModel)
        }) {
            CommandPaletteView(model: editorModel) { deferredPaletteCommand = $0 }
        }
        .alert("先に書類を保存", isPresented: $pasteNeedsSave) {
            Button("キャンセル", role: .cancel) { pasteNeedsSave = false }
            Button("保存…") {
                pasteNeedsSave = false
                NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil)
            }
            .keyboardShortcut(.defaultAction)
        } message: {
            Text("画像を貼り付けるには保存先が必要です。書類を保存した後、もう一度貼り付けてください。")
        }
    }

    private var lifecycleView: some View {
        alertView
        .onAppear {
            if !workspaceViewActive {
                workspaceViewActive = true
                sessionMode.open(opening: openingMode, usesSavedMode: opensWithSavedMode)
                if let fileURL {
                    layoutActivation.finishOpening(fileURL)
                    workspaceStore.registerOpenDocument(fileURL)
                    registerOpenBuffer(for: fileURL)
                }
                restorePosition(for: fileURL)
            }
            analysisStore.update(source: document.text,
                                 dialect: settingsStore.markdownDialect(for: fileURL))
            if sessionBaseline == nil { sessionBaseline = WritingSessionBaseline(text: document.text) }
            if let fileURL, let sessionBaseline {
                settingsStore.ensureWritingSession(for: fileURL, baseline: sessionBaseline)
            }
            updateCharacterCounts(snapshot: currentAnalysisSnapshot, selections: editorModel.selectedRanges)
            receivePendingDocumentLink()
            receivePendingSearchPosition()
            workspaceStore.refresh()
            monitorCloudDocument(fileURL)
            refreshCloudStatus()
            if let fileURL {
                settingsStore.migrateLegacyMode(legacyMode, for: fileURL)
            } else {
                unsavedMode = legacyMode.flatMap(EditorMode.init(rawValue:)) ?? settingsStore.app.defaultMode
            }
            legacyMode = nil
            receivePendingExternalLocation()
            receivePendingWorkspaceTask()
        }
        .onChange(of: externalConfiguration, initial: true) { _, configuration in
            guard let configuration else { return }
            if configuration.showingWorkspace {
                sidebarTab = .files
                sidebarVisibility = .all
            }
            if let location = configuration.editorLocation { applyExternalLocation(location) }
        }
        .onDisappear {
            savePosition(for: fileURL)
            detachedPreview.close()
            collaboration.stop()
            if workspaceViewActive {
                if let fileURL {
                    workspaceStore.unregisterOpenDocument(fileURL)
                    workspaceStore.unregisterOpenBuffer(id: openBufferID, url: fileURL)
                }
                workspaceViewActive = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshCloudStatus()
            workspaceStore.refreshIfRootUnavailable()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            // 取り外したディスクが戻ったら、読めなかったワークスペースを読み直す。
            workspaceStore.refreshIfRootUnavailable()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { _ in
            if let pendingCollaborativeText { applyCollaborativeText(pendingCollaborativeText) }
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorTextView.collaborativeReadinessNotification)) { notification in
            guard let textView = notification.object as? EditorTextView,
                  textView === editorModel.textView else { return }
            if let pendingCollaborativeText { applyCollaborativeText(pendingCollaborativeText) }
        }
        .onChange(of: workspaceStore.isDocumentLocked(fileURL)) { _, isLocked in
            if !isLocked, let pendingCollaborativeText { applyCollaborativeText(pendingCollaborativeText) }
        }
        .onChange(of: isReadOnly) { _, readOnly in
            guard readOnly else { return }
            collaboration.stop()
            pendingCollaborativeText = nil
            showingCollaboration = false
        }
        .onChange(of: editorModel.hasActiveEditor) { _, _ in
            if let pendingCollaborativeText { applyCollaborativeText(pendingCollaborativeText) }
        }
        .onReceive(editorModel.viewportState.$viewport.map { _ in editorModel.scrollOrigin }
            .removeDuplicates().dropFirst()) { _ in schedulePositionSave() }
    }

    private var documentChangesView: some View {
        lifecycleView
        .onChange(of: fileURL) { oldURL, newURL in
            selectedFileURL = nil
            if oldURL != nil, oldURL != newURL { collaboration.stop() }
            monitorCloudDocument(newURL)
            refreshCloudStatus()
            detachedPreview.updateDocumentURL(newURL)
            // A pending save captured the old URL; it would recreate state under that path
            // after moveDocumentState below. Save the latest position now instead.
            transientState.positionSaveTask?.cancel()
            transientState.positionSaveTask = nil
            savePosition(for: oldURL)
            if workspaceViewActive {
                if let oldURL {
                    workspaceStore.unregisterOpenDocument(oldURL)
                    workspaceStore.unregisterOpenBuffer(id: openBufferID, url: oldURL)
                }
                if let newURL {
                    workspaceStore.registerOpenDocument(newURL)
                    registerOpenBuffer(for: newURL)
                }
            }
            navigationHistory.moveDocument(from: oldURL, to: newURL)
            transientState.synchronizedBlockID = nil
            if showingLinkDiagnostics { checkLinks() }
            if showingMarkdownLint { checkMarkdownLint() }
            if showingTerminology { checkTerminology() }
            switch (oldURL, newURL) {
            case let (oldURL?, newURL?):
                settingsStore.moveDocumentState(from: oldURL, to: newURL)
                WorkspaceSnapshotStore.appSupport.remapMovedDocument(from: oldURL, to: newURL)
            case let (nil, newURL?):
                if !settingsStore.hasDocumentState(for: newURL) {
                    settingsStore.setMode(unsavedMode, for: newURL)
                }
                settingsStore.ensureWritingSession(for: newURL,
                    baseline: sessionBaseline ?? WritingSessionBaseline(text: document.text))
                if let unsavedSessionCount,
                   settingsStore.displayState(for: newURL)?.sessionBaselineCount == nil {
                    settingsStore.setWritingSessionCount(unsavedSessionCount, for: newURL)
                }
            case let (oldURL?, nil):
                unsavedMode = settingsStore.mode(for: oldURL)
            case (nil, nil):
                break
            }
            restorePosition(for: newURL)
            receivePendingExternalLocation()
            receivePendingWorkspaceTask()
        }
        .onChange(of: MarkdownSourceText(document.text)) { _, source in
            let newText = source.text
            if let fileURL { workspaceStore.openBufferDidChange(for: fileURL) }
            collaboration.localChange(newText)
            previewUpdates.sourceChanged()
            analysisStore.update(source: newText,
                                 dialect: settingsStore.markdownDialect(for: fileURL))
            updateCharacterCounts(snapshot: currentAnalysisSnapshot, selections: editorModel.selectedRanges)
            previewSearchRange = nil
            transientState.synchronizedBlockID = nil
            if showingLinkDiagnostics { checkLinks() }
            if showingMarkdownLint { checkMarkdownLint() }
            if showingTerminology { checkTerminology() }
        }
        .task(id: DocumentSaveWarnings.Input(document: document)) { await checkSaveWarnings() }
        .onChange(of: MarkdownSourceText(collaboration.currentText)) { _, source in
            applyCollaborativeText(source.text)
        }
        .onChange(of: settingsStore.app.terminologyEntries) { _, _ in
            if showingTerminology { checkTerminology() }
        }
        .onChange(of: settingsStore.app.terminologyOptions) { _, _ in
            if showingTerminology { checkTerminology() }
        }
        .onChange(of: settingsStore.markdownDialect(for: fileURL)) { _, dialect in
            analysisStore.update(source: document.text, dialect: dialect)
            updateCharacterCounts(snapshot: currentAnalysisSnapshot, selections: editorModel.selectedRanges)
            previewUpdates.resume()
        }
    }

    private var searchHighlightChangesView: some View {
        let source: MarkdownSourceText? = editorModel.hasDocumentSearchHighlights
            ? MarkdownSourceText(document.text) : nil
        return documentChangesView.onChange(of: source) { _, source in
            if let source { editorModel.invalidateDocumentSearchHighlights(for: source.text) }
        }
    }

    private var statisticsUpdatesView: some View {
        let baselineRequest = sessionCountRequest
        let sizeInput = statisticsPreferences.statusFields.contains(.fileSize)
            ? MarkdownDocument.FileSizeInput(document: document) : nil
        return searchHighlightChangesView
            .onChange(of: statisticsPreferences) { _, _ in
                updateCharacterCounts(snapshot: currentAnalysisSnapshot, selections: editorModel.selectedRanges)
            }
            .task(id: baselineRequest) { await countSessionBaseline(baselineRequest) }
            .task(id: sizeInput) { await countFileSize(sizeInput) }
    }

    var body: some View {
        statisticsUpdatesView
        .background {
            MixedNewlineOpeningPrompt(document: editableDocument, fileURL: fileURL,
                                      showingPrompt: $showingMixedNewlinePrompt, isReadOnly: isReadOnly)
        }
        // Only `isEmpty` reaches the window, so typing does not compare the whole text.
        .background(WindowRestorationSetter(isRestorable: EditorWindowRestoration.isRestorable(
            fileURL: fileURL, isTextEmpty: document.text.isEmpty)))
        .onChange(of: previewSearchCaseSensitive) { _, _ in previewSearchRange = nil }
        .onReceive(editorModel.selectionState.$selectedRanges.dropFirst()) { selections in
            schedulePositionSave()
            let snapshot = currentAnalysisSnapshot
            statusStore.update(snapshot: snapshot, selections: selections)
            updateCharacterCounts(snapshot: snapshot, selections: selections)
        }
        .onChange(of: splitOrientation) { _, _ in savePosition(for: fileURL) }
        .onChange(of: previewFirst) { _, _ in savePosition(for: fileURL) }
        // savePosition also records the sidebar; it used to be saved by a 3-second timer.
        .onChange(of: sidebarTab) { _, _ in schedulePositionSave() }
        .onChange(of: sidebarVisibility) { _, _ in schedulePositionSave() }
        .onChange(of: analysisStore.snapshot.map { MarkdownSourceText($0.source) }) { _, _ in
            receiveCompletedAnalysis()
        }
        .onChange(of: analysisStore.snapshot?.dialect) { _, _ in
            receiveCompletedAnalysis()
        }
        .onChange(of: documentLinkNavigation.pending) { _, _ in
            receivePendingDocumentLink()
        }
        .onChange(of: documentLinkNavigation.pendingPosition) { _, _ in
            receivePendingSearchPosition()
        }
        .onChange(of: documentLinkNavigation.pendingExternalLocations) { _, _ in
            receivePendingExternalLocation()
        }
        .onChange(of: documentLinkNavigation.pendingTaskToggle) { _, _ in
            receivePendingWorkspaceTask()
        }
        .onChange(of: layoutActivation.event?.id) { _, _ in
            guard let fileURL, let layout = layoutActivation.layout(for: fileURL) else { return }
            layoutActivation.finishOpening(fileURL)
            applyNamedLayoutState(layout)
        }
        .onDisappear {
            transientState.positionSaveTask?.cancel()
            cloudMonitor?.stop()
            cloudMonitor = nil
            analysisStore.cancel()
        }
    }

    @ViewBuilder
    private var editorContent: some View {
        if mode.wrappedValue == .preview {
            previewPane(synchronizesScroll: false)
        } else {
            editingSurface
        }
    }

    private var editingSurface: some View {
        GeometryReader { geometry in
            let showsPreview = mode.wrappedValue == .split
            let horizontal = splitOrientation == .sideBySide
            let total = horizontal ? geometry.size.width : geometry.size.height
            let minimum: CGFloat = horizontal ? 280 : 180
            let extent = EditorSplitSizing.editorExtent(total: total, ratio: splitRatio, minimum: minimum)
            let layout = splitLayout(horizontal: horizontal)
            layout {
                if showsPreview && previewFirst {
                    splitPreview(horizontal: horizontal)
                    splitDivider(total: total, minimum: minimum, horizontal: horizontal)
                }
                sourceEditor.frame(width: showsPreview && horizontal ? extent : nil,
                                   height: showsPreview && !horizontal ? extent : nil)
                if showsPreview && !previewFirst {
                    splitDivider(total: total, minimum: minimum, horizontal: horizontal)
                    splitPreview(horizontal: horizontal)
                }
            }
        }
    }

    private func splitLayout(horizontal: Bool) -> AnyLayout {
        horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
    }

    private func splitPreview(horizontal: Bool) -> some View {
        previewPane(synchronizesScroll: true)
            .frame(maxWidth: horizontal ? .infinity : nil, maxHeight: horizontal ? nil : .infinity)
    }

    private func previewPane(synchronizesScroll: Bool) -> some View {
        let selectedSnapshot = previewUpdates.state.isPaused
            ? previewUpdates.snapshot ?? analysisStore.snapshot : analysisStore.snapshot
        let presentation = PreviewPresentation(snapshot: selectedSnapshot,
            requestedSource: previewUpdates.state.displayedSource ?? document.text,
            currentSource: document.text, dialect: documentContext.markdownDialect)
        let displayedSource = presentation.source
        let isCurrent = presentation.isCurrent
        let taskAction: ((Int) -> Void)? = isCurrent ? previewTaskAction : nil
        let headingAction: ((String) -> Void)? = isCurrent
            ? { fragment in navigateToHeading(fragment) } : nil
        // Keep the structured scroll view mounted even while source actions are stale.
        let scrollAction: ((Int) -> Void)? = synchronizesScroll
            ? { blockID in if isCurrent { synchronizeEditor(to: blockID) } } : nil
        let revealAction: ((NSRange) -> Void)? = { range in
            if isCurrent { revealSource(range) }
        }
        let preview = MarkdownPreview(
            markdown: displayedSource, documentContext: documentContext,
            onToggleTask: taskAction, snapshot: presentation.snapshot, usesSharedAnalysis: true,
            navigationTarget: previewUpdates.state.isPaused && !isCurrent ? nil : previewNavigationTarget,
            searchRange: isCurrent ? previewSearchRange : nil,
            onOpenHeading: headingAction, onOpenDocument: openLinkedDocument,
            workspaceDocumentURLs: (presentation.snapshot?.containsDocumentEmbeds
                ?? displayedSource.contains("![[")) ? workspaceStore.documentURLs : [],
            workspaceContentRevisions: workspaceStore.contentRevisions,
            workspaceDiskRevision: workspaceStore.rootURL == nil ? nil : workspaceStore.fileSystemRevision,
            workspaceIndex: workspaceStore.documentIndex,
            loadWorkspaceOpenBuffers: workspaceStore.rootURL.map { root in
                { requested in try workspaceStore.openBufferSnapshots(under: root, including: requested) }
            },
            onOpenEmbeddedDocument: { url in
                Task {
                    do { try await openDocument(at: url) }
                    catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
                }
            },
            onVisibleBlockChange: scrollAction, onRevealSource: revealAction,
            showsFrontMatter: settingsStore.app.showsFrontMatterInPreview ?? false,
            formatsFrontMatter: settingsStore.app.formatsFrontMatterInPreview ?? false,
            zoom: settingsStore.zoom(for: .preview),
            loadsRemoteImages: settingsStore.app.loadsRemoteImages ?? false,
            loadsExternalLinkPreviews: settingsStore.app.loadsExternalLinkPreviews ?? false,
            theme: settingsStore.previewTheme,
            bodyWidth: settingsStore.app.previewBodyWidth ?? 900)
        return VStack(spacing: 0) {
            PreviewUpdateControls(updates: previewUpdates, source: document.text,
                                  preferredSnapshot: analysisStore.snapshot,
                                  dialect: documentContext.markdownDialect)
            preview
        }
    }

    private func splitDivider(total: CGFloat, minimum: CGFloat,
                              horizontal: Bool) -> some View {
        SplitDividerHandle(
            isVertical: horizontal,
            valueDescription: String(localized: "編集 \(Int(splitRatio * 100))%"),
            onDrag: { delta in
                if splitDragStart == nil { splitDragStart = splitRatio }
                splitRatio = EditorSplitSizing.draggedRatio(from: splitDragStart ?? splitRatio,
                    delta: delta, total: total, minimum: minimum, editorTrailing: previewFirst)
            },
            onDragEnded: {
                splitDragStart = nil
                savePosition(for: fileURL)
            },
            onReset: {
                splitDragStart = nil
                splitRatio = 0.5
                savePosition(for: fileURL)
            },
            onAdjust: { increment in
                splitRatio = EditorSplitSizing.adjustedRatio(splitRatio, increment: increment)
                savePosition(for: fileURL)
            })
        .frame(width: horizontal ? SplitDividerHandle.thickness : nil,
               height: horizontal ? nil : SplitDividerHandle.thickness)
        .help("ドラッグで大きさを調整、ダブルクリックで均等に分割")
    }

    private func savePosition(for url: URL?) {
        guard let url else { return }
        settingsStore.savePosition(for: url, selection: editorModel.selectedRange,
                                   scrollX: editorModel.scrollOrigin.x,
                                   scrollY: editorModel.scrollOrigin.y, splitRatio: splitRatio,
                                   sidebarTab: sidebarTab.rawValue,
                                   sidebarVisible: (focusMode.savedSidebarVisibility ?? sidebarVisibility) != .detailOnly,
                                   splitOrientation: splitOrientation,
                                   previewFirst: previewFirst)
    }

    private func applyNamedLayout(_ layout: WorkspaceNamedLayout) {
        guard let root = workspaceStore.rootURL else { return }
        let resolved = layout.resolveDocuments(root: root)
        for url in resolved.urls {
            settingsStore.applyWorkspaceLayout(layout, to: url)
        }
        layoutActivation.activate(layout, documents: resolved.urls)
        applyNamedLayoutState(layout)
        Task {
            var failed = resolved.missing
            for url in resolved.urls {
                do { try await openDocument(at: url) }
                catch { failed.append(url.lastPathComponent) }
            }
            if !failed.isEmpty {
                errorQueue.present(.workspaceOpen(String(localized: "開けなかった書類: \(failed.joined(separator: ", "))")))
            }
        }
    }

    private func applyNamedLayoutState(_ layout: WorkspaceNamedLayout) {
        if focusMode.isActive {
            sidebarVisibility = focusMode.toggle(sidebarVisibility: sidebarVisibility)
        }
        mode.wrappedValue = layout.mode
        sidebarTab = SidebarTab(storedValue: layout.sidebarTab) ?? .outline
        sidebarVisibility = layout.sidebarVisible ? .all : .detailOnly
        splitRatio = min(0.8, max(0.2, layout.splitRatio))
        splitOrientation = layout.splitOrientation
        previewFirst = layout.previewFirst
        savePosition(for: fileURL)
    }

    private func toggleFocusMode() {
        sidebarVisibility = focusMode.toggle(sidebarVisibility: sidebarVisibility)
        savePosition(for: fileURL)
    }

    private func restorePosition(for url: URL?) {
        guard let url, let state = settingsStore.displayState(for: url) else { return }
        if let location = state.selectionLocation {
            editorModel.restorePosition(selection: NSRange(location: location,
                                                           length: state.selectionLength ?? 0),
                                        scrollX: state.scrollX ?? 0,
                                        scrollY: state.scrollY ?? 0)
        }
        if let ratio = state.splitRatio { splitRatio = ratio }
        if let orientation = state.splitOrientation { splitOrientation = orientation }
        if let first = state.previewFirst { previewFirst = first }
        if let tab = state.sidebarTab.flatMap(SidebarTab.init(storedValue:)) { sidebarTab = tab }
        if let visible = state.sidebarVisible { sidebarVisibility = visible ? .all : .detailOnly }
    }

    private var previewTaskAction: ((Int) -> Void)? {
        guard canEditDocument, currentAnalysisSnapshot != nil else { return nil }
        return { toggleTask(at: $0) }
    }

    private var currentAnalysisSnapshot: DocumentSnapshot? {
        guard let snapshot = analysisStore.snapshot,
              snapshot.matches(source: document.text, dialect: documentContext.markdownDialect) else { return nil }
        return snapshot
    }

    private var outlineEntries: [MarkdownOutlineEntry] {
        analysisStore.snapshot?.outlineEntries ?? []
    }

    private var workspaceSidebar: some View {
        VStack(spacing: 0) {
            // Icons keep the four segments readable in a narrow sidebar; the names stay
            // available to VoiceOver and as the tooltip (#26).
            Picker("サイドバー", selection: $sidebarTab) {
                ForEach(SidebarTab.allCases, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.symbolName)
                        .labelStyle(.iconOnly)
                        .help(tab.title)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(sidebarTab.title)
            .padding(8)
            switch sidebarTab {
            case .outline: outlineSidebar
            case .inspector: contentInspectorSidebar
            case .bookmarks: bookmarksSidebar
            case .files: fileSidebar
            }
        }
    }

    private var contentInspectorSidebar: some View {
        let isReady = currentAnalysisSnapshot != nil
        // 項目の抽出は全文を走査するため、解析結果が変わった時だけ行う。
        let items = currentAnalysisSnapshot.map { snapshot in
            inspectorItemsCache.value(for: snapshot.analysis.identity) { _ in
                MarkdownContentInspector.items(in: snapshot.source, analysis: snapshot.analysis)
            }
        } ?? []
        let warnings = currentSaveWarnings?.items ?? []
        func activate(_ id: InspectorSelection, focusesEditor: Bool = true) {
            switch id {
            case let .content(itemID):
                if let item = items.first(where: { $0.id == itemID }) {
                    navigate(to: item.sourceRange.location, focusesEditor: focusesEditor)
                }
            case let .warning(warningID):
                guard let item = currentSaveWarnings?.items.first(where: { $0.id == warningID }) else { return }
                if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
                navigate(to: item.range, focusesEditor: focusesEditor)
            }
        }

        return List(selection: Binding(get: { selectedInspectorItemID }, set: { id in
            selectedInspectorItemID = id
            if let id, !ListKeyboardSelection.isPointerEvent(NSApp.currentEvent) { activate(id, focusesEditor: false) }
        })) {
            if !warnings.isEmpty {
                Section("警告") {
                    ForEach(warnings) { item in
                        let selection = InspectorSelection.warning(item.id)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(selection)
                        .accessibilityElement(children: .combine)
                        .activatesOnClick {
                            selectedInspectorItemID = selection
                            activate(selection)
                        }
                    }
                    if encodingLoss != nil {
                        Button("保存できない文字…") { showingEncodingLoss = true }
                    }
                }
            }
            Section("文書プロパティ") {
                Button("プロパティを編集…") { showingFrontMatterProperties = true }
            }
            Section("参照元") {
                Button("バックリンクを表示…") { showingBacklinks = true }
                    .disabled(fileURL == nil || !isWorkspaceReadable)
                Button("文書リンクのグラフを表示…") { showingLinkGraph = true }
                    .disabled(!isWorkspaceReadable)
            }
            Section("Wikiリンク") {
                Button("Wikiリンクを挿入・編集…") {
                    wikiSelection = editorModel.selectedRange
                    showingWikiLinks = true
                }
                .disabled(fileURL == nil || !isWorkspaceReadable || !canEditDocument)
            }
            Section("文書を整理") {
                let splitUnavailable = !isReady || fileURL == nil || !isWorkspaceReadable || !canEditDocument
                let entries = outlineEntries
                EditorSelectionReader(selection: editorModel.selectionState) { selection in
                Button("現在のセクションを分割…") {
                    guard currentAnalysisSnapshot != nil else { return }
                    splitHeadingLocation = MarkdownOutline.currentSection(
                        at: editorModel.selectedRange.location, in: outlineEntries)?.sourceRange.location
                    showingNoteSplit = splitHeadingLocation != nil
                }
                .disabled(splitUnavailable ||
                    MarkdownOutline.currentSection(at: selection.location, in: entries) == nil)
                }
                Button("書類を結合…") { showingNoteMerge = true }
                    .disabled(!isWorkspaceReadable)
            }
            Section("作業レイアウト") {
                Button("名前付きレイアウト…") { showingNamedLayouts = true }
                    .disabled(workspaceStore.rootURL == nil)
            }
            ForEach(MarkdownContentKind.allCases, id: \.self) { kind in
                let matching = items.filter { $0.kind == kind }
                Section("\(kind.title)（\(matching.count)）") {
                    ForEach(matching) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.label).lineLimit(2)
                            if let destination = item.destination {
                                Text(destination).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .tag(InspectorSelection.content(item.id))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(kind.title)、\(item.label)")
                        .activatesOnClick {
                            selectedInspectorItemID = .content(item.id)
                            navigate(to: item.sourceRange.location)
                        }
                    }
                }
            }
        }
        .activatesSelectionOnReturn(InspectorSelection.self) { activate($0) }
        .listStyle(.sidebar)
        .overlay {
            if !isReady && warnings.isEmpty {
                ProgressView("項目を解析中…")
            }
        }
    }

    private var bookmarksSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ブックマーク").font(.headline)
                Spacer()
                Button("現在位置を追加", systemImage: "bookmark.fill") {
                    guard let fileURL else { return }
                    settingsStore.addBookmark(DocumentBookmark.capture(in: document.text,
                        at: editorModel.selectedRange.location, documentURL: fileURL))
                }
                .labelStyle(.iconOnly)
                .disabled(fileURL == nil)
                .help("現在のカーソル位置をブックマーク")
            }
            .padding(12)
            List(settingsStore.bookmarks, selection: $selectedBookmarkID) { bookmark in
                VStack(alignment: .leading, spacing: 3) {
                    Text(bookmark.title).lineLimit(1)
                    Text(bookmark.documentURL.lastPathComponent)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .activatesOnClick { openBookmark(bookmark) }
            }
            .contextMenu(forSelectionType: DocumentBookmark.ID.self) { ids in
                if !ids.isEmpty {
                    Button("ブックマークを削除", role: .destructive) {
                        ids.forEach(settingsStore.removeBookmark)
                    }
                }
            } primaryAction: { ids in
                guard ListKeyboardSelection.isKeyboardActivation else { return }
                if let bookmark = settingsStore.bookmarks.first(where: { ids.contains($0.id) }) {
                    openBookmark(bookmark)
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if settingsStore.bookmarks.isEmpty {
                    ContentUnavailableView("ブックマークがありません", systemImage: "bookmark")
                }
            }
        }
    }

    private func openBookmark(_ bookmark: DocumentBookmark) {
        if bookmark.documentURL == fileURL {
            navigate(to: bookmark.resolvedLocation(in: document.text))
            return
        }
        Task {
            do {
                let snapshots = try workspaceStore.openBufferSnapshots()
                let data = try snapshots[bookmark.documentURL]
                    ?? Data(contentsOf: bookmark.documentURL)
                let text = try MarkdownDocument.decode(data)
                let location = bookmark.resolvedLocation(in: text)
                documentLinkNavigation.requestPosition(in: bookmark.documentURL,
                    range: NSRange(location: location, length: 0))
                try await openDocument(at: bookmark.documentURL)
            } catch {
                documentLinkNavigation.cancelPosition(for: bookmark.documentURL)
                errorQueue.present(.workspaceOpen(error.localizedDescription))
            }
        }
    }

    private var fileSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(workspaceStore.rootURL?.lastPathComponent ?? "フォルダ未選択")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button("フォルダを開く…", systemImage: "folder.badge.plus") {
                    workspaceStore.chooseFolder()
                }
                .labelStyle(.iconOnly)
                .help("ワークスペースのフォルダを選ぶ")
                Button("ファイル名で開く…", systemImage: "magnifyingglass") {
                    showingQuickOpen = true
                }
                .labelStyle(.iconOnly)
                .disabled(!isWorkspaceReadable)
                .help("ファイル名で書類を探す")
                Button("日付ノートを開く…", systemImage: "calendar") {
                    showingDailyNote = true
                }
                .labelStyle(.iconOnly)
                .disabled(!isWorkspaceReadable)
                .help("日付ノートを開く")
                Button("未完了のタスクを表示…", systemImage: "checklist") {
                    showingWorkspaceTasks = true
                }
                .labelStyle(.iconOnly)
                .disabled(!isWorkspaceReadable)
                .help("未完了のタスクを表示")
                if let root = workspaceStore.rootURL {
                    Button("フォルダの編集設定", systemImage: "gearshape") {
                        showingFolderSettings = true
                    }
                    .labelStyle(.iconOnly)
                    .help("このフォルダの字下げ・添付先・Markdown構文")
                    Menu {
                        Button("新規Markdown書類…") { fileAction = .createDocument(root) }
                        Button("新規フォルダ…") { fileAction = .createFolder(root) }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(workspaceStore.isRootUnavailable)
                    .help("ワークスペースに作成")
                    Menu {
                        Picker("並び順", selection: Binding(
                            get: { workspaceStore.viewSettings.sortOrder },
                            set: { workspaceStore.setSortOrder($0) }
                        )) {
                            ForEach(WorkspaceViewSettings.SortOrder.allCases, id: \.self) { value in
                                Text(value.title).tag(value)
                            }
                        }
                        Picker("表示", selection: Binding(
                            get: { workspaceStore.viewSettings.filter },
                            set: { workspaceStore.setFileFilter($0) }
                        )) {
                            ForEach(WorkspaceViewSettings.FileFilter.allCases, id: \.self) { value in
                                Text(value.title).tag(value)
                            }
                        }
                        Divider()
                        Button("すべての拡張子") { workspaceStore.setExtensionFilter(nil) }
                        ForEach(workspaceStore.availableExtensions, id: \.self) { ext in
                            Button {
                                workspaceStore.setExtensionFilter(ext)
                            } label: {
                                if workspaceStore.viewSettings.fileExtension == ext {
                                    Label(".\(ext)", systemImage: "checkmark")
                                } else {
                                    Text(".\(ext)")
                                }
                            }
                        }
                        Divider()
                        Button("タグ一覧…") { showingWorkspaceTags = true }
                        Button("添付ファイルを確認…") { showingAttachmentAudit = true }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .disabled(workspaceStore.isRootUnavailable)
                    .help("並び順とフィルター")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            if let failure = workspaceStore.rootUnavailableError {
                rootUnavailableView(failure)
            } else {
                workspaceFileList
            }
        }
        .overlay {
            if workspaceStore.rootURL == nil {
                ContentUnavailableView("フォルダを開く", systemImage: "folder",
                                       description: Text("Markdown書類と添付を一覧できます"))
                    .allowsHitTesting(false)
            }
        }
    }

    private var isWorkspaceReadable: Bool {
        workspaceStore.rootURL != nil && !workspaceStore.isRootUnavailable
    }

    /// ルートを読めないときに空の一覧を出さず、理由と対処を示す。
    private func rootUnavailableView(_ failure: WorkspaceRootUnavailableError) -> some View {
        ContentUnavailableView {
            Label("フォルダにアクセスできません", systemImage: "folder.badge.questionmark")
        } description: {
            VStack(spacing: 6) {
                Text(failure.localizedDescription)
                Text(verbatim: failure.rootURL.path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        } actions: {
            Button("フォルダを選び直す…") { workspaceStore.chooseFolder() }
            Button("再試行") { workspaceStore.refresh(force: true) }
        }
        .frame(maxHeight: .infinity)
    }

    private var workspaceFileList: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { selectedFileURL ?? fileURL?.standardizedFileURL },
                                    set: { selectedFileURL = $0 })) {
                OutlineGroup(workspaceStore.visibleNodes, children: \.children) { node in
                    if node.isDirectory {
                        HStack {
                            Label(node.name, systemImage: "folder")
                            if isPinned(node) { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
                        }
                        .tag(node.url.standardizedFileURL)
                    } else {
                        HStack {
                            Label(node.name, systemImage: node.isEditableDocument ? "doc.text" : "paperclip")
                            if isPinned(node) { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
                        }
                        .activatesOnClick { openWorkspaceFile(node) }
                        .tag(node.url.standardizedFileURL)
                    }
                }
            }
            .contextMenu(forSelectionType: URL.self) { urls in
                if let url = urls.first, let node = workspaceNode(at: url) {
                    fileContextActions(for: node)
                }
            } primaryAction: { urls in
                guard ListKeyboardSelection.isKeyboardActivation else { return }
                if let url = urls.first, let node = workspaceNode(at: url), !node.isDirectory {
                    openWorkspaceFile(node)
                }
            }
            .listStyle(.sidebar)
            if workspaceStore.isTruncated {
                Text("項目が多いため一部のみ表示しています")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            if workspaceStore.skippedDirectoryCount > 0 {
                Text("読み込めなかったフォルダ: \(workspaceStore.skippedDirectoryCount)件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
    }

    private func openWorkspaceFile(_ node: WorkspaceNode) {
        Task {
            if node.isEditableDocument {
                do { try await openDocument(at: node.url) }
                catch { errorQueue.present(.workspaceOpen(error.localizedDescription)) }
            } else if !NSWorkspace.shared.open(node.url) {
                errorQueue.present(.workspaceOpen(String(localized: "添付ファイルを開けませんでした。")))
            }
        }
    }

    private func workspaceNode(at url: URL) -> WorkspaceNode? {
        WorkspaceNode.first(at: url, in: workspaceStore.visibleNodes)
    }

    @ViewBuilder
    private func fileContextActions(for node: WorkspaceNode) -> some View {
        Button(isPinned(node) ? "ピン留めを外す" : "ピン留め") {
            workspaceStore.togglePin(node.url)
        }
        Divider()
        if node.isDirectory {
            Button("新規Markdown書類…") { fileAction = .createDocument(node.url) }
            Button("新規フォルダ…") { fileAction = .createFolder(node.url) }
            Divider()
        }
        Button("名前を変更…") { fileAction = .rename(node.url) }
        Button("移動…") { fileAction = .move(node.url) }
        Button("ゴミ箱へ移動…", role: .destructive) { fileAction = .trash(node.url) }
    }

    private func isPinned(_ node: WorkspaceNode) -> Bool {
        guard let root = workspaceStore.rootURL else { return false }
        return workspaceStore.viewSettings.isPinned(node.url, root: root)
    }

    private var outlineSidebar: some View {
        let snapshot = analysisStore.snapshot
        let entries = snapshot?.outlineEntries ?? []
        let isCurrent = currentAnalysisSnapshot != nil
        // 現在の節の強調と編集可否は選択範囲に依存するため、選択範囲はこのリストだけが監視する。
        return EditorSelectionReader(selection: editorModel.selectionState) { selection in
        let canEdit = isCurrent && editorModel.canExecuteCommand
        let highlightedID = isCurrent
            ? MarkdownOutline.currentSection(at: selection.location, in: entries)?.id : nil
        // The selection follows the caret's section. Arrow keys move through the headings and
        // reveal each one while the list keeps the focus; a click or Return moves into the editor.
        List(entries, selection: Binding(get: { highlightedID }, set: { id in
            guard let entry = entries.first(where: { $0.id == id }),
                  !ListKeyboardSelection.isPointerEvent(NSApp.currentEvent) else { return }
            navigate(to: entry, focusesEditor: false)
        })) { entry in
            Text(entry.title)
                .lineLimit(1)
                .padding(.leading, CGFloat(entry.level - 1) * 12)
                .activatesOnClick { navigate(to: entry) }
                .disabled(!isCurrent)
                .accessibilityLabel("見出しレベル \(entry.level)、\(entry.title)")
        }
        .contextMenu(forSelectionType: MarkdownOutlineEntry.ID.self) { ids in
            if let entry = entries.first(where: { ids.contains($0.id) }) {
                let actions = snapshot?.sectionActions[entry.id]
                Button("セクションを上へ移動") {
                    editorModel.moveSection(at: entry.sourceRange.location, direction: .up, snapshot: snapshot,
                        dialect: documentContext.markdownDialect)
                }
                .disabled(!canEdit || actions?.canMoveUp != true)
                Button("セクションを下へ移動") {
                    editorModel.moveSection(at: entry.sourceRange.location, direction: .down, snapshot: snapshot,
                        dialect: documentContext.markdownDialect)
                }
                .disabled(!canEdit || actions?.canMoveDown != true)
                Divider()
                Button("見出しと子見出しを昇格") {
                    editorModel.changeSectionLevel(at: entry.sourceRange.location, by: -1, snapshot: snapshot,
                        dialect: documentContext.markdownDialect)
                }
                .disabled(!canEdit || actions?.canPromote != true)
                Button("見出しと子見出しを降格") {
                    editorModel.changeSectionLevel(at: entry.sourceRange.location, by: 1, snapshot: snapshot,
                        dialect: documentContext.markdownDialect)
                }
                .disabled(!canEdit || actions?.canDemote != true)
            }
        } primaryAction: { ids in
            guard ListKeyboardSelection.isKeyboardActivation else { return }
            if let entry = entries.first(where: { ids.contains($0.id) }) { navigate(to: entry) }
        }
        }
        .listStyle(.sidebar)
        .navigationTitle("アウトライン")
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("見出しがありません", systemImage: "list.bullet.indent")
            }
        }
    }

    private func navigate(to entry: MarkdownOutlineEntry, focusesEditor: Bool = true) {
        guard let snapshot = currentAnalysisSnapshot,
              snapshot.outlineEntries.contains(entry) else { return }
        navigate(to: entry.sourceRange.location, focusesEditor: focusesEditor)
    }

    private func goToLine(_ requestedLine: Int) {
        let destination = MarkdownLineIndex(document.text).destination(for: requestedLine)
        if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
        navigate(to: destination.utf16Location)
    }

    private func navigateToHeading(_ fragment: String) {
        guard let snapshot = currentAnalysisSnapshot else { return }
        guard let entry = MarkdownHeadingIndex(analysis: snapshot.analysis).entry(forFragment: fragment) else {
            errorQueue.present(.missingHeading(fragment))
            return
        }
        navigate(to: entry)
    }

    private func openLinkedDocument(_ url: URL) {
        guard let link = MarkdownDocumentLink(url: url, context: documentContext) else { return }
        if link.fileURL == fileURL {
            if let fragment = link.fragment { navigateToHeading(fragment) }
            return
        }
        documentLinkNavigation.request(link)
        Task {
            do {
                try await openDocument(at: link.fileURL)
            } catch {
                documentLinkNavigation.cancel(for: link.fileURL)
                errorQueue.present(.documentLink(error.localizedDescription))
            }
        }
    }

    private func receiveCompletedAnalysis() {
        guard let snapshot = currentAnalysisSnapshot else { return }
        statusStore.update(snapshot: snapshot, selections: editorModel.selectedRanges)
        updateCharacterCounts(snapshot: snapshot, selections: editorModel.selectedRanges)
        receivePendingDocumentLink()
        receivePendingWorkspaceTask()
        if let previewSearchRange { scrollPreview(to: previewSearchRange.location) }
    }

    private func updateCharacterCounts(snapshot: DocumentSnapshot?, selections: [NSRange]) {
        statusStore.updateCharacterCounts(snapshot: snapshot, selections: selections, options: countOptions,
                                          showsPosition: statisticsPreferences.statusFields.contains(.position))
    }

    private func countSessionBaseline(_ request: SessionCountRequest?) async {
        guard let request, configuredSessionCount == nil else { return }
        do {
            let count = try await DocumentWork.perform {
                let source = request.baseline.text
                let analysis = request.options.usesMarkdown ? MarkdownAnalysis(source, dialect: request.dialect) : nil
                return try request.options.countObservingCancellation(in: source, analysis: analysis)
            }
            guard !Task.isCancelled, request == sessionCountRequest else { return }
            let baselineCount = WritingSessionCount(options: request.options, dialect: request.dialect, value: count)
            if let fileURL = request.fileURL {
                settingsStore.setWritingSessionCount(baselineCount, for: fileURL)
            } else {
                unsavedSessionCount = baselineCount
            }
        } catch { /* The baseline or count settings changed. */ }
    }

    private func countFileSize(_ input: MarkdownDocument.FileSizeInput?) async {
        guard !Task.isCancelled else { return }
        guard let input else {
            statusStore.publishFileSize(nil)
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let size = try await DocumentWork.perform { input.byteCount }
            guard !Task.isCancelled else { return }
            statusStore.publishFileSize(size)
        } catch { /* The document or status fields changed. */ }
    }

    private func receivePendingDocumentLink() {
        guard let fileURL, currentAnalysisSnapshot != nil,
              let fragment = documentLinkNavigation.take(for: fileURL) else { return }
        navigateToHeading(fragment)
    }

    private func openWorkspaceSearchResult(_ result: WorkspaceSearchResult) {
        if result.url.resolvingSymlinksInPath().standardizedFileURL ==
            fileURL?.resolvingSymlinksInPath().standardizedFileURL {
            mode.wrappedValue = .editor
            editorModel.selectAndReveal(result.sourceRange)
            return
        }
        documentLinkNavigation.requestPosition(in: result.url, range: result.sourceRange)
        Task {
            do { try await openDocument(at: result.url) }
            catch {
                documentLinkNavigation.cancelPosition(for: result.url)
                errorQueue.present(.workspaceOpen(error.localizedDescription))
            }
        }
    }

    private func receivePendingSearchPosition() {
        guard let fileURL, let range = documentLinkNavigation.takePosition(for: fileURL) else { return }
        mode.wrappedValue = .editor
        editorModel.selectAndReveal(range)
    }

    private func receivePendingExternalLocation() {
        guard let fileURL, let location = documentLinkNavigation.takeExternalLocation(for: fileURL) else { return }
        applyExternalLocation(location)
    }

    private func applyExternalLocation(_ location: ExternalEditorLocation) {
        mode.wrappedValue = .editor
        if let offset = location.utf16Offset(in: document.text) {
            navigate(to: offset, focusesEditor: location.focusesEditor)
        }
    }

    private func receivePendingWorkspaceTask() {
        guard currentAnalysisSnapshot != nil,
              let fileURL,
              let task = documentLinkNavigation.takeTaskToggle(for: fileURL) else { return }
        applyWorkspaceTask(task)
    }

    private func applyWorkspaceTask(_ task: WorkspaceTaskItem) {
        guard !isReadOnly else { return }
        guard canEditDocument, let edit = WorkspaceTaskIndex.toggleEdit(for: task, in: document.text) else {
            errorQueue.present(.workspaceOpen(String(localized: "タスクの位置または内容が変わりました。一覧を更新してください。")))
            return
        }
        if editorModel.hasActiveEditor {
            guard editorModel.applyRegexEdit(edit, expectedSource: document.text) else {
                errorQueue.present(.workspaceOpen(String(localized: "タスクを変更できませんでした。")))
                return
            }
            editorModel.selectAndReveal(NSRange(location: task.sourceLocation, length: 0))
        } else {
            replaceTextWithUndo(edit.applying(to: document.text), actionName: String(localized: "タスクを完了"))
        }
    }

    private func checkLinks() {
        let source = document.text
        externalLinkTask?.cancel()
        externalLinkChecks = []
        isCheckingExternalLinks = false
        let cachedAnalysis = MarkdownTextFormat.identicalText(analysisStore.snapshot?.source, source)
            ? analysisStore.snapshot?.analysis : nil
        let context = documentContext
        isCheckingLinks = true
        Task {
            let diagnostics = await Task.detached(priority: .userInitiated) {
                let analysis = cachedAnalysis ?? MarkdownAnalysis(source)
                return MarkdownLinkDiagnostics.inspect(source, analysis: analysis, context: context)
            }.value
            guard MarkdownTextFormat.identicalText(document.text, source) else { return }
            linkDiagnostics = diagnostics
            isCheckingLinks = false
        }
    }

    private func checkExternalLinks() {
        let source = document.text
        let cachedAnalysis = MarkdownTextFormat.identicalText(analysisStore.snapshot?.source, source)
            ? analysisStore.snapshot?.analysis : nil
        let analysis = cachedAnalysis ?? MarkdownAnalysis(source)
        let targets = MarkdownExternalLinkChecker.targets(in: source, analysis: analysis)
        externalLinkTask?.cancel()
        externalLinkChecks = []
        isCheckingExternalLinks = true
        externalLinkTask = Task {
            let results = await MarkdownExternalLinkChecker.inspect(targets)
            guard !Task.isCancelled, MarkdownTextFormat.identicalText(document.text, source) else { return }
            externalLinkChecks = results
            isCheckingExternalLinks = false
        }
    }

    private func checkMarkdownLint() {
        let source = document.text
        let cachedAnalysis = MarkdownTextFormat.identicalText(analysisStore.snapshot?.source, source)
            ? analysisStore.snapshot?.analysis : nil
        let context = documentContext
        let disabled = settingsStore.app.disabledLintRules ?? []
        isCheckingMarkdownLint = true
        Task {
            let diagnostics = await Task.detached(priority: .userInitiated) {
                MarkdownLint.inspect(source, analysis: cachedAnalysis ?? MarkdownAnalysis(source),
                                     context: context, disabled: disabled)
            }.value
            guard MarkdownTextFormat.identicalText(document.text, source),
                  (settingsStore.app.disabledLintRules ?? []) == disabled else { return }
            markdownLintDiagnostics = diagnostics
            isCheckingMarkdownLint = false
        }
    }

    private func checkTerminology() {
        terminologyTask?.cancel()
        let source = document.text
        let entries = settingsStore.app.terminologyEntries ?? []
        let options = settingsStore.app.terminologyOptions ?? TerminologyOptions()
        let cachedAnalysis = MarkdownTextFormat.identicalText(analysisStore.snapshot?.source, source)
            ? analysisStore.snapshot?.analysis : nil
        isCheckingTerminology = true
        let worker = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return [TerminologyIssue]() }
            return TerminologyDictionary.inspect(source, entries: entries, options: options,
                analysis: cachedAnalysis)
        }
        terminologyTask = worker
        Task {
            let issues = await worker.value
            guard !worker.isCancelled, showingTerminology, MarkdownTextFormat.identicalText(document.text, source),
                  (settingsStore.app.terminologyEntries ?? []) == entries,
                  (settingsStore.app.terminologyOptions ?? TerminologyOptions()) == options else { return }
            terminologyIssues = issues
            terminologySource = source
            isCheckingTerminology = false
            terminologyTask = nil
        }
    }

    private func chooseEncodingImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [MarkdownDocument.markdownType, .plainText]
        panel.allowsMultipleSelection = false
        panel.beginAttached { response in
            guard response == .OK, let url = panel.url else { return }
            showEncodingPicker(for: url, isReload: false)
        }
    }

    private func showEncodingPicker(for url: URL, isReload: Bool) {
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Result { try Data(contentsOf: url) }
            }.value
            switch result {
            case let .success(data):
                encodingImport = EncodingImport(url: url, data: data, isReload: isReload)
            case let .failure(error):
                errorQueue.present(.encodingImport(error.localizedDescription))
            }
        }
    }

    private func checkSaveWarnings() async {
        guard let input = DocumentSaveWarnings.Input(document: document) else {
            saveWarnings = nil
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await DocumentWork.perform { DocumentSaveWarnings(input: input) }
            guard !Task.isCancelled else { return }
            saveWarnings = result
        } catch {
            // Cancellation discards the ranges for the superseded revision.
        }
    }

    private func resolveEncodingLoss(convertToUTF8: Bool) {
        guard let loss = encodingLoss, document.encoding == loss.encoding,
              document.text.utf8.elementsEqual(loss.source.utf8),
              canEditDocument, editorModel.textView?.hasMarkedText() != true else { return }
        do {
            if convertToUTF8 {
                document.convertToUTF8()
            } else {
                var converted = document
                try converted.replaceUnrepresentableCharacters()
                replaceTextWithUndo(converted.text, actionName: String(localized: "保存できない文字を置換"))
            }
            showingEncodingLoss = false
            if let fileURL, let file = NSDocumentController.shared.document(for: fileURL) {
                Task { @MainActor in file.save(nil) }
            }
        } catch {
            errorQueue.present(.encodingImport(error.localizedDescription))
        }
    }

    private func exportHTML() {
        exportFormat = .html
    }

    private func startDocumentOperation(_ action: @escaping @MainActor () async throws -> Void,
                                        onError: @escaping @MainActor (String) -> Void) {
        guard DocumentOperationGate.admit(running: documentOperationRunning, onError: onError) else { return }
        documentOperationRunning = true
        documentOperation = Task { @MainActor in
            defer { documentOperationRunning = false; documentOperation = nil }
            do { try await action() }
            catch is CancellationError { }
            catch { onError(error.localizedDescription) }
        }
    }

    private func beginSavePanel(_ panel: NSSavePanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        panel.beginAttached(completionHandler: completion)
    }

    private func saveHTML(preset: MarkdownExportPreset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "document") + ".html"
        beginSavePanel(panel) { response in
            guard response == .OK, let destination = panel.url else { return }
            let source = document.text, url = fileURL, dialect = documentContext.markdownDialect
            startDocumentOperation {
                let html = try await MarkdownHTMLExporter.renderAsync(source, documentURL: url, preset: preset,
                                                                      dialect: dialect, outputURL: destination)
                try await DocumentWork.commit { try Data(html.utf8).write(to: destination, options: .atomic) }
            } onError: { errorQueue.present(.htmlExport($0)) }
        }
    }

    private func exportPDF() {
        guard DocumentOperationGate.admit(running: documentOperationRunning,
                                          onError: { errorQueue.present(.pdfExport($0)) }) else { return }
        exportFormat = .pdf
    }

    private func showSlidePresentation() {
        let deck = MarkdownSlideDeck(document.text, dialect: documentContext.markdownDialect)
        slideWindow.show(deck: deck, context: documentContext) {
            saveSlidePDF(deck)
        }
    }

    private func monitorCloudDocument(_ url: URL?) {
        cloudMonitor?.stop()
        cloudMonitor = url.map { url in
            WorkspaceDirectoryMonitor(root: url.deletingLastPathComponent()) { refreshCloudStatus() }
        }
    }

    private func schedulePositionSave() {
        transientState.positionSaveTask?.cancel()
        transientState.positionSaveTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            savePosition(for: fileURL)
        }
    }

    private func refreshCloudStatus() {
        let next = fileURL.flatMap { try? CloudFileStatus.read(at: $0) }
        if cloudStatus != next { cloudStatus = next }
    }

    private func applyCollaborativeText(_ sharedText: String) {
        guard !isReadOnly, collaboration.isActive else { pendingCollaborativeText = nil; return }
        guard !MarkdownTextFormat.identicalText(document.text, sharedText) else {
            pendingCollaborativeText = nil
            return
        }
        guard !workspaceStore.isDocumentLocked(fileURL) else {
            pendingCollaborativeText = sharedText
            return
        }
        if editorModel.hasActiveEditor {
            guard editorModel.applyCollaborativeText(sharedText,
                expectedSource: document.text) else {
                pendingCollaborativeText = sharedText
                return
            }
        } else {
            document.text = sharedText
        }
        pendingCollaborativeText = nil
    }

    private func saveSlidePDF(_ deck: MarkdownSlideDeck) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "slides") + "-slides.pdf"
        beginSavePanel(panel) { response in
            guard response == .OK, let destination = panel.url else { return }
            let url = fileURL, dialect = documentContext.markdownDialect
            startDocumentOperation {
                try await MarkdownSlidePDFExporter.exportAsync(deck, documentURL: url, to: destination, dialect: dialect)
            } onError: { errorQueue.present(.pdfExport($0)) }
        }
    }

    private func savePDF(preset: MarkdownExportPreset) {
        guard DocumentOperationGate.admit(running: documentOperationRunning,
                                          onError: { errorQueue.present(.pdfExport($0)) }) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "document") + ".pdf"
        beginSavePanel(panel) { response in
            guard response == .OK, let destination = panel.url else { return }
            let source = document.text, url = fileURL, dialect = documentContext.markdownDialect
            startDocumentOperation {
                try await MarkdownPDFExporter.exportAsync(source, documentURL: url, to: destination, preset: preset, dialect: dialect)
            } onError: { errorQueue.present(.pdfExport($0)) }
        }
    }

    private func pageSetup() {
        _ = NSPageLayout().runModal(with: printInfo)
    }

    private func printDocument() {
        let source = document.text, url = fileURL, dialect = documentContext.markdownDialect
        let info = printInfo.copy() as! NSPrintInfo
        let title = url?.deletingPathExtension().lastPathComponent ?? String(localized: "無題")
        startDocumentOperation {
            try printSettings.apply(to: info)
            let view = try await MarkdownPDFExporter.printableViewAsync(source, documentURL: url,
                printInfo: info, title: title, header: printSettings.header, footer: printSettings.footer, dialect: dialect)
            try Task.checkCancellation()
            let operation = NSPrintOperation(view: view, printInfo: info)
            operation.jobTitle = title
            operation.showsPrintPanel = true
            _ = try await MarkdownPDFExporter.run(operation)
        } onError: { errorQueue.present(.print($0)) }
    }

    private func copyRichSelection() {
        guard let textView = editorModel.textView,
              let selected = MarkdownMultipleSelections.clipboardText(
                in: textView.editorSource, selections: textView.editorSelectedRanges, separator: "\n") else { return }
        let url = fileURL, dialect = documentContext.markdownDialect
        let changeCount = NSPasteboard.general.changeCount
        startDocumentOperation {
            try await MarkdownRichClipboard.copyAsync(selected, documentURL: url, to: .general, dialect: dialect,
                                                      startingChangeCount: changeCount)
        } onError: { errorQueue.present(.richCopy($0)) }
    }

    private func exportPlainText() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "document") + ".txt"
        beginSavePanel(panel) { response in
            guard response == .OK, let destination = panel.url else { return }
            let source = document.text, options = plainOptions
            startDocumentOperation {
                let text = try await DocumentWork.perform {
                    MarkdownPlainTextExporter.render(source, options: options)
                }
                guard !workspaceStore.isDocumentReadOnly(destination) else {
                    errorQueue.present(.plainExport(String(localized: "読み取り専用で開いている書類には書き出せません。")))
                    return
                }
                try await DocumentWork.commit { try Data(text.utf8).write(to: destination, options: .atomic) }
            } onError: { errorQueue.present(.plainExport($0)) }
        }
    }

    private var currentNavigationPoint: NavigationPoint {
        NavigationPoint(documentURL: fileURL, utf16Location: editorModel.selectedRange.location)
    }

    private func navigate(to location: Int, focusesEditor: Bool = true) {
        navigate(to: NSRange(location: location, length: 0), focusesEditor: focusesEditor)
    }

    private func navigate(to range: NSRange, focusesEditor: Bool) {
        let location = range.location
        let destination = NavigationPoint(documentURL: fileURL, utf16Location: location)
        if focusesEditor {
            navigationHistory.recordJump(from: currentNavigationPoint, to: destination)
        } else {
            navigationHistory.recordPreview(from: currentNavigationPoint, to: destination)
        }
        editorModel.selectAndReveal(range, focusesEditor: focusesEditor)
        scrollPreview(to: location)
    }

    private func goBack() {
        guard let destination = navigationHistory.goBack(from: currentNavigationPoint),
              destination.documentURL == fileURL else { return }
        editorModel.navigate(to: destination.utf16Location)
        scrollPreview(to: destination.utf16Location)
    }

    private func goForward() {
        guard let destination = navigationHistory.goForward(from: currentNavigationPoint),
              destination.documentURL == fileURL else { return }
        editorModel.navigate(to: destination.utf16Location)
        scrollPreview(to: destination.utf16Location)
    }

    private func scrollPreview(to sourceLocation: Int) {
        navigationSequence += 1
        previewNavigationTarget = PreviewNavigationTarget(sourceLocation: sourceLocation,
                                                          sequence: navigationSequence,
                                                          source: document.text)
    }

    private func navigatePreviewSearch(backwards: Bool) {
        let matches = PreviewSearch.matches(in: document.text, query: previewSearchQuery,
                                            caseSensitive: previewSearchCaseSensitive)
        guard let match = PreviewSearch.next(in: matches, after: previewSearchRange?.location,
                                             backwards: backwards) else {
            showingPreviewSearch = true
            return
        }
        navigatePreviewMatch(match)
    }

    private func navigatePreviewMatch(_ match: PreviewSearchMatch) {
        let destination = NavigationPoint(documentURL: fileURL,
                                          utf16Location: match.range.location)
        navigationHistory.recordJump(from: currentNavigationPoint, to: destination)
        previewSearchRange = match.range
        editorModel.selectAndReveal(match.range)
        scrollPreview(to: match.range.location)
    }

    private func synchronizePreview(to sourceLocation: Int) {
        guard mode.wrappedValue == .split,
              let snapshot = currentAnalysisSnapshot,
              let block = snapshot.scrollIndex.block(containingOrBefore: sourceLocation,
                                                     in: snapshot.analysis),
              block.id != transientState.synchronizedBlockID else { return }
        transientState.synchronizedBlockID = block.id
        navigationSequence += 1
        previewNavigationTarget = PreviewNavigationTarget(sourceLocation: block.sourceRange.location,
                                                          sequence: navigationSequence,
                                                          source: snapshot.source)
    }

    private func synchronizeEditor(to blockID: Int) {
        guard mode.wrappedValue == .split, blockID != transientState.synchronizedBlockID,
              let snapshot = currentAnalysisSnapshot,
              let location = snapshot.scrollIndex.sourceLocation(ofBlockID: blockID) else { return }
        transientState.synchronizedBlockID = blockID
        editorModel.scrollToTop(sourceLocation: location)
    }

    private func revealSource(_ range: NSRange) {
        guard currentAnalysisSnapshot != nil else { return }
        let destination = NavigationPoint(documentURL: fileURL, utf16Location: range.location)
        navigationHistory.recordJump(from: currentNavigationPoint, to: destination)
        if mode.wrappedValue == .preview { mode.wrappedValue = .editor }
        editorModel.selectAndReveal(range)
    }

    private func toggleSourceSplit() {
        if showsSourceSplit {
            editorModel.closeSourceSplit()
            sourceSplitDragStart = nil
        } else if displayedMode == .preview {
            mode.wrappedValue = .editor
        }
        showsSourceSplit.toggle()
    }

    private func setSourceSplitOrientation(_ orientation: EditorSplitOrientation) {
        sourceSplitDragStart = nil
        sourceSplitOrientation = orientation
    }

    private var sourceEditor: some View {
        let showsMinimap = settingsStore.app.showsMinimap ?? false
        return HStack(spacing: 0) {
            GeometryReader { geometry in
                let horizontal = sourceSplitOrientation == .sideBySide
                let total = horizontal ? geometry.size.width : geometry.size.height
                let minimum: CGFloat = horizontal ? 180 : 120
                let extent = EditorSplitSizing.editorExtent(total: total, ratio: sourceSplitRatio, minimum: minimum)
                let layout = splitLayout(horizontal: horizontal)
                layout {
                    sourcePane(.primary, showsMinimap: showsMinimap)
                        .frame(width: showsSourceSplit && horizontal ? extent : nil,
                               height: showsSourceSplit && !horizontal ? extent : nil)
                    if showsSourceSplit {
                        sourceSplitDivider(total: total, minimum: minimum, horizontal: horizontal)
                        sourcePane(.secondary, showsMinimap: showsMinimap)
                    }
                }
            }
            if showsMinimap {
                Divider()
                MarkdownMinimapView(source: document.text, viewportState: editorModel.viewportState) { location in
                    editorModel.selectAndReveal(NSRange(location: location, length: 0))
                }
                .modifier(EditorThemeSurface(theme: settingsStore.editorTheme))
            }
        }
    }

    private func sourcePane(_ pane: EditorSourcePane, showsMinimap: Bool) -> some View {
        MarkdownTextEditor(text: editableDocument.text, model: editorModel, document: editableDocument,
                           pane: pane, session: sourceEditorSession,
                           textStyle: settingsStore.textStyle(for: fileURL),
                           layoutOptions: settingsStore.layoutOptions(for: fileURL),
                           sharedSnapshot: analysisStore.snapshot, usesSharedAnalysis: true,
                           imageImportMode: settingsStore.imageImportMode(for: fileURL),
                           tableAddsRowOnTab: settingsStore.app.tableAddsRowOnTab ?? true,
                           proofing: settingsStore.proofing, proofingSettingsStore: settingsStore,
                           snippets: settingsStore.app.effectiveSnippets,
                           whitespaceOptions: EditorWhitespaceOptions(
                               showsCharacters: settingsStore.app.showsInvisibleCharacters ?? false,
                               showsIndentGuides: settingsStore.app.showsIndentGuides ?? false),
                           whitespaceEditingOptions: settingsStore.whitespaceEditingOptions(for: fileURL),
                           textTransformationOptions: settingsStore.app.textTransformationOptions,
                           highlights: settingsStore.app.highlightOptions,
                           isEditable: canEditDocument,
                           onImageDrop: dropImage, onImagePaste: pasteImage,
                           reportsMinimapSourceLocations: showsMinimap,
                           onVisibleSourceChange: synchronizePreview(to:),
                           documentContext: documentContext,
                           loadsExternalLinkPreviews: settingsStore.app.loadsExternalLinkPreviews ?? false,
                           usesInlineLivePresentation: settingsStore.app.usesInlineLivePresentation ?? false,
                           usesTypewriterMode: settingsStore.app.usesTypewriterMode ?? false,
                           theme: settingsStore.editorTheme)
    }

    private func sourceSplitDivider(total: CGFloat, minimum: CGFloat, horizontal: Bool) -> some View {
        let available = max(1, total - SplitDividerHandle.thickness)
        let extent = EditorSplitSizing.editorExtent(total: total, ratio: sourceSplitRatio, minimum: minimum)
        return SplitDividerHandle(
            isVertical: horizontal,
            valueDescription: String(localized: "第1ペイン \(Int((extent / available) * 100))%"),
            accessibilityLabel: String(localized: "エディタの分割位置"),
            onDrag: { delta in
                if sourceSplitDragStart == nil { sourceSplitDragStart = Double(extent / available) }
                sourceSplitRatio = EditorSplitSizing.draggedRatio(from: sourceSplitDragStart ?? sourceSplitRatio,
                    delta: delta, total: total, minimum: minimum, editorTrailing: false)
            },
            onDragEnded: { sourceSplitDragStart = nil },
            onReset: {
                sourceSplitDragStart = nil
                sourceSplitRatio = 0.5
            },
            onAdjust: { increment in
                let delta = available * (increment ? 0.05 : -0.05)
                sourceSplitRatio = EditorSplitSizing.draggedRatio(from: Double(extent / available),
                    delta: delta, total: total, minimum: minimum, editorTrailing: false)
            })
            .frame(width: horizontal ? SplitDividerHandle.thickness : nil,
                   height: horizontal ? nil : SplitDividerHandle.thickness)
            .help("ドラッグで大きさを調整、ダブルクリックで均等に分割")
    }

    private func registerOpenBuffer(for url: URL) {
        let binding = $document
        let readOnly = $isReadOnly
        workspaceStore.registerOpenBuffer(id: openBufferID, url: url,
            document: { binding.wrappedValue },
            isReadOnly: { readOnly.wrappedValue },
            updateText: { binding.wrappedValue.text = $0 })
    }

    private func dropImage(_ url: URL, at location: Int) {
        guard canEditDocument, let draft = editorModel.imageDropDraft(at: location) else { return }
        let context = documentContext
        let mode = settingsStore.imageImportMode(for: fileURL)
        Task {
            do {
                try await ImageInsertionService.insertDrop(fileURL: url, draft: draft,
                                                           mode: mode, context: context,
                                                           model: editorModel,
                                                           currentContext: { documentContext })
            } catch {
                errorQueue.present(.imageInsert(error.localizedDescription))
            }
        }
    }

    private func pasteImage(_ data: Data) {
        guard canEditDocument, let draft = editorModel.imagePasteDraft() else { return }
        let context = documentContext
        guard context.directoryURL != nil else {
            pasteNeedsSave = true
            return
        }
        Task {
            do {
                try await ImageInsertionService.insertPaste(imageData: data, draft: draft,
                                                            context: context, model: editorModel,
                                                            currentContext: { documentContext })
            } catch {
                errorQueue.present(.imageInsert(error.localizedDescription))
            }
        }
    }

    private func toggleTask(at sourceLocation: Int) {
        guard canEditDocument else { return }
        if editorModel.hasActiveEditor {
            editorModel.toggleTask(at: sourceLocation)
            return
        }
        guard let edit = MarkdownFormatter.toggleTasks(in: document.text,
            selection: NSRange(location: sourceLocation, length: 0)) else { return }
        replaceTextWithUndo(edit.applying(to: document.text))
    }

    private func replaceTextWithUndo(_ text: String,
                                     actionName: String = String(localized: "タスクの完了切替")) {
        previewTaskUndoTarget.replaceText(text, in: $document.text, undoManager: undoManager,
                                          canEdit: { canEditDocument }, actionName: actionName)
    }

    private func insertImage(alt: String, input: ImageInput, title: String,
                             width: Int?, transform: ImageTransformOptions?) async throws {
        let context = documentContext
        try await ImageInsertionService.insert(alt: alt, input: input, title: title,
                                               width: width,
                                               transform: transform,
                                               context: context, model: editorModel,
                                               currentContext: { documentContext })
    }

    private var statusBar: some View {
        let fields = statisticsPreferences.statusFields
        return HStack(spacing: 12) {
            Text("Markdown")
            if isReadOnly {
                readOnlyStatus
            }
            if fields.contains(.encoding) {
                Text(verbatim: document.encoding.title)
                    .accessibilityLabel("文字コード \(document.encoding.title)")
            }
            if let warnings = currentSaveWarnings, !warnings.items.isEmpty {
                Button {
                    sidebarTab = .inspector
                    sidebarVisibility = .all
                } label: {
                    Label("警告 \(warnings.items.count) 件", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.plain)
                .help("インスペクタで警告を表示")
            }
            Spacer(minLength: 0)
            DocumentStatusReader(store: statusStore) { status in
                ViewThatFits(in: .horizontal) {
                    statusMetrics(fields, status: status)
                    ScrollView(.horizontal) {
                        statusMetrics(fields, status: status)
                    }
                    .defaultScrollAnchor(.trailing)
                }
                statisticsButton(showCount: fields.contains(.characters),
                                 counts: status.characterCounts)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }

    private func statusMetrics(_ fields: Set<DocumentStatusField>, status: DocumentStatusStore) -> some View {
        HStack(spacing: 12) {
            if fields.contains(.lineEnding) {
                let newline = document.format.newline.rawValue.uppercased()
                let label = document.format.hasMixedNewlines ? String(localized: "\(newline)（混在）") : newline
                Text(verbatim: label)
                    .accessibilityLabel("改行コード \(label)")
            }
            if fields.contains(.fileSize) {
                let label = status.characterCounts.fileSize.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? "—"
                Text(verbatim: label)
                    .accessibilityLabel("ファイルサイズ \(label)")
                    .help("ファイルサイズ")
            }
            if fields.contains(.position), editorModel.hasActiveEditor,
               let line = status.characterCounts.line, let column = status.characterCounts.column {
                Text("\(line) 行 \(column) 桁")
            }
            if fields.contains(.lines) {
                Text("\(statistics.lines) 行")
            }
            if fields.contains(.words) {
                Text("\(displayedWordCount) 語")
                    .help(wordCountMode.title)
                    .accessibilityLabel("\(displayedWordCount) 語。\(wordCountMode.title)")
            }
            if fields.contains(.selectionLength), status.characterCounts.hasSelection,
               let selection = status.selection {
                Text("選択長 \(selection.characters) 文字")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func statisticsButton(showCount: Bool, counts: DocumentCharacterCounts) -> some View {
        let value = countOptions.formattedCount(counts.displayedCount)
        let label = counts.hasSelection ? String(localized: "選択範囲 \(value)") : String(localized: "全文 \(value)")
        return Button {
            showingStatistics = true
        } label: {
            if showCount {
                Text(verbatim: counts.hasSelection ? label : value)
            } else {
                Image(systemName: "chart.bar.xaxis")
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("文字数の内訳を表示")
        .accessibilityLabel(showCount ? String(localized: "\(label)。内訳を表示")
                                      : String(localized: "文字数の内訳を表示"))
        .popover(isPresented: $showingStatistics, arrowEdge: .top) {
            statisticsPopover
        }
    }

    private var statisticsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("文字数の内訳").font(.headline)
                Spacer()
                Button("統計の設定を開く") {
                    showingStatistics = false
                    EditorPreferencesView.selectPane(.statistics)
                    openSettings()
                }
            }
            Picker("語数の数え方", selection: wordCountBinding) {
                ForEach(WordCountMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text("\(displayedWordCount) 語。\(wordCountMode.explanation)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Picker("時間の推定言語", selection: readingLanguageBinding) {
                ForEach(ReadingLanguage.allCases, id: \.self) { language in
                    Text(language.title).tag(language)
                }
            }
            let speedRange = readingEstimate.language == .japanese ? 100...2000 : 50...500
            Stepper(value: rateBinding(spoken: false), in: speedRange, step: 10) {
                Text("読む速度: \(readingEstimate.readingRate) \(readingEstimate.language.unit)")
            }
            Stepper(value: rateBinding(spoken: true), in: speedRange, step: 10) {
                Text("音読速度: \(readingEstimate.speakingRate) \(readingEstimate.language.unit)")
            }
            Text("読了の目安: \(estimatedTimeLabel(spoken: false)) / 音読の目安: \(estimatedTimeLabel(spoken: true))")
                .font(.caption)
            Text("Markdown原文を対象にした推定値です。実際の所要時間は読み方で変わります。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            DocumentStatusReader(store: statusStore) { status in
                let counts = status.characterCounts
                statisticsRow(String(localized: "全文"), value: statistics,
                              configuredCount: countOptions.formattedCount(counts.document))
                if counts.hasSelection {
                    statisticsRow(String(localized: "選択範囲"), value: status.selection,
                                  configuredCount: countOptions.formattedCount(counts.selection))
                } else {
                    Text("選択範囲なし")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let section = status.section {
                    statisticsRow(String(localized: "セクション: \(section.title)"), value: section.value)
                }
                if countOptions.unit == .bytes {
                    Text("バイト数は \(countOptions.encoding.title) で計算します。変換できない文字がある場合は「—」を表示します。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("空白込みは改行・空白を含む文字数、空白除外は改行・空白を除く文字数です。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                writingProgressView(documentCount: counts.document)
            }
        }
        .lineLimit(nil)
        .padding(16)
        .frame(width: 370, alignment: .leading)
        .onAppear { writingGoalInput = fileURL.flatMap {
            settingsStore.displayState(for: $0)?.writingGoal.map(String.init)
        } ?? "" }
    }

    private var readOnlyStatus: some View {
        Label("読み取り専用", systemImage: "lock")
            .accessibilityLabel("読み取り専用")
    }

    private func statisticsRow(_ title: String, value: DocumentStatistics?,
                               configuredCount: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            if let configuredCount {
                Text("設定した数え方で \(configuredCount)")
                    .font(.caption)
            }
            if let value {
                Text("空白込み \(value.characters) 文字 / 空白除外 \(value.nonWhitespaceCharacters) 文字")
                    .font(.caption)
            }
        }
    }

    private func estimatedTimeLabel(spoken: Bool) -> String {
        let amount = readingEstimate.language == .japanese
            ? statistics.nonWhitespaceCharacters : (analysisStore.snapshot?.wordCounts[.english] ?? 0)
        let rate = max(1, spoken ? readingEstimate.speakingRate : readingEstimate.readingRate)
        guard amount > 0 else {
            return "—"
        }
        let minutes = (amount + rate - 1) / rate
        return String(localized: "約\(minutes) 分")
    }

    private func writingProgressView(documentCount: Int?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("執筆目標とセッション").font(.headline)
            if let fileURL {
                let state = settingsStore.displayState(for: fileURL)
                if let goal = state?.writingGoal, goal > 0 {
                    if let documentCount {
                        ProgressView(value: min(1, Double(documentCount) / Double(goal))) {
                            Text("\(documentCount) / \(countOptions.formattedCount(goal))")
                        }
                        if documentCount >= goal {
                            Text("目標を達成しました").font(.caption)
                        } else {
                            Text("目標まで \(countOptions.formattedCount(goal - documentCount))").font(.caption)
                        }
                    } else {
                        Text("\(countOptions.formattedCount(nil)) / \(countOptions.formattedCount(goal))")
                            .font(.caption)
                    }
                }
                HStack {
                    TextField("文字数目標", text: $writingGoalInput,
                              prompt: Text("目標（\(countOptions.unit.title)）"))
                        .textFieldStyle(.roundedBorder)
                    Button("設定") {
                        settingsStore.setWritingGoal(Int(writingGoalInput), for: fileURL)
                    }
                    .disabled((Int(writingGoalInput) ?? 0) <= 0)
                    if state?.writingGoal != nil {
                        Button("解除") {
                            settingsStore.setWritingGoal(nil, for: fileURL)
                            writingGoalInput = ""
                        }
                    }
                }
                let baseline = countOptions == DocumentCountOptions()
                    ? state?.sessionBaselineCharacters : configuredSessionCount?.value
                Text("セッションの増減: \(sessionChangeLabel(documentCount, baseline: baseline))")
                Button("セッションをここから開始") {
                    let baseline = WritingSessionBaseline(text: document.text)
                    sessionBaseline = baseline
                    settingsStore.resetWritingSession(for: fileURL, baseline: baseline)
                }
                .font(.caption)
            } else {
                Text("目標を保存するには書類を保存してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                let baseline = countOptions == DocumentCountOptions()
                    ? sessionBaseline?.characters : configuredSessionCount?.value
                Text("このウインドウの増減: \(sessionChangeLabel(documentCount, baseline: baseline))")
            }
        }
    }

    private func sessionChangeLabel(_ count: Int?, baseline: Int?) -> String {
        guard let count, let baseline else { return countOptions.formattedCount(nil) }
        let change = count - baseline
        let formatted = countOptions.formattedCount(change)
        return change >= 0 ? "+" + formatted : formatted
    }

    private func formatButton(_ command: EditorCommand) -> some View {
        // 実行可否は選択範囲の数や内容に依存するため、選択範囲の変更でこのボタンだけを更新する。
        EditorSelectionReader(selection: editorModel.selectionState) { _ in
            Button {
                command.perform(on: editorModel)
            } label: {
                Label(command.title, systemImage: command.symbolName)
            }
            .help(command.title)
            .disabled(!canEditDocument || !command.canExecute(in: editorModel))
        }
    }
}

private struct MarkdownPrintSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var settings: MarkdownPrintSettings
    let paperSize: NSSize
    let onPrint: (MarkdownPrintSettings) -> Void

    var body: some View {
        Form {
            Section("余白（pt）") {
                TextField("上", value: $settings.topMargin, format: .number)
                TextField("下", value: $settings.bottomMargin, format: .number)
                TextField("左", value: $settings.leftMargin, format: .number)
                TextField("右", value: $settings.rightMargin, format: .number)
            }
            Section("ヘッダーとフッター") {
                Toggle("ヘッダーに書類名を表示", isOn: $settings.header)
                Toggle("フッターにページ番号を表示", isOn: $settings.footer)
            }
            if !settings.isValid(for: paperSize) {
                Text("余白を小さくしてください。本文領域には縦横100pt以上が必要です。")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("印刷…") {
                    dismiss()
                    onPrint(settings)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!settings.isValid(for: paperSize))
            }
        }
        .frame(width: 360)
        .padding(20)
    }
}

private struct MarkdownPlainTextExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var options: MarkdownPlainTextOptions
    let onExport: (MarkdownPlainTextOptions) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("テキスト書き出し").font(.headline)
            Toggle("リンク先のURLを残す", isOn: $options.linkDestinations)
            Toggle("脚注を残す", isOn: $options.footnotes)
            Toggle("画像の説明を残す", isOn: $options.imageDescriptions)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("続ける…") {
                    dismiss()
                    onExport(options)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 320)
        .padding(20)
    }
}

private struct LinkDiagnosticsSheet: View {
    let diagnostics: [MarkdownLinkDiagnostic]
    let isChecking: Bool
    let externalChecks: [MarkdownExternalLinkCheck]
    let isCheckingExternal: Bool
    let source: String
    let onCheckExternal: () -> Void
    let onSelect: (NSRange) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var lineIndexCache = DerivedValueCache<String, MarkdownLineIndex>()
    @State private var selectedRow: Row?
    @State private var didChoose = false

    /// A row of either section. Local and external links are numbered separately.
    private enum Row: Hashable {
        case local(MarkdownLinkDiagnostic.ID)
        case external(MarkdownExternalLinkCheck.ID)
    }

    private func range(of row: Row) -> NSRange? {
        switch row {
        case let .local(id): diagnostics.first(where: { $0.id == id })?.sourceRange
        case let .external(id): externalChecks.first(where: { $0.id == id })?.target.sourceRange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("リンク診断").font(.headline)
                Spacer()
                Button("外部URLを確認") { onCheckExternal() }
                    .disabled(isCheckingExternal)
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if isChecking || isCheckingExternal {
                ProgressView("リンクを確認中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diagnostics.isEmpty && externalChecks.isEmpty {
                ContentUnavailableView("リンクの問題は見つかりません", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let lines = lineIndexCache.value(for: source) { MarkdownLineIndex($0) }
                List(selection: $selectedRow) {
                    if !diagnostics.isEmpty {
                        Section("ローカルリンク") {
                            ForEach(diagnostics) { diagnostic in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(diagnostic.title).fontWeight(.medium)
                                    Text("\(lines.line(containingUTF16Offset: diagnostic.sourceRange.location)) 行: \(diagnostic.detail)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .tag(Row.local(diagnostic.id))
                                .accessibilityElement(children: .combine)
                                .activatesOnClick { choose(diagnostic.sourceRange) }
                            }
                        }
                    }
                    if !externalChecks.isEmpty {
                        Section("外部URL") {
                            ForEach(externalChecks) { check in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(check.status.title).fontWeight(.medium)
                                    Text("\(lines.line(containingUTF16Offset: check.target.sourceRange.location)) 行: \(check.target.url.absoluteString)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let code = check.httpStatus {
                                        Text("HTTP \(code)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .tag(Row.external(check.id))
                                .accessibilityElement(children: .combine)
                                .activatesOnClick { choose(check.target.sourceRange) }
                            }
                        }
                    }
                }
                .activatesSelectionOnReturn(Row.self) { row in
                    if let range = range(of: row) { choose(range) }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 350)
        .padding(20)
    }

    /// The sheet closes when a row opens. A second click or a repeated Return can reach it while
    /// it closes, so only the first one acts.
    private func choose(_ value: NSRange) {
        guard !didChoose else { return }
        didChoose = true
        onSelect(value)
    }
}

private struct MarkdownLintSheet: View {
    let diagnostics: [MarkdownLintDiagnostic]
    let isChecking: Bool
    let source: String
    let disabledRules: Set<MarkdownLintRule>
    let onToggleRule: (MarkdownLintRule, Bool) -> Void
    let onSelect: (MarkdownLintDiagnostic) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var lineIndexCache = DerivedValueCache<String, MarkdownLineIndex>()
    @State private var selectedID: MarkdownLintDiagnostic.ID?
    @State private var didChoose = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Markdown診断").font(.headline)
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack {
                ForEach(MarkdownLintRule.allCases, id: \.self) { rule in
                    Toggle(rule.title, isOn: Binding(
                        get: { !disabledRules.contains(rule) },
                        set: { onToggleRule(rule, $0) }
                    ))
                }
            }
            if isChecking {
                ProgressView("Markdownを確認中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diagnostics.isEmpty {
                ContentUnavailableView("有効な規則で問題は見つかりません", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let lines = lineIndexCache.value(for: source) { MarkdownLineIndex($0) }
                List(diagnostics, selection: $selectedID) { diagnostic in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(diagnostic.rule.title).fontWeight(.medium)
                        Text("\(lines.line(containingUTF16Offset: diagnostic.sourceRange.location)) 行: \(diagnostic.detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .activatesOnClick { choose(diagnostic) }
                }
                .activatesSelectionOnReturn(MarkdownLintDiagnostic.ID.self) { id in
                    if let diagnostic = diagnostics.first(where: { $0.id == id }) { choose(diagnostic) }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 350)
        .padding(20)
    }

    /// The sheet closes when a row opens. A second click or a repeated Return can reach it while
    /// it closes, so only the first one acts.
    private func choose(_ value: MarkdownLintDiagnostic) {
        guard !didChoose else { return }
        didChoose = true
        onSelect(value)
    }
}

private struct TerminologySheet: View {
    let issues: [TerminologyIssue]
    let isChecking: Bool
    let source: String
    let canReplace: Bool
    let hasEntries: Bool
    let onSelect: (TerminologyIssue) -> Void
    let onReplace: (TerminologyIssue) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var replaceFailed = false
    @State private var lineIndexCache = DerivedValueCache<String, MarkdownLineIndex>()
    @State private var selectedID: TerminologyIssue.ID?
    @State private var didChoose = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("用語の表記を確認").font(.headline)
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if isChecking {
                ProgressView("用語を確認中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if issues.isEmpty {
                ContentUnavailableView(hasEntries ? "表記の問題は見つかりません" : "用語辞書に項目がありません",
                                       systemImage: hasEntries ? "checkmark.circle" : "text.book.closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let lines = lineIndexCache.value(for: source) { MarkdownLineIndex($0) }
                // A click on the text or Return moves to the issue, as its Move button does (#60).
                List(issues, selection: $selectedID) { issue in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(issue.prohibited) → \(issue.preferred)")
                                .fontWeight(.medium)
                            Text("\(lines.line(containingUTF16Offset: issue.range.location)) 行")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .activatesOnClick { choose(issue) }
                        Button("移動") { choose(issue) }
                        Button("置換") {
                            if !onReplace(issue) { replaceFailed = true }
                        }
                        .disabled(!canReplace)
                        .help(canReplace ? "推奨表記に置き換える" : "編集表示で置換できます")
                    }
                }
                .activatesSelectionOnReturn(TerminologyIssue.ID.self) { id in
                    if let issue = issues.first(where: { $0.id == id }) { choose(issue) }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 350)
        .padding(20)
        .alert("置換できませんでした", isPresented: $replaceFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("本文が変更されたか編集中のため、置換できませんでした。")
        }
    }

    /// The sheet closes when a row opens. A second click or a repeated Return can reach it while
    /// it closes, so only the first one acts.
    private func choose(_ value: TerminologyIssue) {
        guard !didChoose else { return }
        didChoose = true
        onSelect(value)
    }
}

private struct MarkdownAutoFormatSheet: View {
    let source: String
    let selectedRange: NSRange
    let onApply: (MarkdownAutoFormatPlan) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selectionOnly = false
    @State private var applyFailed = false
    @State private var planCache = DerivedValueCache<PlanKey, MarkdownAutoFormatPlan?>()

    private struct PlanKey: Equatable {
        let source: String
        let selection: NSRange?
    }

    var body: some View {
        // 整形計画は本文と対象範囲が変わった時だけ作り直す。
        let plan = planCache.value(for: PlanKey(source: source,
                                                selection: selectionOnly ? selectedRange : nil)) {
            MarkdownAutoFormat.plan($0.source, selection: $0.selection)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Markdownの自動整形").font(.headline)
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Picker("対象", selection: $selectionOnly) {
                Text("文書全体").tag(false)
                Text("選択範囲の行").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(selectedRange.length == 0)
            Text("箇条書き記号と見出しの空白を揃え、不要な行末空白を除きます。コード、明示改行、フロントマターは保持します。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let plan {
                Text("\(plan.changes.count) 行を変更します。")
                List(plan.changes, id: \.line) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("行 \(change.line)").fontWeight(.semibold)
                        Text("− \(change.before)").foregroundStyle(.secondary)
                        Text("+ \(change.after)")
                    }
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView("変更箇所はありません", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if applyFailed {
                Text("本文が変更されたか編集中のため、整形を適用できませんでした。")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("整形を適用") {
                    guard let plan else { return }
                    if onApply(plan) { dismiss() } else { applyFailed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan == nil)
            }
        }
        .frame(width: 650, height: 450)
        .padding(20)
    }
}

@MainActor
final class PreviewTaskUndoTarget {
    func replaceText(_ newText: String, in text: Binding<String>, undoManager: UndoManager?,
                     canEdit: @escaping () -> Bool = { true },
                     actionName: String = String(localized: "タスクの完了切替")) {
        guard canEdit() else { return }
        let previous = text.wrappedValue
        guard previous != newText else { return }
        text.wrappedValue = newText
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
                target.replaceText(previous, in: text, undoManager: undoManager,
                                   canEdit: canEdit, actionName: actionName)
            }
            undoManager.setActionName(actionName)
        }
    }
}

private struct LinkEditorSheet: View {
    let draft: MarkdownLinkDraft
    let documentContext: DocumentContext
    let analysis: MarkdownAnalysis?
    let onSave: (String, String, String) -> Bool
    let onSaveReference: (String, String) -> Bool
    let onAttach: @MainActor (String, URL, ImageImportMode) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    private enum LinkForm: String, CaseIterable {
        case inline = "URL", reference = "参照ID"
        var title: String { self == .inline ? "URL" : String(localized: "参照ID") }
    }
    @State private var form: LinkForm = .inline
    @State private var label: String
    @State private var destination: String
    @State private var title: String
    @State private var referenceID = ""
    @State private var showsSaveError = false
    @State private var fileCandidates: [FilePathSuggestion] = []
    @State private var headingSuggestions: [HeadingLinkSuggestion] = []
    @State private var attachmentURL: URL?
    @State private var attachmentMode: ImageImportMode = .managedCopy
    @State private var showsAttachmentImporter = false
    @State private var isAttaching = false
    @State private var attachmentError: String?

    init(draft: MarkdownLinkDraft, documentContext: DocumentContext, analysis: MarkdownAnalysis?,
         onSave: @escaping (String, String, String) -> Bool,
         onSaveReference: @escaping (String, String) -> Bool,
         onAttach: @escaping @MainActor (String, URL, ImageImportMode) async throws -> Void) {
        self.draft = draft
        self.documentContext = documentContext
        self.analysis = analysis
        self.onSave = onSave
        self.onSaveReference = onSaveReference
        self.onAttach = onAttach
        _label = State(initialValue: draft.label)
        _destination = State(initialValue: draft.destination)
        _title = State(initialValue: draft.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.isExisting ? "リンクを編集" : "リンクを挿入")
                .font(.headline)
            let referenceIDs = analysis.map(MarkdownLinkCompletion.referenceIDs(in:)) ?? []
            if !referenceIDs.isEmpty {
                Picker("リンク形式", selection: $form) {
                    ForEach(LinkForm.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                .pickerStyle(.segmented)
            }
            Form {
                TextField("表示名", text: $label)
                if form == .inline {
                    TextField("URL", text: $destination)
                    TextField("タイトル（任意）", text: $title)
                } else {
                    Picker("参照ID", selection: $referenceID) {
                        Text("選択してください").tag("")
                        ForEach(referenceIDs, id: \.self) { id in Text(id).tag(id) }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 180)
            if form == .inline && !draft.isExisting {
                HStack {
                    Button("ファイルを選択…") { showsAttachmentImporter = true }
                        .disabled(documentContext.directoryURL == nil || isAttaching)
                    Text(attachmentURL?.lastPathComponent ?? "ファイル未選択")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if attachmentURL != nil {
                    Picker("添付方法", selection: $attachmentMode) {
                        ForEach(ImageImportMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Button("ファイルを添付") { attachFile() }
                        .disabled(isAttaching || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let attachmentError {
                Text(attachmentError).foregroundStyle(.red)
            }
            let fileSuggestions = form == .inline
                ? FilePathCompletion.matches(destination, in: fileCandidates) : []
            if !fileSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("この書類のフォルダ内")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(fileSuggestions) { suggestion in
                        Button {
                            destination = suggestion.path
                        } label: {
                            Label(suggestion.path, systemImage: suggestion.isDirectory ? "folder" : "doc")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("リンク先候補、\(suggestion.path)")
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            }
            if form == .inline && !headingSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("見出し")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(headingSuggestions.prefix(8))) { suggestion in
                        Button {
                            destination = suggestion.destination
                        } label: {
                            Label(suggestion.title, systemImage: "number")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("見出し候補、\(suggestion.title)")
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            }
            if form == .inline && documentContext.directoryURL == nil {
                Text("ファイルへの相対リンクを補完するには、先に書類を保存してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if showsSaveError {
                Text("リンクを保存できません。本文と編集状態を確認してください。")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isExisting ? "更新" : "挿入") {
                    let saved = form == .inline
                        ? onSave(label, destination, title)
                        : onSaveReference(label, referenceID)
                    if saved {
                        dismiss()
                    } else {
                        showsSaveError = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (form == .inline
                           ? destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                           : referenceID.isEmpty))
            }
        }
        .fileImporter(isPresented: $showsAttachmentImporter, allowedContentTypes: [.item],
                      allowsMultipleSelection: false) { outcome in
            switch outcome {
            case let .success(urls):
                attachmentURL = urls.first
                if label == String(localized: "リンク"), let file = urls.first {
                    label = file.deletingPathExtension().lastPathComponent
                }
            case let .failure(error): attachmentError = error.localizedDescription
            }
        }
        .frame(width: 480)
        .padding(20)
        .task(id: documentContext.directoryURL) {
            guard let directory = documentContext.directoryURL else {
                fileCandidates = []
                return
            }
            fileCandidates = await Task.detached(priority: .userInitiated) {
                FilePathCompletion.scan(in: directory)
            }.value
        }
        .task(id: destination) {
            guard let analysis else { headingSuggestions = []; return }
            let query = destination
            let context = documentContext
            let suggestions = await Task.detached(priority: .userInitiated) {
                MarkdownLinkCompletion.headings(for: query, current: analysis, context: context)
            }.value
            if !Task.isCancelled { headingSuggestions = suggestions }
        }
    }

    private func attachFile() {
        guard let attachmentURL else { return }
        isAttaching = true
        attachmentError = nil
        Task {
            do {
                try await onAttach(label, attachmentURL, attachmentMode)
                dismiss()
            } catch {
                attachmentError = error.localizedDescription
            }
            isAttaching = false
        }
    }
}

/// One export, print or rich copy runs at a time per window. A request made while another is
/// running is reported instead of being dropped silently, so the user never assumes a file was
/// written or the clipboard was replaced when nothing happened.
enum DocumentOperationGate {
    static var busyMessage: String {
        String(localized: "別の書き出しまたはコピーを実行中です。完了してから、もう一度お試しください。")
    }

    @MainActor
    static func admit(running: Bool, onError: (String) -> Void) -> Bool {
        guard running else { return true }
        onError(busyMessage)
        return false
    }
}

/// `EditorWorkspace` の再描画に関係しない補助状態。値の変更を SwiftUI に通知しない。
@MainActor
final class EditorWorkspaceTransientState {
    var positionSaveTask: Task<Void, Never>?
    /// スクロール同期で最後に揃えたブロック。同じブロックへの重複した同期を省く。
    var synchronizedBlockID: Int?
}

/// 選択範囲だけを監視し、変更時はこのビューの内容だけを作り直す。
/// カーソル移動でワークスペース全体を再評価しないために使う。
struct EditorSelectionReader<Content: View>: View {
    @ObservedObject var selection: EditorSelectionState
    @ViewBuilder let content: (NSRange) -> Content

    var body: some View { content(selection.selectedRange) }
}

/// 書類の統計を監視し、ステータス欄と内訳の該当部分だけを更新する。
private struct DocumentStatusReader<Content: View>: View {
    @ObservedObject var store: DocumentStatusStore
    @ViewBuilder let content: (DocumentStatusStore) -> Content

    var body: some View { content(store) }
}

extension DocumentCharacterCounts {
    var displayedCount: Int? {
        hasSelection ? selection : document
    }
}

extension DocumentCountOptions {
    func formattedCount(_ value: Int?) -> String {
        guard let value else { return "—" }
        switch unit {
        case .grapheme: return String(localized: "\(value) 文字")
        case .unicodeScalar: return String(localized: "\(value) スカラー")
        case .utf16: return String(localized: "\(value) UTF-16単位")
        case .bytes: return String(localized: "\(value) バイト")
        }
    }
}

/// A failure the user can only acknowledge. Each case has a title and message so the window
/// presents them through a single alert (#29).
enum WorkspacePresentedError: Identifiable, Equatable {
    case missingHeading(String)
    case documentLink(String)
    case htmlExport(String)
    case pdfExport(String)
    case print(String)
    case richCopy(String)
    case plainExport(String)
    case workspaceOpen(String)
    case imageInsert(String)
    case encodingImport(String)
    case workspaceBookmark(String)

    var id: String { title + "\u{1F}" + message }

    var title: String {
        switch self {
        case .missingHeading: String(localized: "見出しが見つかりません")
        case .documentLink: String(localized: "リンク先を開けません")
        case .htmlExport: String(localized: "HTMLを書き出せません")
        case .pdfExport: String(localized: "PDFを書き出せません")
        case .print: String(localized: "印刷できません")
        case .richCopy: String(localized: "書式付きコピーに失敗しました")
        case .plainExport: String(localized: "テキストを書き出せません")
        case .workspaceOpen: String(localized: "ファイルを開けません")
        case .imageInsert: String(localized: "画像を挿入できません")
        case .encodingImport: String(localized: "文字コードの取り込みに失敗")
        case .workspaceBookmark: String(localized: "フォルダを記憶できません")
        }
    }

    var message: String {
        switch self {
        case let .missingHeading(fragment): String(localized: "#\(fragment) に対応する見出しがありません。")
        case let .documentLink(message), let .htmlExport(message), let .pdfExport(message),
             let .print(message), let .richCopy(message), let .plainExport(message),
             let .workspaceOpen(message), let .imageInsert(message), let .encodingImport(message),
             let .workspaceBookmark(message):
            message
        }
    }
}

/// Moves the shared workspace store's failure into the key window's alert. The store is shared
/// by every document window, so only the key window takes it; if none is key, it waits until
/// one is (#61). It reads the window state here so that switching windows does not
/// re-evaluate the whole workspace.
private struct WorkspaceStoreErrorReceiver: ViewModifier {
    @ObservedObject var store: WorkspaceStore
    let present: (WorkspacePresentedError) -> Void
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onChange(of: store.errorMessage, initial: true) { _, _ in take() }
            .onChange(of: controlActiveState) { _, _ in take() }
    }

    private func take() {
        guard let error = WorkspaceErrorQueue.storeError(store.errorMessage,
                                                         isKeyWindow: controlActiveState == .key) else { return }
        store.clearError()
        present(error)
    }
}

/// The failures waiting for a window's alert. A failure that arrives while another is shown
/// waits its turn instead of replacing it, so neither goes unseen (#61). The same failure is
/// queued only once.
struct WorkspaceErrorQueue: Equatable {
    private(set) var current: WorkspacePresentedError?
    private(set) var pending: [WorkspacePresentedError] = []

    /// Between `dismiss()` and `advance()` nothing is shown, but a failure that is already
    /// waiting still goes first, so failures are always shown in the order they arrived.
    mutating func present(_ error: WorkspacePresentedError) {
        guard current != error, !pending.contains(error) else { return }
        if current == nil, pending.isEmpty { current = error } else { pending.append(error) }
    }

    /// Clears the shown failure. `advance()` then shows the next one.
    mutating func dismiss() { current = nil }

    mutating func advance() {
        guard current == nil, !pending.isEmpty else { return }
        current = pending.removeFirst()
    }

    /// The failure a window takes from the shared workspace store: only the key window takes it.
    static func storeError(_ message: String?, isKeyWindow: Bool) -> WorkspacePresentedError? {
        guard isKeyWindow, let message else { return nil }
        return .workspaceBookmark(message)
    }
}

/// Shows `MarkdownEditorModel.notice` for a few seconds at the bottom of the window.
private struct TransientNoticeBanner: View {
    @ObservedObject var model: MarkdownEditorModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(notice.message)
                    .lineLimit(2)
                Button {
                    model.notice = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("閉じる")
                .accessibilityLabel("閉じる")
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 2, y: 1)
            .accessibilityElement(children: .contain)
            .task(id: notice.id) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, model.notice?.id == notice.id { model.notice = nil }
            }
        }
    }
}
