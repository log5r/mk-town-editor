import SwiftUI

private struct MarkdownEditorModelKey: FocusedValueKey {
    typealias Value = MarkdownEditorModel
}

struct DocumentEditingActions {
    let isReadOnly: Bool
    let canToggle: Bool
    let toggle: () -> Void
}

private struct DocumentEditingActionsKey: FocusedValueKey {
    typealias Value = DocumentEditingActions
}

private struct EditorSelectedRangesKey: FocusedValueKey {
    typealias Value = [NSRange]
}

struct FocusModeActions {
    let isActive: Bool
    let toggle: () -> Void
}

private struct FocusModeActionsKey: FocusedValueKey {
    typealias Value = FocusModeActions
}

private struct GoToLineActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct GoToHeadingActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct NavigationHistoryActions {
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void
}

private struct NavigationHistoryActionsKey: FocusedValueKey {
    typealias Value = NavigationHistoryActions
}

struct ZoomActions {
    let adjust: (EditorZoomSurface, Double) -> Void
    let reset: (EditorZoomSurface) -> Void
}

private struct ZoomActionsKey: FocusedValueKey {
    typealias Value = ZoomActions
}

struct DocumentSearchActions {
    let show: (DocumentSearchMode) -> Void
    let showReplacementSets: () -> Void
    let clearHighlights: (() -> Void)?
}

private struct DocumentSearchActionsKey: FocusedValueKey {
    typealias Value = DocumentSearchActions
}

private struct ExportHTMLActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportPDFActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportExternalActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ImportRichTextActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportPortablePackageActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportWorkspaceBatchActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct PageSetupActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct PrintDocumentActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct CopyRichActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportPlainTextActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct OpenQuickFileActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct SearchWorkspaceActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ReplaceWorkspaceActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct CloseFolderActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct OpenEncodingImportActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct TextFormatActions {
    let format: MarkdownTextFormat
    let encoding: MarkdownTextEncoding
    let canEdit: Bool
    let reopen: (() -> Void)?
    let reviewLoss: (() -> Void)?
    let setNewline: (MarkdownTextFormat.Newline) -> Void
    let setBOM: (Bool) -> Void
}

private struct TextFormatActionsKey: FocusedValueKey {
    typealias Value = TextFormatActions
}

struct PreviewSearchActions {
    let show: () -> Void
    let next: () -> Void
    let previous: () -> Void
}

private struct PreviewSearchActionsKey: FocusedValueKey {
    typealias Value = PreviewSearchActions
}

struct PreviewUpdateActions {
    let isPaused: Bool
    let isStale: Bool
    let togglePause: () -> Void
    let refresh: () -> Void
}

private struct PreviewUpdateActionsKey: FocusedValueKey {
    typealias Value = PreviewUpdateActions
}

struct SourceSplitActions {
    let isSplit: Bool
    let orientation: EditorSplitOrientation
    let toggle: () -> Void
    let setOrientation: (EditorSplitOrientation) -> Void
}

private struct SourceSplitActionsKey: FocusedValueKey {
    typealias Value = SourceSplitActions
}

extension FocusedValues {
    var sourceSplitActions: SourceSplitActions? {
        get { self[SourceSplitActionsKey.self] }
        set { self[SourceSplitActionsKey.self] = newValue }
    }
    var documentEditingActions: DocumentEditingActions? {
        get { self[DocumentEditingActionsKey.self] }
        set { self[DocumentEditingActionsKey.self] = newValue }
    }
    var focusModeActions: FocusModeActions? {
        get { self[FocusModeActionsKey.self] }
        set { self[FocusModeActionsKey.self] = newValue }
    }
    var markdownEditorModel: MarkdownEditorModel? {
        get { self[MarkdownEditorModelKey.self] }
        set { self[MarkdownEditorModelKey.self] = newValue }
    }
    /// エディタの選択範囲。選択範囲を監視する子ビューが更新し、選択に依存するメニューの
    /// 有効状態をワークスペース全体の再評価なしで更新する。
    var editorSelectedRanges: [NSRange]? {
        get { self[EditorSelectedRangesKey.self] }
        set { self[EditorSelectedRangesKey.self] = newValue }
    }

    var goToLineAction: (() -> Void)? {
        get { self[GoToLineActionKey.self] }
        set { self[GoToLineActionKey.self] = newValue }
    }
    var goToHeadingAction: (() -> Void)? {
        get { self[GoToHeadingActionKey.self] }
        set { self[GoToHeadingActionKey.self] = newValue }
    }
    var navigationHistoryActions: NavigationHistoryActions? {
        get { self[NavigationHistoryActionsKey.self] }
        set { self[NavigationHistoryActionsKey.self] = newValue }
    }
    var zoomActions: ZoomActions? {
        get { self[ZoomActionsKey.self] }
        set { self[ZoomActionsKey.self] = newValue }
    }
    var documentSearchActions: DocumentSearchActions? {
        get { self[DocumentSearchActionsKey.self] }
        set { self[DocumentSearchActionsKey.self] = newValue }
    }
    var exportHTMLAction: (() -> Void)? {
        get { self[ExportHTMLActionKey.self] }
        set { self[ExportHTMLActionKey.self] = newValue }
    }
    var exportPDFAction: (() -> Void)? {
        get { self[ExportPDFActionKey.self] }
        set { self[ExportPDFActionKey.self] = newValue }
    }
    var exportExternalAction: (() -> Void)? {
        get { self[ExportExternalActionKey.self] }
        set { self[ExportExternalActionKey.self] = newValue }
    }
    var importRichTextAction: (() -> Void)? {
        get { self[ImportRichTextActionKey.self] }
        set { self[ImportRichTextActionKey.self] = newValue }
    }
    var exportPortablePackageAction: (() -> Void)? {
        get { self[ExportPortablePackageActionKey.self] }
        set { self[ExportPortablePackageActionKey.self] = newValue }
    }
    var exportWorkspaceBatchAction: (() -> Void)? {
        get { self[ExportWorkspaceBatchActionKey.self] }
        set { self[ExportWorkspaceBatchActionKey.self] = newValue }
    }
    var pageSetupAction: (() -> Void)? {
        get { self[PageSetupActionKey.self] }
        set { self[PageSetupActionKey.self] = newValue }
    }
    var printDocumentAction: (() -> Void)? {
        get { self[PrintDocumentActionKey.self] }
        set { self[PrintDocumentActionKey.self] = newValue }
    }
    var copyRichAction: (() -> Void)? {
        get { self[CopyRichActionKey.self] }
        set { self[CopyRichActionKey.self] = newValue }
    }
    var exportPlainTextAction: (() -> Void)? {
        get { self[ExportPlainTextActionKey.self] }
        set { self[ExportPlainTextActionKey.self] = newValue }
    }
    var openQuickFileAction: (() -> Void)? {
        get { self[OpenQuickFileActionKey.self] }
        set { self[OpenQuickFileActionKey.self] = newValue }
    }
    var searchWorkspaceAction: (() -> Void)? {
        get { self[SearchWorkspaceActionKey.self] }
        set { self[SearchWorkspaceActionKey.self] = newValue }
    }
    var replaceWorkspaceAction: (() -> Void)? {
        get { self[ReplaceWorkspaceActionKey.self] }
        set { self[ReplaceWorkspaceActionKey.self] = newValue }
    }
    /// 操作中のウインドウが属するフォルダを閉じる。フォルダに属さないウインドウでは `nil`。
    var closeFolderAction: (() -> Void)? {
        get { self[CloseFolderActionKey.self] }
        set { self[CloseFolderActionKey.self] = newValue }
    }
    var openEncodingImportAction: (() -> Void)? {
        get { self[OpenEncodingImportActionKey.self] }
        set { self[OpenEncodingImportActionKey.self] = newValue }
    }
    var textFormatActions: TextFormatActions? {
        get { self[TextFormatActionsKey.self] }
        set { self[TextFormatActionsKey.self] = newValue }
    }
    var previewSearchActions: PreviewSearchActions? {
        get { self[PreviewSearchActionsKey.self] }
        set { self[PreviewSearchActionsKey.self] = newValue }
    }
    var previewUpdateActions: PreviewUpdateActions? {
        get { self[PreviewUpdateActionsKey.self] }
        set { self[PreviewUpdateActionsKey.self] = newValue }
    }
}

struct MarkdownCommands: Commands {
    @FocusedValue(\.documentEditingActions) private var documentEditingActions
    @FocusedValue(\.focusModeActions) private var focusModeActions
    @FocusedValue(\.markdownEditorModel) private var editorModel
    @FocusedValue(\.editorSelectedRanges) private var editorSelectedRanges

    private var editorHasTextSelection: Bool { editorSelectedRanges?.contains { $0.length > 0 } == true }
    @FocusedValue(\.goToLineAction) private var goToLineAction
    @FocusedValue(\.goToHeadingAction) private var goToHeadingAction
    @FocusedValue(\.navigationHistoryActions) private var navigationHistoryActions
    @FocusedValue(\.zoomActions) private var zoomActions
    @FocusedValue(\.documentSearchActions) private var documentSearchActions
    @FocusedValue(\.exportHTMLAction) private var exportHTMLAction
    @FocusedValue(\.exportPDFAction) private var exportPDFAction
    @FocusedValue(\.exportExternalAction) private var exportExternalAction
    @FocusedValue(\.importRichTextAction) private var importRichTextAction
    @FocusedValue(\.exportPortablePackageAction) private var exportPortablePackageAction
    @FocusedValue(\.exportWorkspaceBatchAction) private var exportWorkspaceBatchAction
    @FocusedValue(\.pageSetupAction) private var pageSetupAction
    @FocusedValue(\.printDocumentAction) private var printDocumentAction
    @FocusedValue(\.copyRichAction) private var copyRichAction
    @FocusedValue(\.exportPlainTextAction) private var exportPlainTextAction
    @FocusedValue(\.openQuickFileAction) private var openQuickFileAction
    @FocusedValue(\.searchWorkspaceAction) private var searchWorkspaceAction
    @FocusedValue(\.replaceWorkspaceAction) private var replaceWorkspaceAction
    @FocusedValue(\.openEncodingImportAction) private var openEncodingImportAction
    @FocusedValue(\.textFormatActions) private var textFormatActions
    @FocusedValue(\.previewSearchActions) private var previewSearchActions
    @FocusedValue(\.previewUpdateActions) private var previewUpdateActions
    @FocusedValue(\.sourceSplitActions) private var sourceSplitActions
    /// 操作中のウインドウのフォルダ。フォルダごとにストアが分かれるため、メニューはこれに向ける。
    @FocusedObject private var workspaceStore: WorkspaceStore?
    @ObservedObject var settingsStore: EditorSettingsStore
    let coordinator: WorkspaceWindowCoordinator?

    private var isWorkspaceReadable: Bool {
        workspaceStore?.rootURL != nil && workspaceStore?.isRootUnavailable != true
    }

    // CommandsBuilder accepts at most ten direct children per block.
    var body: some Commands {
        readOnlySaveCommands
        documentCommands
        editingCommands
    }

    @CommandsBuilder
    private var readOnlySaveCommands: some Commands {
        if documentEditingActions?.isReadOnly == true {
            // SwiftUI groups Revert to Saved with Close and Save.
            CommandGroup(replacing: .saveItem) {
                Button("閉じる") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w", modifiers: .command)
                Button("保存") { NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil) }
                    .keyboardShortcut("s", modifiers: .command)
                Button("複製") { NSApp.sendAction(#selector(NSDocument.duplicate(_:)), to: nil, from: nil) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("別名で保存…") { NSApp.sendAction(#selector(NSDocument.saveAs(_:)), to: nil, from: nil) }
                    .keyboardShortcut("s", modifiers: [.command, .shift, .option])
                Button("バージョンを戻す") {}
                    .disabled(true)
            }
        }
    }

    @CommandsBuilder
    private var documentCommands: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("ページ設定…") { pageSetupAction?() }
                .disabled(pageSetupAction == nil)
            Button("印刷…") { printDocumentAction?() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(printDocumentAction == nil)
        }
        CommandGroup(after: .pasteboard) {
            commandButton(.pasteNormalizingWhitespace)
                .disabled(!(NSApp.keyWindow?.firstResponder is EditorTextView))
            Button("改行コードを保持してペースト") {
                (NSApp.keyWindow?.firstResponder as? EditorTextView)?.pastePreservingNewlines()
            }
            .disabled((editorModel?.canExecuteCommand != true && editorModel?.canExecuteMultiSelectionCommand != true) ||
                      !(NSApp.keyWindow?.firstResponder is EditorTextView))
            Button("HTML・RTFとしてコピー") { copyRichAction?() }
                .disabled(copyRichAction == nil || editorModel?.hasActiveEditor != true ||
                          !editorHasTextSelection)
            Divider()
            Button(ContinuityCameraMenu.title) {}.disabled(true)
            Button("連係カメラの利用条件…") { ContinuityCameraMenu.showRequirements() }
            Button("クリップボードの画像からテキストを取り出す…") {
                guard let editor = editorModel?.textView as? EditorTextView, editor.canImportImage else { return }
                editor.beginImageImport(from: editor.imagePasteboard, isCamera: false)
            }
            .disabled((editorModel?.textView as? EditorTextView)?.canImportImage != true)
        }
        CommandMenu("移動") {
            Button("戻る") { navigationHistoryActions?.goBack() }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(navigationHistoryActions?.canGoBack != true)
            Button("進む") { navigationHistoryActions?.goForward() }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(navigationHistoryActions?.canGoForward != true)
            Divider()
            Button("指定行へ移動…") { goToLineAction?() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(goToLineAction == nil)
            Button("見出しへ移動…") { goToHeadingAction?() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(goToHeadingAction == nil)
        }
        CommandMenu("集中モード") {
            Button(focusModeActions?.isActive == true ? "集中モードを終了" : "集中モードを開始") {
                focusModeActions?.toggle()
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(focusModeActions == nil)
        }
        CommandMenu("ワークスペース") {
            // ⌥⌘O belongs to the same command in the File menu; a shortcut can have only one item.
            Button("フォルダを開く…") { coordinator?.chooseFolder() }
                .disabled(coordinator == nil)
            Button("ファイル名で開く…") { openQuickFileAction?() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(openQuickFileAction == nil || !isWorkspaceReadable)
            Button("フォルダ全体を検索…") { searchWorkspaceAction?() }
                .keyboardShortcut("f", modifiers: [.command, .option, .shift])
                .disabled(searchWorkspaceAction == nil || !isWorkspaceReadable)
            Button("複数ファイルを置換…") { replaceWorkspaceAction?() }
                .disabled(replaceWorkspaceAction == nil || !isWorkspaceReadable)
            Button("ファイル一覧を更新") { workspaceStore?.refresh(force: true) }
                .disabled(workspaceStore?.rootURL == nil)
        }
        CommandMenu("文字コード") {
            Button("別の文字コードで読み直す…") { textFormatActions?.reopen?() }
                .disabled(textFormatActions?.reopen == nil)
            Button("保存できない文字…") { textFormatActions?.reviewLoss?() }
                .disabled(textFormatActions?.reviewLoss == nil)
            Button("文字コードを指定して取り込む…") { openEncodingImportAction?() }
                .disabled(openEncodingImportAction == nil)
            Divider()
            Text("改行形式")
            ForEach(MarkdownTextFormat.Newline.allCases) { newline in
                Button {
                    textFormatActions?.setNewline(newline)
                } label: {
                    if textFormatActions?.format.newline == newline {
                        Label(newline.title, systemImage: "checkmark")
                    } else {
                        Text(newline.title)
                    }
                }
                .disabled(textFormatActions?.canEdit != true)
            }
            Divider()
            Button {
                if let format = textFormatActions?.format {
                    textFormatActions?.setBOM(!format.hasUTF8BOM)
                }
            } label: {
                if textFormatActions?.format.hasUTF8BOM == true {
                    Label("UTF-8 BOM", systemImage: "checkmark")
                } else {
                    Text("UTF-8 BOM")
                }
            }
            .disabled(textFormatActions?.canEdit != true || textFormatActions?.encoding != .utf8)
        }
        CommandMenu("取り込み") {
            Button("HTML・RTFからMarkdownへ…") { importRichTextAction?() }
                .disabled(importRichTextAction == nil)
        }
        CommandMenu("表示倍率") {
            Text("編集: \(Int((settingsStore.zoom(for: .editor) * 100).rounded()))%")
            Button("編集を拡大") { zoomActions?.adjust(.editor, 0.1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(zoomActions == nil)
            Button("編集を縮小") { zoomActions?.adjust(.editor, -0.1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(zoomActions == nil)
            Button("編集を標準サイズに戻す") { zoomActions?.reset(.editor) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(zoomActions == nil)
            Divider()
            Text("プレビュー: \(Int((settingsStore.zoom(for: .preview) * 100).rounded()))%")
            Button("プレビューを拡大") { zoomActions?.adjust(.preview, 0.1) }
                .keyboardShortcut("+", modifiers: [.command, .option])
                .disabled(zoomActions == nil)
            Button("プレビューを縮小") { zoomActions?.adjust(.preview, -0.1) }
                .keyboardShortcut("-", modifiers: [.command, .option])
                .disabled(zoomActions == nil)
            Button("プレビューを標準サイズに戻す") { zoomActions?.reset(.preview) }
                .keyboardShortcut("0", modifiers: [.command, .option, .shift])
                .disabled(zoomActions == nil)
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button(sourceSplitActions?.isSplit == true ? "分割を閉じる" : "エディタを分割") {
                sourceSplitActions?.toggle()
            }
            .disabled(sourceSplitActions == nil)
            Picker("エディタの分割方向", selection: Binding(
                get: { sourceSplitActions?.orientation ?? .sideBySide },
                set: { sourceSplitActions?.setOrientation($0) })) {
                ForEach(EditorSplitOrientation.allCases, id: \.self) { orientation in
                    Text(orientation.title).tag(orientation)
                }
            }
            .pickerStyle(.menu)
            .disabled(sourceSplitActions?.isSplit != true)
            Divider()
            Button(previewUpdateActions?.isPaused == true ? "プレビューの自動更新を再開"
                                                         : "プレビューの自動更新を一時停止") {
                previewUpdateActions?.togglePause()
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(previewUpdateActions == nil)
            Button("一時停止中のプレビューを更新") { previewUpdateActions?.refresh() }
                .disabled(previewUpdateActions?.isStale != true)
            // 外観に合わせて切り替えている場合は、現在の外観で使う配色を表示し、選ぶとその側を変える。
            Picker("エディタの配色", selection: Binding(
                get: { settingsStore.themeChoice(for: .editor) },
                set: { settingsStore.selectTheme($0, for: .editor) })) {
                PreviewThemeOptions(target: .editor, settings: settingsStore.app)
            }
            Picker("プレビューの配色", selection: Binding(
                get: { settingsStore.themeChoice(for: .preview) },
                set: { settingsStore.selectTheme($0, for: .preview) })) {
                PreviewThemeOptions(target: .preview, settings: settingsStore.app)
            }
        }
        CommandMenu("書き出し") {
            Button("HTML…") { exportHTMLAction?() }
                .disabled(exportHTMLAction == nil)
            Button("PDF…") { exportPDFAction?() }
                .disabled(exportPDFAction == nil)
            Button("DOCX・ODT・EPUB…") { exportExternalAction?() }
                .disabled(exportExternalAction == nil)
            Button("添付を含むパッケージ…") { exportPortablePackageAction?() }
                .disabled(exportPortablePackageAction == nil)
            Button("複数文書を一括書き出し…") { exportWorkspaceBatchAction?() }
                .disabled(exportWorkspaceBatchAction == nil)
            Button("テキスト…") { exportPlainTextAction?() }
                .disabled(exportPlainTextAction == nil)
        }
    }

    @CommandsBuilder
    private var editingCommands: some Commands {
        if documentEditingActions?.isReadOnly == true {
            CommandGroup(replacing: .undoRedo) {
                Button("取り消す") {}
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(true)
                Button("やり直す") {}
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(true)
            }
        }
        CommandGroup(after: .pasteboard) {
            Button(documentEditingActions?.isReadOnly == true ? "編集を許可" : "編集を禁止") {
                documentEditingActions?.toggle()
            }
            .disabled(documentEditingActions?.canToggle != true)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            if let previewSearchActions {
                Button("検索…") { previewSearchActions.show() }
                    .keyboardShortcut("f", modifiers: .command)
            } else {
                commandButton(.find)
            }
            Button("次を検索") {
                if let previewSearchActions { previewSearchActions.next() }
                else { editorModel?.findNext() }
            }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(previewSearchActions == nil && editorModel == nil)
            Button("前を検索") {
                if let previewSearchActions { previewSearchActions.previous() }
                else { editorModel?.findPrevious() }
            }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(previewSearchActions == nil && editorModel == nil)
            Button("置換…") { editorModel?.showReplaceBar() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(editorModel?.textView?.isEditable != true || documentEditingActions?.isReadOnly == true)
            Button("すべて置換") { editorModel?.replaceAllMatches() }
                .keyboardShortcut("r", modifiers: [.command, .option, .shift])
                .disabled(editorModel?.canExecuteCommand != true)
            Button("選択範囲をすべて置換") { editorModel?.replaceAllInSelection() }
                .disabled(editorModel?.canExecuteCommand != true ||
                          !editorHasTextSelection)
            Divider()
            Button("文書内検索・置換…") { documentSearchActions?.show(.plain) }
                .disabled(documentSearchActions == nil)
            Button("正規表現検索・置換…") { documentSearchActions?.show(.regex) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(documentSearchActions == nil)
            Button("置換セット…") { documentSearchActions?.showReplacementSets() }
                .disabled(documentSearchActions == nil)
            Button("検索の強調表示を解除") { documentSearchActions?.clearHighlights?() }
                .disabled(documentSearchActions?.clearHighlights == nil)
            Divider()
            Menu("空白と字下げ") {
                commandButton(.transformSelection(.normalizeWhitespace))
                    .disabled(!editorHasTextSelection)
                commandButton(.trimTrailingWhitespace)
                commandButton(.convertIndentationToSpaces)
                commandButton(.convertIndentationToTabs)
            }
            Menu("行の操作") {
                commandButton(.sortLinesAscending)
                commandButton(.reverseLines)
                commandButton(.removeDuplicateLines)
                commandButton(.joinLines)
                Divider()
                commandButton(.sortLinesWithOptions)
            }
            Menu("字種とUnicodeの変換") {
                ForEach(EditorCommand.textTransformations.filter { $0 != .transformSelection(.normalizeWhitespace) },
                        id: \.self) { command in
                    commandButton(command)
                }
            }
            .disabled(!editorHasTextSelection || editorModel?.canTransformSelection != true)
            commandButton(.inspectUnicode)
                .disabled(!editorHasTextSelection)
            commandButton(.insertUnicode)
        }

        CommandMenu("Markdown") {
            commandButton(.bold)
            commandButton(.italic)
            commandButton(.strikethrough)
            commandButton(.highlight)
            commandButton(.superscript)
            commandButton(.subscriptText)
            commandButton(.inlineCode)
            Button("絵文字ショートコードを補完") { editorModel?.textView?.complete(nil) }
                .disabled(editorModel?.canExecuteCommand != true)
            Divider()
            commandButton(.link)
            commandButton(.convertLinkForm)
            commandButton(.footnote)
            commandButton(.image)
            commandButton(.table)
            Button("TSV・CSVから表へ変換…") { editorModel?.convertClipboardTable() }
                .disabled(editorModel?.canExecuteCommand != true)
            Menu("表を編集") {
                Button("グリッドで編集…") { editorModel?.presentTableGrid() }
                    .disabled(editorModel?.canPresentTableGrid != true)
                Divider()
                Button("下に行を追加") { editorModel?.editTable(.insertRow) }
                    .disabled(editorModel?.canEditTable(.insertRow) != true)
                Button("行を削除") { editorModel?.editTable(.deleteRow) }
                    .disabled(editorModel?.canEditTable(.deleteRow) != true)
                Divider()
                Button("選択行を上へ移動") { editorModel?.editTable(.moveRowUp) }
                    .disabled(editorModel?.canEditTable(.moveRowUp) != true)
                Button("選択行を下へ移動") { editorModel?.editTable(.moveRowDown) }
                    .disabled(editorModel?.canEditTable(.moveRowDown) != true)
                Divider()
                Button("右に列を追加") { editorModel?.editTable(.insertColumn) }
                    .disabled(editorModel?.canEditTable(.insertColumn) != true)
                Button("列を削除") { editorModel?.editTable(.deleteColumn) }
                    .disabled(editorModel?.canEditTable(.deleteColumn) != true)
                Divider()
                Button("列を左へ移動") { editorModel?.editTable(.moveColumnLeft) }
                    .disabled(editorModel?.canEditTable(.moveColumnLeft) != true)
                Button("列を右へ移動") { editorModel?.editTable(.moveColumnRight) }
                    .disabled(editorModel?.canEditTable(.moveColumnRight) != true)
                Divider()
                Button("選択列で昇順にソート") { editorModel?.editTable(.sortRowsAscending) }
                    .disabled(editorModel?.canEditTable(.sortRowsAscending) != true)
                Button("選択列で降順にソート") { editorModel?.editTable(.sortRowsDescending) }
                    .disabled(editorModel?.canEditTable(.sortRowsDescending) != true)
                Divider()
                Picker("選択列の配置", selection: Binding<MarkdownTable.Alignment?>(
                    get: { editorModel?.selectedTableAlignment },
                    set: { if let alignment = $0 { editorModel?.editTable(.alignColumn(alignment)) } }
                )) {
                    Text("左揃え").tag(MarkdownTable.Alignment.leading as MarkdownTable.Alignment?)
                    Text("中央揃え").tag(MarkdownTable.Alignment.center as MarkdownTable.Alignment?)
                    Text("右揃え").tag(MarkdownTable.Alignment.trailing as MarkdownTable.Alignment?)
                }
                .disabled(editorModel?.selectedTableAlignment == nil)
                Divider()
                Button("表を整形") { editorModel?.editTable(.formatTable) }
                    .disabled(editorModel?.canEditTable(.formatTable) != true)
            }
            Menu("見出しレベル") {
                commandButton(.heading(level: 0))
                Divider()
                ForEach(1...6, id: \.self) { level in
                    commandButton(.heading(level: level))
                }
            }
            commandButton(.quote)
            commandButton(.plainBlock)
            commandButton(.removeFormatting)
            commandButton(.tableOfContents)
            commandButton(.renumberList)
            commandButton(.duplicateLines)
            commandButton(.moveLinesUp)
            commandButton(.moveLinesDown)
            commandButton(.deleteLines)
            commandButton(.comment)
            commandButton(.expandSelection)
            commandButton(.shrinkSelection)
            commandButton(.selectNextOccurrence)
            commandButton(.toggleFold)
            commandButton(.unfoldAll)
            commandButton(.snippet)
            commandButton(.commandPalette)
            commandButton(.unorderedList)
            commandButton(.orderedList)
            commandButton(.taskList)
            commandButton(.indentList)
            commandButton(.outdentList)
            commandButton(.toggleTaskCompletion)
            Menu("コードブロック") {
                commandButton(.codeBlock(language: nil))
                Divider()
                ForEach(MarkdownCodeLanguage.allCases, id: \.self) { language in
                    commandButton(.codeBlock(language: language))
                }
            }
            commandButton(.horizontalRule)
            Divider()
            Picker("画像ドロップ", selection: Binding(
                get: { settingsStore.imageImportMode(for: nil) },
                set: { settingsStore.setImageImportMode($0) }
            )) {
                ForEach(ImageImportMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        }
    }

    @ViewBuilder
    private func commandButton(_ command: EditorCommand) -> some View {
        let button = Button(command.title) { command.perform(on: editorModel) }
            .disabled(!command.canExecute(in: editorModel))
        if let shortcut = settingsStore.shortcut(for: command), let key = shortcut.keyEquivalent {
            button.keyboardShortcut(key, modifiers: shortcut.modifiers)
        } else {
            button
        }
    }
}
