import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MarkdownTextEditor: NSViewRepresentable {
    @Binding var text: String
    let model: MarkdownEditorModel
    var document: Binding<MarkdownDocument>?
    var pane: EditorSourcePane = .primary
    var session: MarkdownEditorSession?
    var textStyle: EditorTextStyle = EditorTextStyle()
    var layoutOptions: EditorLayoutOptions = EditorLayoutOptions()
    var sharedSnapshot: DocumentSnapshot?
    var usesSharedAnalysis = false
    var imageImportMode: ImageImportMode = .managedCopy
    var tableAddsRowOnTab = true
    var proofing = EditorProofingSettings()
    var proofingSettingsStore: EditorSettingsStore?
    var snippets: [EditorSnippet] = []
    var whitespaceOptions = EditorWhitespaceOptions()
    var whitespaceEditingOptions = EditorWhitespaceEditingOptions()
    var textTransformationOptions = EditorTextTransformationOptions()
    var highlights = EditorHighlightSettings()
    var isEditable = true
    var onImageDrop: ((URL, Int) -> Void)?
    var onImagePaste: ((Data) -> Void)?
    var reportsMinimapSourceLocations = false
    var onVisibleSourceChange: ((Int) -> Void)?
    var documentContext = DocumentContext(fileURL: nil)
    var loadsExternalLinkPreviews = false
    var usesInlineLivePresentation = false
    var usesTypewriterMode = false
    /// 編集画面の配色。
    var theme: PreviewTheme = .navy

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, model: model, document: document, pane: pane, session: session)
    }

    func makeNSView(context: Context) -> NSScrollView {
        model.beginViewUpdate()
        defer { model.endViewUpdate() }
        let scrollView = EditorScrollView()
        scrollView.contentView = EditorClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !layoutOptions.wrapsLines
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        // AppKit defaults to unclipped drawing on macOS 14+. Keep the ruler and
        // scroll background out of the shared window toolbar.
        scrollView.clipsToBounds = true
        scrollView.drawsBackground = true

        let textView = EditorTextView()
        textView.placeholder = String(localized: "Markdown で書き始めましょう。")
        textView.layoutManager?.delegate = textView
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.updateEditorEditability(isEditable)
        textView.isSelectable = true
        textView.allowsUndo = session == nil
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textStyle.apply(to: textView)
        textView.whitespaceOptions = whitespaceOptions
        textView.whitespaceTabWidth = textStyle.tabWidth
        textView.documentFormat = document?.wrappedValue.format ?? MarkdownTextFormat()
        context.coordinator.appliedTextStyle = textStyle
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        scrollView.documentView = textView
        textView.pageGuideColumn = layoutOptions.showsPageGuide ? layoutOptions.pageGuideColumn : nil
        layoutOptions.apply(to: textView, in: scrollView)
        // スクロールビューに組み込む前に本文があると、フォントや余白の設定と
        // 再描画の要求で、表示幅が決まる前に全文が同期レイアウトされる。
        textView.replaceEditorText(with: text)
        textView.refreshInvisibles()
        scrollView.applyScrollPastEnd(layoutOptions)
        scrollView.onLayout = { [weak textView, weak scrollView, weak coordinator = context.coordinator] in
            guard let textView, let scrollView, let coordinator,
                  let options = coordinator.appliedLayoutOptions else { return }
            options.synchronizeWidth(of: textView, in: scrollView)
            coordinator.scheduleVisibleSourceChange()
        }
        context.coordinator.appliedLayoutOptions = layoutOptions
        model.listIndentWidth = layoutOptions.listIndentWidth
        model.codeIndentWidth = layoutOptions.codeIndentWidth
        model.configureWhitespaceEditing(whitespaceEditingOptions, source: text,
                                         fileURL: documentContext.fileURL, tabWidth: textStyle.tabWidth)
        model.tableAddsRowOnTab = tableAddsRowOnTab
        model.snippets = snippets
        let lineNumberRuler = MarkdownLineNumberRulerView(scrollView: scrollView, editor: textView)
        scrollView.verticalRulerView = lineNumberRuler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = layoutOptions.showsLineNumbers
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.documentUndoManager = context.environment.undoManager
        context.coordinator.lineNumberRuler = lineNumberRuler
        let palette = EditorThemePalette(theme: theme)
        palette.apply(to: textView, in: scrollView)
        context.coordinator.palette = palette
        scrollView.onManualScroll = { [weak coordinator = context.coordinator] in
            coordinator?.manualScrollDidStart()
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(context.coordinator,
            selector: #selector(Coordinator.liveScrollDidStart(_:)),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(context.coordinator,
            selector: #selector(Coordinator.liveScrollDidEnd(_:)),
            name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        if session != nil {
            NotificationCenter.default.addObserver(context.coordinator,
                selector: #selector(Coordinator.findBarDidBeginEditing(_:)),
                name: NSControl.textDidBeginEditingNotification, object: nil)
        }
        context.coordinator.isRestoringSession = true
        model.connect(textView, scrollView: scrollView, pane: pane)
        textView.commandModel = model
        session?.attach(context.coordinator)
        textView.imageImportMode = imageImportMode
        textView.onImageDrop = onImageDrop
        textView.onImagePaste = onImagePaste
        model.markdownDialect = documentContext.markdownDialect
        model.textTransformationOptions = textTransformationOptions
        textView.hoverDocumentContext = documentContext
        textView.loadsExternalLinkPreviews = loadsExternalLinkPreviews
        textView.registerForDraggedTypes([.fileURL])
        context.coordinator.sharedSnapshot = sharedSnapshot
        context.coordinator.usesSharedAnalysis = usesSharedAnalysis
        context.coordinator.usesInlineLivePresentation = usesInlineLivePresentation
        context.coordinator.usesTypewriterMode = usesTypewriterMode
        context.coordinator.reportsMinimapSourceLocations = reportsMinimapSourceLocations
        context.coordinator.onVisibleSourceChange = onVisibleSourceChange
        context.coordinator.proofingSettingsStore = proofingSettingsStore
        context.coordinator.proofing = proofing
        context.coordinator.applyProofing()
        context.coordinator.refreshSyntax()
        layoutOptions.synchronizeWidth(of: textView, in: scrollView)
        context.coordinator.isRestoringSession = false
        textView.applyHighlights(highlights, palette: palette)
        textView.onFocused = { [weak coordinator = context.coordinator] in
            coordinator?.editorDidGainFocus()
        }
        textView.onBlurred = { [weak coordinator = context.coordinator] in
            Task { @MainActor [weak coordinator] in coordinator?.refreshSyntax() }
        }
        scrollView.onWindowAttached = { [weak textView, weak model, weak coordinator = context.coordinator, weak scrollView] in
            guard let textView, let model, let coordinator, let scrollView else { return }
            model.beginViewUpdate()
            defer { model.endViewUpdate() }
            coordinator.isRestoringSession = true
            model.restoreScroll(in: scrollView)
            coordinator.isRestoringSession = false
            coordinator.scheduleVisibleSourceChange()
            model.restoreFocusIfNeeded(textView)
        }
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.model.beginViewUpdate()
        defer { coordinator.model.endViewUpdate() }
        NotificationCenter.default.removeObserver(coordinator, name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.removeObserver(coordinator, name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.removeObserver(coordinator, name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        NotificationCenter.default.removeObserver(coordinator, name: NSControl.textDidBeginEditingNotification, object: nil)
        coordinator.cancelTypewriterFollow()
        coordinator.cancelVisibleSourceChange()
        coordinator.session?.detach(coordinator)
        if let textView = scrollView.documentView as? NSTextView {
            (textView as? EditorTextView)?.cancelLinkHover()
            (textView as? EditorTextView)?.cancelTransientHighlights()
            coordinator.model.disconnect(textView, scrollView: scrollView, pane: coordinator.pane)
        }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        model.beginViewUpdate()
        defer { model.endViewUpdate() }
        guard let textView = scrollView.documentView as? EditorTextView else { return }
        context.coordinator.document = document
        context.coordinator.documentUndoManager = context.environment.undoManager
        let format = document?.wrappedValue.format ?? MarkdownTextFormat()
        let sourceChanged = !MarkdownTextFormat.identicalText(textView.editorSource, text)
        if textView.documentFormat != format || textView.hoverDocumentContext.fileURL != documentContext.fileURL ||
            (sourceChanged && !textView.hasMarkedText()) {
            context.coordinator.invalidateNewlineUndo()
        }
        if textView.whitespaceOptions != whitespaceOptions || textView.whitespaceTabWidth != textStyle.tabWidth ||
            textView.documentFormat != format {
            textView.whitespaceOptions = whitespaceOptions
            textView.whitespaceTabWidth = textStyle.tabWidth
            textView.documentFormat = format
            textView.refreshInvisibles()
        }
        textView.updateEditorEditability(isEditable)
        textView.imageImportMode = imageImportMode
        textView.onImageDrop = onImageDrop
        textView.onImagePaste = onImagePaste
        if textView.hoverDocumentContext != documentContext ||
            textView.loadsExternalLinkPreviews != loadsExternalLinkPreviews {
            textView.cancelLinkHover()
        }
        model.markdownDialect = documentContext.markdownDialect
        model.textTransformationOptions = textTransformationOptions
        textView.hoverDocumentContext = documentContext
        textView.loadsExternalLinkPreviews = loadsExternalLinkPreviews
        context.coordinator.sharedSnapshot = sharedSnapshot
        context.coordinator.usesSharedAnalysis = usesSharedAnalysis
        context.coordinator.usesInlineLivePresentation = usesInlineLivePresentation
        context.coordinator.usesTypewriterMode = usesTypewriterMode
        if !usesTypewriterMode { context.coordinator.cancelTypewriterFollow() }
        context.coordinator.reportsMinimapSourceLocations = reportsMinimapSourceLocations
        context.coordinator.onVisibleSourceChange = onVisibleSourceChange
        context.coordinator.proofingSettingsStore = proofingSettingsStore
        context.coordinator.proofing = proofing
        context.coordinator.applyProofing()
        if context.coordinator.palette.theme != theme.editorColors {
            // 字句の色は下の refreshSyntax が新しい配色で当て直す。
            let palette = EditorThemePalette(theme: theme)
            palette.apply(to: textView, in: scrollView)
            context.coordinator.palette = palette
        }
        textView.applyHighlights(highlights, palette: context.coordinator.palette)
        if context.coordinator.appliedLayoutOptions != layoutOptions {
            textView.pageGuideColumn = layoutOptions.showsPageGuide ? layoutOptions.pageGuideColumn : nil
            layoutOptions.apply(to: textView, in: scrollView)
            (scrollView as? EditorScrollView)?.applyScrollPastEnd(layoutOptions)
            context.coordinator.appliedLayoutOptions = layoutOptions
            context.coordinator.lineNumberRuler?.refresh()
        }
        context.coordinator.model.listIndentWidth = layoutOptions.listIndentWidth
        context.coordinator.model.codeIndentWidth = layoutOptions.codeIndentWidth
        model.configureWhitespaceEditing(whitespaceEditingOptions, source: text,
                                         fileURL: documentContext.fileURL, tabWidth: textStyle.tabWidth)
        context.coordinator.model.tableAddsRowOnTab = tableAddsRowOnTab
        context.coordinator.model.snippets = snippets
        if context.coordinator.appliedTextStyle != textStyle {
            textStyle.apply(to: textView)
            context.coordinator.appliedTextStyle = textStyle
            context.coordinator.lineNumberRuler?.refresh()
        }
        layoutOptions.synchronizeWidth(of: textView, in: scrollView)
        context.coordinator.scheduleVisibleSourceChange()
        // Input methods keep composed text marked until the user confirms it, and marked text is
        // not reported to the binding. Replacing the contents here would destroy the composition
        // (AppKit then asks the input method to commit) and drop the text being typed. The
        // committed text reaches the binding through textDidChange once the composition ends.
        guard sourceChanged, !textView.hasMarkedText() else {
            context.coordinator.refreshSyntax()
            return
        }
        let selections = textView.editorSelectedRanges
        let origin = scrollView.contentView.bounds.origin
        textView.clearFolds()
        textView.approvedEdit = nil
        textView.replaceEditorText(with: text)
        textView.refreshInvisibles()
        context.coordinator.applyProofing()
        context.coordinator.refreshSyntax()
        layoutOptions.synchronizeWidth(of: textView, in: scrollView)
        context.coordinator.lineNumberRuler?.refresh()
        let length = (text as NSString).length
        var restored: [NSRange] = []
        for selection in selections {
            let location = min(max(0, selection.location), length)
            let range = NSRange(location: location,
                                length: min(max(0, selection.length), length - location))
            if !restored.contains(range) { restored.append(range) }
        }
        textView.setEditorSelectedRanges(restored, affinity: .upstream)
        model.restoreScroll(in: scrollView, to: origin)
        textView.refreshHighlights()
        Task { @MainActor [weak scrollView, weak model] in
            guard let scrollView, let model,
                  model.textView === scrollView.documentView else { return }
            model.scrollDidChange(scrollView.contentView.bounds.origin, in: scrollView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        let model: MarkdownEditorModel
        let pane: EditorSourcePane
        weak var session: MarkdownEditorSession?
        weak var documentUndoManager: UndoManager?
        var document: Binding<MarkdownDocument>?
        private var characterEdit: (range: NSRange, delta: Int)?
        private var characterEditCount = 0
        private var isApplyingSessionSource = false
        private weak var newlineUndoManager: UndoManager?
        private var restoredFormat: MarkdownTextFormat?
        weak var textView: NSTextView? {
            didSet { observeProofingEdits() }
        }
        weak var scrollView: NSScrollView?
        weak var lineNumberRuler: MarkdownLineNumberRulerView?
        var appliedTextStyle: EditorTextStyle?
        var appliedLayoutOptions: EditorLayoutOptions?
        var sharedSnapshot: DocumentSnapshot? {
            didSet { model.sharedSnapshot = sharedSnapshot }
        }
        var usesSharedAnalysis = false {
            didSet { model.usesSharedAnalysis = usesSharedAnalysis }
        }
        var usesInlineLivePresentation = false
        var usesTypewriterMode = false
        var reportsMinimapSourceLocations = false
        /// 構文の色を当てる配色。変わると次の `refreshSyntax` で全体を塗り直す。
        var palette = EditorThemePalette.navy
        private var lastManualScroll = Date.distantPast
        private var isUserScrolling = false
        private var typewriterFollowTask: Task<Void, Never>?
        private var visibleSourceChangeTask: Task<Void, Never>?
        private var shouldNotifyPreviewOfVisibleSource = false
        weak var proofingSettingsStore: EditorSettingsStore?
        var proofing = EditorProofingSettings()
        private var proofingSource: String?
        private var proofingDialect: MarkdownDialect?
        private var protectedProofingRanges: [MarkdownProofingContext.ProtectedRange] = []
        /// The ranges exactly as analysed for `proofingSource`, before any edit shifted them.
        private var proofingSourceRanges: [MarkdownProofingContext.ProtectedRange] = []
        /// Whether the text changed since `proofingSource`, so new inline code is not yet in the ranges.
        private var proofingRangesArePending = false
        /// Set when an edit replaced all of the previous text (a reload or select-all paste): no
        /// range of the old text says where code is, so checking waits for a matching analysis.
        private var proofingRangesWereDiscarded = false
        private var liveProofingRanges: (source: String, dialect: MarkdownDialect,
                                         ranges: [MarkdownProofingContext.ProtectedRange])?
        var onVisibleSourceChange: ((Int) -> Void)?
        private var highlightedSource: String?
        private var highlightedSnapshotSource: String?
        private var highlightedDialect: MarkdownDialect?
        private var highlightedWithSharedAnalysis: Bool?
        private var highlightedWithLivePresentation: Bool?
        private var highlightedPalette: EditorThemePalette?
        private var inlineLiveDisplay: MarkdownInlineLiveDisplay?
        var isRestoringSession = false

        init(text: Binding<String>, model: MarkdownEditorModel, document: Binding<MarkdownDocument>? = nil,
             pane: EditorSourcePane = .primary, session: MarkdownEditorSession? = nil) {
            _text = text
            self.model = model
            self.document = document
            self.pane = pane
            self.session = session
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingSessionSource, let textView, textView.isEditable else { return }
            if let editor = textView as? EditorTextView,
               editor.isChangingEditability || (session != nil && editor.isUpdatingMarkedText) { return }
            (textView as? EditorTextView)?.clearFolds()
            var source = textView.editorSource
            source.makeContiguousUTF8()
            publish(source, from: textView)
            if let editor = textView as? EditorTextView {
                editor.refreshInvisibles()
                editor.refreshHighlights()
            }
            applyProofing()
            refreshSyntax()
            if let scrollView, let options = appliedLayoutOptions {
                options.synchronizeWidth(of: textView, in: scrollView)
            }
            lineNumberRuler?.refresh()
            scheduleVisibleSourceChange()
            scheduleTypewriterFollow()
        }

        private func publish(_ source: String, from textView: NSTextView) {
            guard let document, let editor = textView as? EditorTextView else {
                let previous = text
                text = source
                session?.didEdit(from: self, manager: (textView as? EditorTextView)?.sourceUndoManager,
                    binding: _text, document: nil, previous: previous, updated: source,
                    previousFormat: nil, updatedFormat: nil, editedRange: takeCharacterEdit(),
                    disjointEdits: (textView as? EditorTextView)?.pendingDisjointEdits,
                    typedText: (textView as? EditorTextView)?.coalescibleInsertion)
                return
            }
            var updated = document.wrappedValue
            let previousFormat = updated.format
            let undoManager = editor.sourceUndoManager
            let undoing = undoManager?.isUndoing == true || undoManager?.isRedoing == true
            let paste = editor.pendingPaste
            if !undoing, let edit = editor.pendingMultipleEdit,
               previousFormat.hasMixedNewlines || edit.preservingNewlines {
                var edited = updated
                if edit.apply(to: &edited, source: source) {
                    updated = edited
                } else {
                    updated.text = source
                }
            } else if !undoing, let edit = editor.approvedEdit,
               previousFormat.hasMixedNewlines || paste?.preserve == true,
               paste != nil || edit.range.length == 0 || !edit.replacement.utf8.contains(10) {
                // In adjacent blank lines a diff of the two strings cannot locate the edit.
                // Use the range approved by AppKit, including when only the stored endings change.
                if !updated.acceptEditorText(source, replacing: edit.range,
                                             with: paste?.raw ?? edit.replacement,
                                             preservingNewlines: paste?.preserve == true) {
                    updated.text = source
                }
            } else {
                updated.text = source
            }
            editor.approvedEdit = nil
            if session == nil, let undoManager, !undoing, previousFormat != updated.format {
                registerFormatUndo(from: updated.format, to: previousFormat, in: undoManager)
            }
            guard let session else {
                document.wrappedValue = updated
                editor.documentFormat = updated.format
                return
            }
            let previous = document.wrappedValue.text
            session.write(updated, to: document, using: undoManager)
            let current = document.wrappedValue
            editor.documentFormat = current.format
            session.didEdit(from: self, manager: undoManager,
                binding: _text, document: document, previous: previous, updated: current.text,
                previousFormat: previousFormat, updatedFormat: current.format, editedRange: takeCharacterEdit(),
                disjointEdits: editor.pendingDisjointEdits, typedText: editor.coalescibleInsertion)
        }

        private func takeCharacterEdit() -> (range: NSRange, delta: Int)? {
            defer {
                characterEdit = nil
                characterEditCount = 0
            }
            return characterEditCount == 1 ? characterEdit : nil
        }

        /// Put a committed document edit into this pane without another round of binding
        /// writes or undo registration. The text storage and selection belong to this view.
        fileprivate func synchronizeSource(previous: String, updated: String, format: MarkdownTextFormat?,
                                            changes: [CollaborativeTextReplacement]) {
            guard let editor = textView as? EditorTextView, !editor.hasMarkedText() else { return }
            let source = editor.editorSource
            let sourceChanged = !MarkdownTextFormat.identicalText(source, updated)
            if let format { editor.documentFormat = format }
            if sourceChanged {
                isApplyingSessionSource = true
                defer { isApplyingSessionSource = false }
                let edits = MarkdownTextFormat.identicalText(source, previous)
                    ? changes : CollaborativeTextReplacement.between(source, updated).map { [$0] } ?? []
                editor.clearFolds()
                editor.approvedEdit = nil
                if let storage = editor.textStorage, let first = edits.first {
                    func mapped(_ selection: NSRange) -> NSRange {
                        edits.reversed().reduce(selection) { $1.mapped($0) }
                    }
                    let selections = editor.editorSelectedRanges.map(mapped)
                    let anchor = editor.scrollAnchor()
                    storage.beginEditing()
                    for edit in edits.reversed() {
                        editor.replaceEditorCharacters(in: edit.range, with: edit.replacement)
                    }
                    storage.endEditing()
                    editor.setEditorSelectedRanges(selections, affinity: .upstream)
                    if let anchor, first.range.location <= anchor.location {
                        let position = mapped(NSRange(location: anchor.location, length: 0))
                        editor.restoreScrollAnchor(at: position.location, offset: anchor.offset)
                    }
                }
            }
            characterEdit = nil
            characterEditCount = 0
            editor.refreshInvisibles()
            editor.refreshHighlights()
            applyProofing()
            refreshSyntax()
            if let scrollView, let options = appliedLayoutOptions {
                options.synchronizeWidth(of: editor, in: scrollView)
            }
            lineNumberRuler?.refresh()
            scheduleVisibleSourceChange()
        }

        fileprivate func compositionDidEnd() {
            guard session != nil, !isApplyingSessionSource, let editor = textView as? EditorTextView,
                  editor.isEditable, !editor.isChangingEditability, !editor.hasMarkedText(),
                  !MarkdownTextFormat.identicalText(document?.wrappedValue.text ?? text, editor.editorSource)
            else { return }
            editor.didChangeText()
        }

        fileprivate func discardCompositionForUndo() {
            guard let editor = textView as? EditorTextView, editor.hasMarkedText() else { return }
            isApplyingSessionSource = true
            defer { isApplyingSessionSource = false }
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() { editor.unmarkText() }
        }

        // NSTextView's undo actions contain the normalized editor text. Restore its saved
        // line endings once AppKit has finished every text replacement in the same group.
        private func registerFormatUndo(from current: MarkdownTextFormat, to previous: MarkdownTextFormat,
                                        in manager: UndoManager) {
            if newlineUndoManager !== manager {
                for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                    NotificationCenter.default.removeObserver(self, name: name, object: newlineUndoManager)
                    NotificationCenter.default.addObserver(self, selector: #selector(restoreNewlineFormat),
                                                           name: name, object: manager)
                }
                newlineUndoManager = manager
            }
            manager.registerUndo(withTarget: self) { [weak manager] coordinator in
                guard let manager else { return }
                coordinator.restoredFormat = previous
                coordinator.registerFormatUndo(from: previous, to: current, in: manager)
            }
        }

        func invalidateNewlineUndo() {
            newlineUndoManager?.removeAllActions(withTarget: self)
            restoredFormat = nil
        }

        @objc private func restoreNewlineFormat() {
            guard var format = restoredFormat, let document else { return }
            restoredFormat = nil
            guard format.matchesNewlineCount(in: document.wrappedValue.text) else { return }
            format.hasUTF8BOM = document.wrappedValue.format.hasUTF8BOM
            newlineUndoManager?.disableUndoRegistration()
            defer { newlineUndoManager?.enableUndoRegistration() }
            document.wrappedValue.format = format
            if let editor = textView as? EditorTextView {
                editor.documentFormat = format
                editor.refreshInvisibles()
            }
        }

        @MainActor func manualScrollDidStart() {
            lastManualScroll = Date()
            cancelTypewriterFollow()
        }

        func editorDidGainFocus() {
            guard let textView else { return }
            model.editorDidGainFocus(textView)
            applyProofingLanguage()
            refreshSyntax()
            scheduleVisibleSourceChange(notifiesPreview: session != nil)
        }

        @objc func findBarDidBeginEditing(_ notification: Notification) {
            guard let control = notification.object as? NSControl,
                  let bar = scrollView?.findBarView, control.isDescendant(of: bar) else { return }
            editorDidGainFocus()
        }

        @MainActor @objc func liveScrollDidStart(_ notification: Notification) {
            isUserScrolling = true
            manualScrollDidStart()
        }

        @MainActor @objc func liveScrollDidEnd(_ notification: Notification) {
            isUserScrolling = false
            lastManualScroll = Date()
        }

        @MainActor func cancelTypewriterFollow() {
            typewriterFollowTask?.cancel()
            typewriterFollowTask = nil
        }

        @MainActor private func scheduleTypewriterFollow() {
            cancelTypewriterFollow()
            guard usesTypewriterMode else { return }
            typewriterFollowTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled else { return }
                self?.followTypingIfAppropriate()
            }
        }

        @MainActor func followTypingIfAppropriate() {
            guard usesTypewriterMode, let textView, let scrollView,
                  textView.window?.firstResponder === textView else { return }
            scrollView.layoutSubtreeIfNeeded()
            guard let lineMidY = TypewriterScrolling.lineMidY(for: textView,
                at: textView.selectedRange().location) else { return }
            let clip = scrollView.contentView
            let visible = clip.bounds.height
            let document = clip.documentRect.height
            guard let target = TypewriterScrolling.targetOrigin(
                lineMidY: lineMidY, visibleHeight: visible, documentHeight: document,
                currentOrigin: clip.bounds.origin.y,
                secondsSinceManualScroll: Date().timeIntervalSince(lastManualScroll),
                isUserScrolling: isUserScrolling, isComposing: textView.hasMarkedText())
            else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
            scrollView.reflectScrolledClipView(clip)
        }

        @MainActor func refreshSyntax() {
            guard let textView, !textView.hasMarkedText() else { return }
            let source = textView.editorSource
            let dialect = model.markdownDialect
            let snapshot = sharedSnapshot.flatMap {
                $0.matches(source: source, dialect: dialect) ? $0 : nil
            }
            let snapshotSource = snapshot?.source
            // TextKit adjusts existing temporary colors as the text changes. Keep them
            // until matching analysis arrives instead of clearing them on every keystroke.
            // Inline marker ranges also belong to the old source and must not be reapplied.
            if usesSharedAnalysis && snapshot == nil { return }
            let needsBase = !MarkdownTextFormat.identicalText(highlightedSource, source) ||
                !MarkdownTextFormat.identicalText(highlightedSnapshotSource, snapshotSource) ||
                highlightedDialect != dialect ||
                highlightedWithSharedAnalysis != usesSharedAnalysis ||
                highlightedWithLivePresentation != usesInlineLivePresentation ||
                highlightedPalette != palette
            if needsBase {
                let analysis = snapshot?.analysis ?? MarkdownAnalysis(source, dialect: dialect)
                let displaySpans = usesSharedAnalysis ? snapshot?.syntaxSpans
                    : MarkdownSyntaxHighlighter.spans(in: source, analysis: analysis)
                if let session, let snapshot, usesSharedAnalysis {
                    MarkdownSyntaxHighlighter.apply(to: textView, runs: session.syntaxRuns(in: snapshot),
                                                    palette: palette)
                } else {
                    MarkdownSyntaxHighlighter.apply(to: textView, spans: displaySpans ?? [], palette: palette)
                }
                if usesInlineLivePresentation,
                   let displaySpans {
                    let ranges = if let session, let snapshot, usesSharedAnalysis {
                        session.inlineMarkerRanges(in: snapshot)
                    } else {
                        MarkdownInlineLivePresentation.markerRanges(in: source, spans: displaySpans,
                                                                    analysis: analysis)
                    }
                    inlineLiveDisplay = MarkdownInlineLiveDisplay(textView: textView,
                                                                  ranges: ranges)
                } else {
                    inlineLiveDisplay = nil
                }
                highlightedSource = source
                highlightedSnapshotSource = snapshotSource
                highlightedDialect = dialect
                highlightedWithSharedAnalysis = usesSharedAnalysis
                highlightedWithLivePresentation = usesInlineLivePresentation
                highlightedPalette = palette
            }
            let selections = textView.window?.firstResponder === textView ? textView.editorSelectedRanges : []
            inlineLiveDisplay?.update(in: textView,
                activeLines: MarkdownInlineLivePresentation.activeLines(in: source, selections: selections),
                force: needsBase)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, model.textView === textView else { return }
            model.beginViewUpdate()
            defer { model.endViewUpdate() }
            let selections = textView.editorSelectedRanges
            if !isApplyingSessionSource, (textView as? EditorTextView)?.isHandlingTypingKey != true,
               selections != model.selectedRanges { session?.finishTyping() }
            (textView as? EditorTextView)?.unfold(containing: selections)
            model.selectionDidChange(selections)
            (textView as? EditorTextView)?.refreshHighlights(matchesCrossedBracket: !isRestoringSession)
            applyProofing()
            refreshSyntax()
        }

        @MainActor func applyProofingLanguage() {
            let checker = NSSpellChecker.shared
            if let language = proofing.language.spellCheckerIdentifier {
                checker.automaticallyIdentifiesLanguages = !checker.setLanguage(language)
            } else {
                checker.automaticallyIdentifiesLanguages = true
            }
        }

        private weak var observedProofingStorage: NSTextStorage?

        /// Keeps the protected ranges of the last snapshot aligned with the text while
        /// the background analysis for the edited source is still pending.
        private func observeProofingEdits() {
            if let observedProofingStorage {
                NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification,
                                                          object: observedProofingStorage)
            }
            observedProofingStorage = textView?.textStorage
            if let observedProofingStorage {
                NotificationCenter.default.addObserver(self, selector: #selector(proofingStorageDidProcessEditing(_:)),
                    name: NSTextStorage.didProcessEditingNotification, object: observedProofingStorage)
            }
        }

        @MainActor @objc private func proofingStorageDidProcessEditing(_ notification: Notification) {
            guard let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            if session != nil, !isApplyingSessionSource {
                characterEditCount += 1
                characterEdit = (storage.editedRange, storage.changeInLength)
            }
            let previousLength = storage.length - storage.changeInLength
            if previousLength > 0, storage.editedRange.location == 0,
               storage.editedRange.length == storage.length {
                proofingRangesWereDiscarded = true
            }
            proofingRangesArePending = true
            protectedProofingRanges = MarkdownProofingContext.shifted(protectedProofingRanges,
                editedRange: storage.editedRange, changeInLength: storage.changeInLength)
        }

        /// Continuous spell and grammar checking covers the whole visible text, not only the
        /// caret's context, so code and URLs must be excluded here as each marker is set.
        func textView(_ textView: NSTextView, shouldSetSpellingState value: Int,
                      range affectedCharRange: NSRange) -> Int {
            guard value != 0, textView === self.textView else { return value }
            if MarkdownProofingContext.intersects(affectedCharRange, protectedProofingRanges) { return 0 }
            if proofingRangesArePending,
               MarkdownProofingContext.intersectsInParagraph(affectedCharRange, of: textView.editorSource) {
                return 0
            }
            return value
        }

        func textView(_ textView: NSTextView, didCheckTextIn range: NSRange,
                      types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any],
                      results: [NSTextCheckingResult], orthography: NSOrthography,
                      wordCount: Int) -> [NSTextCheckingResult] {
            guard textView === self.textView else { return results }
            return results.filter { result in
                switch result.resultType {
                case .quote: guard proofing.usesSmartQuotes else { return false }
                case .dash:
                    guard proofing.usesSmartDashes,
                          !MarkdownProofingContext.isMarkdownDashMarker(result.range, in: textView.editorSource)
                    else { return false }
                case .replacement: guard proofing.usesTextReplacement else { return false }
                case .correction: guard proofing.correctsSpelling else { return false }
                default: return true
                }
                return allowsProofingEdit(result.range, in: textView)
            }
        }

        /// A checking result or smart paste can touch text away from the current caret.
        /// Resolve pending analysis once for the live source before allowing a replacement.
        func allowsProofingEdit(_ range: NSRange, in textView: NSTextView) -> Bool {
            guard textView.isEditable, !textView.hasMarkedText() else { return false }
            let source = textView.editorSource
            let dialect = model.markdownDialect
            guard range.location <= source.utf16.count,
                  range.length <= source.utf16.count - range.location else { return false }
            let ranges: [MarkdownProofingContext.ProtectedRange]
            if proofingDialect == dialect && MarkdownTextFormat.identicalText(proofingSource, source) {
                ranges = proofingSourceRanges
            } else if let liveProofingRanges, liveProofingRanges.dialect == dialect,
                      MarkdownTextFormat.identicalText(liveProofingRanges.source, source) {
                ranges = liveProofingRanges.ranges
            } else {
                ranges = MarkdownProofingContext.protectedRanges(in: source,
                    analysis: MarkdownAnalysis(source, dialect: dialect))
                liveProofingRanges = (source, dialect, ranges)
            }
            return !MarkdownProofingContext.protectsEdit(range, in: ranges)
        }

        /// Removes markers set before a range was known to be code, e.g. words that were prose
        /// until a fence or backtick was typed around them while the analysis was pending.
        private func clearSpellingMarkers(in ranges: [MarkdownProofingContext.ProtectedRange]) {
            guard let textView else { return }
            let length = (textView.string as NSString).length
            for item in ranges {
                let range = NSIntersectionRange(item.range, NSRange(location: 0, length: length))
                guard range.length > 0 else { continue }
                if let layoutManager = textView.layoutManager {
                    var effective = NSRange()
                    let state = layoutManager.temporaryAttribute(.spellingState,
                        atCharacterIndex: range.location, longestEffectiveRange: &effective, in: range)
                    if state == nil && NSMaxRange(effective) >= NSMaxRange(range) { continue }
                }
                textView.setSpellingState(0, range: range)
            }
        }

        @MainActor func applyProofing() {
            guard let textView else { return }
            let source = textView.editorSource
            let dialect = model.markdownDialect
            let needsRanges = !MarkdownTextFormat.identicalText(proofingSource, source) || proofingDialect != dialect
            var analysedRanges = false
            if usesSharedAnalysis {
                if let snapshot = sharedSnapshot, snapshot.matches(source: source, dialect: dialect) {
                    if needsRanges {
                        proofingSource = source
                        proofingDialect = snapshot.dialect
                        proofingSourceRanges = snapshot.proofingRanges
                        analysedRanges = true
                    }
                }
            } else if needsRanges {
                proofingSource = source
                proofingDialect = dialect
                proofingSourceRanges = MarkdownProofingContext.protectedRanges(in: source,
                    analysis: MarkdownAnalysis(source, dialect: dialect))
                analysedRanges = true
            }
            // Shifting drops ranges cut by an edit. When the text is back to the analysed source
            // (an undo, or the edit retyped before a new snapshot arrived), use the exact ranges.
            let hasCurrentSource = MarkdownTextFormat.identicalText(proofingSource, source)
            if hasCurrentSource {
                protectedProofingRanges = proofingSourceRanges
                proofingRangesArePending = false
                proofingRangesWereDiscarded = false
                liveProofingRanges = nil
            }
            if analysedRanges { clearSpellingMarkers(in: protectedProofingRanges) }
            // While the snapshot for an edited source is pending, the previous ranges stay
            // aligned through proofingStorageDidProcessEditing, and inline code or URLs typed
            // since then are found in the caret's paragraph, so prose keeps spelling and
            // correction. A pending dialect change (or no snapshot yet) still suppresses
            // correction: it can change which regions are protected anywhere in the document.
            let sourcePending = usesSharedAnalysis && !hasCurrentSource
            let dialectPending = usesSharedAnalysis && proofingDialect != dialect
            let protected = dialectPending || proofingRangesWereDiscarded || textView.editorSelectedRanges.contains { selection in
                return MarkdownProofingContext.protectsEdit(selection, in: protectedProofingRanges)
                    || (sourcePending && (selection.length == 0
                        ? MarkdownProofingContext.isProtectedInParagraph(selection.location, of: source)
                        : MarkdownProofingContext.intersectsInParagraph(selection, of: source)))
            }
            let checksSpelling = proofing.checksSpelling && !protected
            if textView.isContinuousSpellCheckingEnabled != checksSpelling {
                textView.isContinuousSpellCheckingEnabled = checksSpelling
            }
            let correctsSpelling = proofing.correctsSpelling && !protected
            if textView.isAutomaticSpellingCorrectionEnabled != correctsSpelling {
                textView.isAutomaticSpellingCorrectionEnabled = correctsSpelling
            }
            let checksGrammar = proofing.checksGrammar && !protected
            if textView.isGrammarCheckingEnabled != checksGrammar { textView.isGrammarCheckingEnabled = checksGrammar }
            // AppKit checks the affected range again through the delegate, including results
            // received after the caret has moved or the user has changed a setting.
            let quotes = proofing.usesSmartQuotes && !protected && textView.isEditable
            let dashes = proofing.usesSmartDashes && !protected && textView.isEditable
            let replacement = proofing.usesTextReplacement && !protected && textView.isEditable
            let smartPaste = proofing.usesSmartInsertDelete && !protected && textView.isEditable
            if textView.isAutomaticQuoteSubstitutionEnabled != quotes { textView.isAutomaticQuoteSubstitutionEnabled = quotes }
            if textView.isAutomaticDashSubstitutionEnabled != dashes { textView.isAutomaticDashSubstitutionEnabled = dashes }
            if textView.isAutomaticTextReplacementEnabled != replacement { textView.isAutomaticTextReplacementEnabled = replacement }
            if textView.smartInsertDeleteEnabled != smartPaste { textView.smartInsertDeleteEnabled = smartPaste }
            if textView.window?.firstResponder === textView { applyProofingLanguage() }
        }

        @MainActor @objc func clipViewBoundsDidChange(_ notification: Notification) {
            lineNumberRuler?.needsDisplay = true
            guard let scrollView, !isRestoringSession,
                  model.textView === textView else { return }
            scheduleVisibleSourceChange(notifiesPreview: true)
            model.beginViewUpdate()
            defer { model.endViewUpdate() }
            model.scrollDidChange(scrollView.contentView.bounds.origin, in: scrollView)
        }

        @MainActor func scheduleVisibleSourceChange(notifiesPreview: Bool = false) {
            let notifiesPreview = notifiesPreview && onVisibleSourceChange != nil
            guard reportsMinimapSourceLocations || notifiesPreview else { return }
            shouldNotifyPreviewOfVisibleSource = shouldNotifyPreviewOfVisibleSource || notifiesPreview
            // Bounds notifications can arrive during SwiftUI layout. The callback
            // also updates SwiftUI state, so deliver only the latest position later.
            guard visibleSourceChangeTask == nil else { return }
            visibleSourceChangeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                self.visibleSourceChangeTask = nil
                let notifiesPreview = self.shouldNotifyPreviewOfVisibleSource
                self.shouldNotifyPreviewOfVisibleSource = false
                guard !Task.isCancelled, !self.isRestoringSession, let scrollView = self.scrollView,
                      let editor = self.textView as? EditorTextView,
                      self.model.textView === editor else { return }
                let locations = self.reportsMinimapSourceLocations ? editor.visibleSourceLocations(in: scrollView) : nil
                if let locations {
                    self.model.scrollDidChange(scrollView.contentView.bounds.origin, in: scrollView,
                                               sourceLocations: locations)
                }
                if notifiesPreview, let top = locations?.lowerBound ?? editor.firstVisibleSourceLocation(in: scrollView) {
                    self.onVisibleSourceChange?(top)
                }
            }
        }

        @MainActor func cancelVisibleSourceChange() {
            visibleSourceChangeTask?.cancel()
            visibleSourceChangeTask = nil
            shouldNotifyPreviewOfVisibleSource = false
        }
    }
}

/// A document window's source panes share committed edits and Undo, while each TextKit
/// view owns its selection, scroll position and uncommitted input-method text.
@MainActor
final class MarkdownEditorSession {
    let fallbackUndoManager = UndoManager()
    private let coordinators = NSHashTable<MarkdownTextEditor.Coordinator>.weakObjects()
    private var syntaxSnapshot: DocumentSnapshot?
    private var runs: [MarkdownSyntaxHighlighter.ColorRun] = []
    private var markerRanges: [NSRange]?
    private var typing: TypingRun?

    private struct UndoEdit {
        let changes: [CollaborativeTextReplacement]
        let format: MarkdownTextFormat?
        let expectedSource: Int
        let expectedFormat: MarkdownTextFormat?
    }

    private final class UndoAction {
        var edit: UndoEdit

        init(_ edit: UndoEdit) { self.edit = edit }
    }

    private struct TypingRun {
        weak var coordinator: MarkdownTextEditor.Coordinator?
        weak var manager: UndoManager?
        let action: UndoAction
        let saveRevision: Int?
        var source: String
    }

    fileprivate func attach(_ coordinator: MarkdownTextEditor.Coordinator) {
        coordinators.add(coordinator)
    }

    fileprivate func detach(_ coordinator: MarkdownTextEditor.Coordinator) {
        coordinators.remove(coordinator)
        if typing?.coordinator === coordinator { finishTyping() }
    }

    fileprivate func finishTyping() { typing = nil }

    var hasMarkedText: Bool {
        coordinators.allObjects.contains { $0.textView?.hasMarkedText() == true }
    }

    func didReloadDocument() {
        finishTyping()
        fallbackUndoManager.removeAllActions()
    }

    fileprivate func canEdit(in editor: EditorTextView) -> Bool {
        !coordinators.allObjects.contains { $0.textView !== editor && $0.textView?.hasMarkedText() == true }
    }

    fileprivate func syntaxRuns(in snapshot: DocumentSnapshot) -> [MarkdownSyntaxHighlighter.ColorRun] {
        if syntaxSnapshot?.matches(source: snapshot.source, dialect: snapshot.dialect) != true {
            syntaxSnapshot = snapshot
            runs = MarkdownSyntaxHighlighter.coloredRuns(snapshot.syntaxSpans, length: snapshot.source.utf16.count)
            markerRanges = nil
        }
        return runs
    }

    fileprivate func inlineMarkerRanges(in snapshot: DocumentSnapshot) -> [NSRange] {
        _ = syntaxRuns(in: snapshot)
        if let markerRanges { return markerRanges }
        let ranges = MarkdownInlineLivePresentation.markerRanges(in: snapshot.source,
            spans: snapshot.syntaxSpans, analysis: snapshot.analysis)
        markerRanges = ranges
        return ranges
    }

    fileprivate func didEdit(from coordinator: MarkdownTextEditor.Coordinator, manager: UndoManager?,
                             binding: Binding<String>, document: Binding<MarkdownDocument>?,
                             previous: String, updated: String,
                             previousFormat: MarkdownTextFormat?, updatedFormat: MarkdownTextFormat?,
                             editedRange: (range: NSRange, delta: Int)?,
                             disjointEdits: [CollaborativeTextReplacement]?, typedText: String?) {
        let changes: [CollaborativeTextReplacement]
        if MarkdownTextFormat.identicalText(previous, updated) {
            changes = []
        } else {
            changes = disjointEdits ?? replacement(from: previous, to: updated, editedRange: editedRange)
                .map { [$0] } ?? []
        }
        guard !changes.isEmpty || previousFormat != updatedFormat else { return }
        if let manager, manager.isUndoRegistrationEnabled {
            let reverse = UndoEdit(changes: inverse(of: changes, in: previous as NSString),
                                   format: previousFormat, expectedSource: MarkdownSourceText(updated).hashValue,
                                   expectedFormat: updatedFormat)
            let isTyping = manager.groupsByEvent && changes.count == 1 && changes[0].range.length == 0 &&
                previousFormat == updatedFormat && MarkdownTextFormat.identicalText(typedText, changes[0].replacement)
            let saveRevision = isTyping ? document?.wrappedValue.saveRevision : nil
            if isTyping, var typing, typing.coordinator === coordinator, typing.manager === manager,
               typing.saveRevision == saveRevision,
               MarkdownTextFormat.identicalText(typing.source, previous),
               typing.action.edit.expectedFormat == previousFormat,
               let first = typing.action.edit.changes.first, let last = reverse.changes.first,
               NSMaxRange(first.range) == last.range.location {
                let combined = CollaborativeTextReplacement(range: NSUnionRange(first.range, last.range),
                                                            replacement: first.replacement)
                typing.action.edit = UndoEdit(changes: [combined], format: previousFormat,
                    expectedSource: reverse.expectedSource, expectedFormat: updatedFormat)
                typing.source = updated
                self.typing = typing
            } else {
                let action = UndoAction(reverse)
                register(action, in: manager, binding: binding, document: document)
                typing = isTyping
                    ? TypingRun(coordinator: coordinator, manager: manager, action: action,
                                saveRevision: saveRevision, source: updated)
                    : nil
            }
        }
        synchronize(previous: previous, updated: updated, format: updatedFormat,
                    changes: changes, excluding: coordinator)
    }

    private func replacement(from previous: String, to updated: String,
                             editedRange: (range: NSRange, delta: Int)?) -> CollaborativeTextReplacement? {
        if let (range, delta) = editedRange {
            let before = previous as NSString
            let after = updated as NSString
            let oldRange = NSRange(location: range.location, length: range.length - delta)
            if oldRange.length >= 0, NSMaxRange(oldRange) <= before.length,
               NSMaxRange(range) <= after.length, before.length + delta == after.length,
               [oldRange.location, NSMaxRange(oldRange)].allSatisfy({ isScalarBoundary($0, in: before) }),
               [range.location, NSMaxRange(range)].allSatisfy({ isScalarBoundary($0, in: after) }) {
                return CollaborativeTextReplacement(range: oldRange, replacement: after.substring(with: range))
            }
        }
        return CollaborativeTextReplacement.between(previous, updated)
    }

    private func inverse(of changes: [CollaborativeTextReplacement],
                         in source: NSString) -> [CollaborativeTextReplacement] {
        var shift = 0
        return changes.map { change in
            let length = change.replacement.utf16.count
            let range = NSRange(location: change.range.location + shift, length: length)
            shift += length - change.range.length
            return CollaborativeTextReplacement(range: range, replacement: source.substring(with: change.range))
        }
    }

    private func isScalarBoundary(_ offset: Int, in source: NSString) -> Bool {
        offset == source.length || !(0xDC00...0xDFFF).contains(source.character(at: offset))
    }

    private func synchronize(previous: String, updated: String, format: MarkdownTextFormat?,
                             changes: [CollaborativeTextReplacement],
                             excluding origin: MarkdownTextEditor.Coordinator? = nil) {
        for coordinator in coordinators.allObjects where coordinator !== origin {
            coordinator.synchronizeSource(previous: previous, updated: updated, format: format, changes: changes)
        }
    }

    fileprivate func write(_ value: MarkdownDocument, to document: Binding<MarkdownDocument>,
                           using manager: UndoManager?) {
        // FileDocumentConfiguration also registers an undo operation when its
        // binding changes. Register the pane-independent range edit below instead.
        manager?.disableUndoRegistration()
        defer { manager?.enableUndoRegistration() }
        document.wrappedValue = value
    }

    private func register(_ action: UndoAction, in manager: UndoManager, binding: Binding<String>,
                          document: Binding<MarkdownDocument>?) {
        manager.registerUndo(withTarget: self) { [weak manager] session in
            guard let manager else { return }
            session.replay(action.edit, in: manager, binding: binding, document: document)
        }
    }

    private func replay(_ edit: UndoEdit, in manager: UndoManager, binding: Binding<String>,
                        document: Binding<MarkdownDocument>?) {
        finishTyping()
        var contents = document?.wrappedValue
        let previous = contents?.text ?? binding.wrappedValue
        let source = previous as NSString
        // An external reload may replace the source outside the document's undo history.
        guard MarkdownSourceText(previous).hashValue == edit.expectedSource else { return }
        let edited = NSMutableString(string: previous)
        for change in edit.changes.reversed() {
            edited.replaceCharacters(in: change.range, with: change.replacement)
        }
        let updated = edited as String
        let previousFormat = contents?.format
        if let document, var value = contents {
            var expectedFormat = edit.expectedFormat
            expectedFormat?.hasUTF8BOM = value.format.hasUTF8BOM
            value.text = updated
            if previousFormat == expectedFormat, var format = edit.format,
               format.matchesNewlineCount(in: updated) {
                format.hasUTF8BOM = value.format.hasUTF8BOM
                value.format = format
            }
            write(value, to: document, using: manager)
            contents = document.wrappedValue
            guard MarkdownTextFormat.identicalText(contents?.text, updated), contents?.format == value.format
            else { return }
        } else {
            binding.wrappedValue = updated
            guard MarkdownTextFormat.identicalText(binding.wrappedValue, updated) else { return }
        }
        let inverse = UndoEdit(changes: inverse(of: edit.changes, in: source), format: previousFormat,
                               expectedSource: MarkdownSourceText(updated).hashValue,
                               expectedFormat: contents?.format)
        register(UndoAction(inverse), in: manager, binding: binding, document: document)
        for coordinator in coordinators.allObjects { coordinator.discardCompositionForUndo() }
        synchronize(previous: previous, updated: updated, format: contents?.format,
                    changes: edit.changes)
    }
}

enum MarkdownProofingContext {
    struct ProtectedRange: Equatable, Sendable {
        let range: NSRange
        let includesEnd: Bool
    }

    private static let urlPattern = try! NSRegularExpression(pattern: #"https?://[^\s)<>\]]+"#)
    private static let dashMarkerPrefix = try! NSRegularExpression(
        pattern: #"^(?:[ \t]*+(?:>|(?:[-+*]|[0-9]{1,9}[.)])[ \t]++))*[ \t-]*$"#
    )

    static func protectedRanges(in source: String, analysis: MarkdownAnalysis? = nil) -> [ProtectedRange] {
        let analysis = analysis ?? MarkdownAnalysis(source)
        let text = source as NSString
        let code = analysis.blocks.filter { $0.kind == .codeBlock }
            .map { ProtectedRange(range: $0.sourceRange,
                                  includesEnd: NSMaxRange($0.sourceRange) == text.length &&
                                      ($0.codeFenceIsUnclosed ||
                                          ($0.codeFenceMarker == nil && !source.hasSuffix("\n")))) }
        var ranges = code + inlineProtectedRanges(in: source)
        if let frontMatter = analysis.frontMatter {
            ranges.append(ProtectedRange(range: frontMatter.sourceRange, includesEnd: false))
        } else if analysis.dialect == .extended, let draft = unfinishedFrontMatter(in: text) {
            ranges.append(draft)
        }
        if analysis.dialect == .extended, source.contains("$") {
            ranges.append(contentsOf: analysis.unfinishedDisplayMathRanges.map {
                ProtectedRange(range: $0, includesEnd: NSMaxRange($0) == text.length)
            })
            for block in analysis.blocks where block.kind != .codeBlock && block.kind != .quote {
                if block.kind == .paragraph, block.content.trimmingCharacters(in: .whitespaces).hasPrefix("$$"),
                   MarkdownMath.displayFormula(block.content) != nil {
                    ranges.append(ProtectedRange(range: block.sourceRange, includesEnd: false))
                } else {
                    ranges.append(contentsOf: inlineMath(in: text.substring(with: block.sourceRange),
                                                        offset: block.sourceRange.location))
                }
            }
        }
        return ranges
    }

    private static func inlineMath(in source: String, offset: Int) -> [ProtectedRange] {
        guard source.contains("$") else { return [] }
        return MarkdownMath.inlineProofingRanges(in: source).map { span in
            ProtectedRange(range: NSRange(location: offset + span.range.location, length: span.range.length),
                           includesEnd: span.isUnfinished)
        }
    }

    /// Inline code spans and URLs, which need no block analysis.
    static func inlineProtectedRanges(in source: String) -> [ProtectedRange] {
        let inline = MarkdownInlineSyntax.codeSpanRanges(in: source)
            .map { ProtectedRange(range: $0, includesEnd: false) }
        let full = NSRange(location: 0, length: (source as NSString).length)
        let urls = urlPattern.matches(in: source, range: full)
            .map { ProtectedRange(range: $0.range, includesEnd: true) }
        return inline + urls
    }

    /// Whether a checked word or phrase overlaps code or a URL.
    static func intersects(_ range: NSRange, _ ranges: [ProtectedRange]) -> Bool {
        ranges.contains { NSIntersectionRange(range, $0.range).length > 0 }
    }

    static func protectsEdit(_ range: NSRange, in ranges: [ProtectedRange]) -> Bool {
        isProtected(range.location, in: ranges) || intersects(range, ranges)
    }

    /// Hyphens at the start of a block can be a thematic break, a Setext underline, or a front matter
    /// delimiter. Repeated quote and list markers before the hyphens still leave them at a block start.
    static func isMarkdownDashMarker(_ range: NSRange, in source: String) -> Bool {
        let text = source as NSString
        guard range.location >= 0, range.location <= text.length,
              range.length <= text.length - range.location else { return false }
        let line = text.lineRange(for: range)
        let length = range.location - line.location
        let prefix = text.substring(with: NSRange(location: line.location, length: length))
        return dashMarkerPrefix.firstMatch(in: prefix, range: NSRange(location: 0, length: length)) != nil
    }

    /// `intersects` for inline code and URLs of the paragraph containing `range`, used while
    /// whole-document analysis is pending.
    static func intersectsInParagraph(_ range: NSRange, of source: String) -> Bool {
        let text = source as NSString
        guard range.location >= 0, NSMaxRange(range) <= text.length else { return false }
        let paragraph = text.paragraphRange(for: range)
        return inlineProtectedRanges(in: text.substring(with: paragraph)).contains {
            NSIntersectionRange(range, NSRange(location: $0.range.location + paragraph.location,
                                               length: $0.range.length)).length > 0
        }
    }

    static func isProtected(_ location: Int, in ranges: [ProtectedRange]) -> Bool {
        ranges.contains { item in
            NSLocationInRange(location, item.range) ||
                (item.includesEnd && location == NSMaxRange(item.range))
        }
    }

    /// Whether `location` sits in inline code or a URL of its own paragraph. Used while
    /// whole-document analysis is pending, so it costs one paragraph scan per keystroke.
    static func isProtectedInParagraph(_ location: Int, of source: String) -> Bool {
        let text = source as NSString
        guard location >= 0, location <= text.length else { return false }
        let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
        let ranges = inlineProtectedRanges(in: text.substring(with: paragraph)).map {
            ProtectedRange(range: NSRange(location: $0.range.location + paragraph.location,
                                          length: $0.range.length), includesEnd: $0.includesEnd)
        }
        return isProtected(location, in: ranges)
    }

    /// Realigns ranges after a character edit reported by NSTextStorage. `editedRange` is in
    /// post-edit coordinates; the replaced pre-edit range had `editedRange.length - changeInLength`
    /// characters. Ranges containing the edit grow or shrink, ranges after it move, and ranges
    /// cut by the edit are dropped until the next snapshot arrives.
    static func shifted(_ ranges: [ProtectedRange], editedRange: NSRange,
                        changeInLength delta: Int) -> [ProtectedRange] {
        let replaced = NSRange(location: editedRange.location, length: max(0, editedRange.length - delta))
        return ranges.compactMap { item in
            let range = item.range
            let end = NSMaxRange(range)
            let before = item.includesEnd ? end < replaced.location : end <= replaced.location
            if before { return item }
            if range.location >= NSMaxRange(replaced) {
                return ProtectedRange(range: NSRange(location: range.location + delta, length: range.length),
                                      includesEnd: item.includesEnd)
            }
            let inside = replaced.location > range.location && NSMaxRange(replaced) <= end
            let appended = item.includesEnd && replaced.location == end && replaced.length == 0
            guard inside || appended else { return nil }
            let length = range.length + delta
            guard length > 0 else { return nil }
            return ProtectedRange(range: NSRange(location: range.location, length: length),
                                  includesEnd: item.includesEnd)
        }
    }
}

private extension MarkdownProofingContext {
    static let yamlMappingKey = try! NSRegularExpression(
        pattern: #"^(?:[\p{L}\p{N}_][\p{L}\p{N}_ .-]*|"[^"]+"|'[^']+'):(?=[ \t]|$)"#)

    /// Before the closing delimiter, protect a YAML-looking prefix starting on the next line.
    /// An opening thematic break followed by a blank line still starts an ordinary document.
    static func unfinishedFrontMatter(in source: NSString) -> ProtectedRange? {
        guard source.hasPrefix("---") else { return nil }
        let first = source.lineRange(for: NSRange(location: 0, length: 0))
        guard source.substring(with: first).trimmingCharacters(in: .newlines) == "---" else { return nil }
        var end = NSMaxRange(first)
        var hasMapping = false
        while end < source.length {
            let range = source.lineRange(for: NSRange(location: end, length: 0))
            let raw = source.substring(with: range).trimmingCharacters(in: .newlines)
            let line = raw.trimmingCharacters(in: .whitespaces)
            let full = NSRange(location: 0, length: line.utf16.count)
            if yamlMappingKey.firstMatch(in: line, range: full) != nil {
                hasMapping = true
            } else if !line.hasPrefix("#") && !(hasMapping &&
                        (line.isEmpty || raw.hasPrefix(" ") || raw.hasPrefix("\t") || line.hasPrefix("- "))) {
                break
            }
            end = NSMaxRange(range)
        }
        guard hasMapping else { return nil }
        return ProtectedRange(range: NSRange(location: 0, length: end), includesEnd: end == source.length)
    }
}

private final class EditorScrollView: NSScrollView {
    var onWindowAttached: (() -> Void)?
    var onLayout: (() -> Void)?
    var onManualScroll: (() -> Void)?

    func applyScrollPastEnd(_ options: EditorLayoutOptions) {
        guard let clip = contentView as? EditorClipView else { return }
        let fraction = options.scrollsPastEnd ? CGFloat(options.scrollPastEndPercentage) / 100 : 0
        guard clip.scrollPastEndFraction != fraction else { return }
        clip.scrollPastEndFraction = fraction
        let constrained = clip.constrainBoundsRect(clip.bounds).origin
        if constrained != clip.bounds.origin { clip.scroll(to: constrained) }
        reflectScrolledClipView(clip)
    }

    override func scrollWheel(with event: NSEvent) {
        onManualScroll?()
        super.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onWindowAttached?() }
    }
}

private final class EditorClipView: NSClipView {
    var scrollPastEndFraction: CGFloat = 0

    override var documentRect: NSRect {
        var rect = super.documentRect
        // Extend the scroll range while leaving the text view and its layout intact.
        if documentView != nil { rect.size.height += bounds.height * scrollPastEndFraction }
        return rect
    }
}

extension NSTextView {
    var editorSource: String { (self as? EditorTextView)?.sourceText ?? string }

    var editorSelectedRanges: [NSRange] {
        (self as? EditorTextView)?.projectedSelections ?? selectedRanges.map(\.rangeValue)
    }

    func setEditorSelectedRanges(_ ranges: [NSRange], affinity: NSSelectionAffinity = .downstream) {
        if let editor = self as? EditorTextView {
            editor.applyEditorSelections(ranges, affinity: affinity)
        } else if !ranges.isEmpty {
            setSelectedRanges(ranges.map(NSValue.init(range:)), affinity: affinity, stillSelecting: false)
        }
    }

    /// 編集コマンドで文字列を書き換える。新しい文字は置き換える位置の属性を引き継ぎ、フォントだけを本文フォントにする。
    ///
    /// `NSTextStorage.replaceCharacters(in:with: String)` は、置換範囲の先頭の文字（範囲が空なら直前の文字）の
    /// 属性を新しい文字へ引き継ぐ。本文フォントにない日本語などの文字には AppKit が代替フォント（ヒラギノ）を
    /// 割り当てるため、フォントまで引き継ぐと、日本語の直後で Return を押して続けたリスト記号や日本語を囲んだ
    /// 強調記号が代替フォントで描かれ、記号の幅が本文フォントの約半分になる。
    ///
    /// 入力属性（`typingAttributes`）は丸ごと付けない。⌃⌘← などで変えた書字方向や文字方向が入力属性に残り、
    /// キャレットを動かしても戻らないため、書き換えた段落の方向と揃えが変わる。段落スタイルは段落の先頭の文字で
    /// 決まるので、挿入先の段落のものを付ける。
    /// 呼び出し元はマーク付きテキスト（IMEの変換中）がないことを確認する。変換中の入力属性は代替フォントになり得る。
    func replaceEditorCharacters(in range: NSRange, with replacement: String) {
        guard let storage = textStorage else { return }
        storage.replaceCharacters(in: range, with: NSAttributedString(
            string: replacement, attributes: editorAttributes(replacing: range, in: storage)))
    }

    /// 外部からの変更（ファイルの再読み込みや別の文書への切り替え）で全文を置き換える。
    /// 開いたとき（`makeNSView`）と同じく本文フォントと文字色だけを付け、段落スタイルと文字方向は付けない。
    /// 元の段落と対応しない全文に、キャレット位置や先頭の文字の属性を広げないためである。
    func replaceEditorText(with text: String) {
        guard let storage = textStorage else { return }
        var attributes: [NSAttributedString.Key: Any] = [:]
        attributes[.font] = typingAttributes[.font]
        attributes[.foregroundColor] = typingAttributes[.foregroundColor]
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length),
                                  with: NSAttributedString(string: text, attributes: attributes))
    }

    private func editorAttributes(replacing range: NSRange,
                                  in storage: NSTextStorage) -> [NSAttributedString.Key: Any] {
        // 空の本文には引き継ぐ文字がない。キー入力と同じく入力属性を付ける。
        guard storage.length > 0 else { return typingAttributes }
        let source = range.length > 0 || range.location == 0 ? range.location : range.location - 1
        var attributes = storage.attributes(at: min(source, storage.length - 1), effectiveRange: nil)
        // 段落の先頭に空の範囲で挿入すると、直前の文字は前の段落の改行になる。
        let paragraphStart = (storage.string as NSString)
            .paragraphRange(for: NSRange(location: range.location, length: 0)).location
        if paragraphStart < storage.length {
            attributes[.paragraphStyle] = storage.attribute(.paragraphStyle, at: paragraphStart, effectiveRange: nil)
        }
        if let font = typingAttributes[.font] { attributes[.font] = font }
        return attributes
    }

    /// Reapplying AppKit settings can reset feedback in an active find session.
    func updateEditorEditability(_ editable: Bool) {
        guard isEditable != editable else { return }
        if let editor = self as? EditorTextView {
            editor.applyEditability(editable)
        } else {
            isEditable = editable
        }
    }
}

private final class EditorTextContainer: NSTextContainer {
    private struct LineIndentation {
        var range: NSRange
        var firstContentLocation: Int
        var columns: Int
    }

    private var indentsWrappedLines = false
    private var extraColumns = 0
    private var spaceWidth: CGFloat = 0
    private var tabWidth = 4
    private var lastLine: LineIndentation?

    override var isSimpleRectangularTextContainer: Bool {
        !indentsWrappedLines && exclusionPaths.isEmpty && maximumNumberOfLines == 0
    }

    func configureWrappedLineIndent(active: Bool, extraColumns: Int) {
        guard active != indentsWrappedLines || (active && extraColumns != self.extraColumns) else { return }
        indentsWrappedLines = active
        self.extraColumns = max(0, extraColumns)
        layoutManager?.textContainerChangedGeometry(self)
    }

    func configureIndentMetrics(spaceWidth: CGFloat, tabWidth: Int) {
        let tabWidth = max(1, tabWidth)
        guard spaceWidth != self.spaceWidth || tabWidth != self.tabWidth else { return }
        self.spaceWidth = spaceWidth
        self.tabWidth = tabWidth
        invalidateLineIndentation()
        if indentsWrappedLines { layoutManager?.textContainerChangedGeometry(self) }
    }

    func invalidateLineIndentation() {
        lastLine = nil
    }

    override func lineFragmentRect(forProposedRect proposedRect: NSRect, at characterIndex: Int,
                                   writingDirection: NSWritingDirection,
                                   remaining remainingRect: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var fragment = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex,
            writingDirection: writingDirection, remaining: remainingRect)
        guard indentsWrappedLines, spaceWidth > 0,
              let source = layoutManager?.textStorage?.mutableString,
              characterIndex < source.length else { return fragment }
        let line = indentation(containing: characterIndex, in: source)
        guard characterIndex > line.range.location,
              characterIndex >= line.firstContentLocation else { return fragment }

        // Keep half the usable width for text even in a narrow pane or a deeply indented line.
        let limit = max(0, fragment.width - 2 * lineFragmentPadding) / 2
        let indent = min((CGFloat(line.columns) + CGFloat(extraColumns)) * spaceWidth, limit)
        if writingDirection != .rightToLeft { fragment.origin.x += indent }
        fragment.size.width -= indent
        return fragment
    }

    private func indentation(containing location: Int, in source: NSString) -> LineIndentation {
        if let lastLine, NSLocationInRange(location, lastLine.range) { return lastLine }
        let range = source.lineRange(for: NSRange(location: location, length: 0))
        var firstContent = range.location
        var columns = 0
        while firstContent < NSMaxRange(range) {
            let character = source.character(at: firstContent)
            guard character == 32 || character == 9 else { break }
            columns += character == 9 ? tabWidth - columns % tabWidth : 1
            firstContent += 1
        }
        let result = LineIndentation(range: range, firstContentLocation: firstContent, columns: columns)
        lastLine = result
        return result
    }
}

final class EditorTextView: NSTextView {
    private(set) var isChangingEditability = false
    fileprivate private(set) var isUpdatingMarkedText = false
    private var isInsertingEditorText = false
    private var nativeTextEditDepth = 0
    fileprivate private(set) var isHandlingTypingKey = false
    fileprivate private(set) var coalescibleInsertion: String?
    private var editorCoordinator: MarkdownTextEditor.Coordinator? {
        delegate as? MarkdownTextEditor.Coordinator
    }
    private var editorSession: MarkdownEditorSession? { editorCoordinator?.session }

    fileprivate var sourceUndoManager: UndoManager? {
        if let editorSession {
            return editorCoordinator?.documentUndoManager ?? window?.undoManager ?? editorSession.fallbackUndoManager
        }
        return super.undoManager
    }

    override var undoManager: UndoManager? {
        nativeTextEditDepth == 0 ? sourceUndoManager : nil
    }

    private func withoutNativeUndo<Result>(_ action: () -> Result) -> Result {
        guard editorSession != nil else { return action() }
        nativeTextEditDepth += 1
        defer { nativeTextEditDepth -= 1 }
        return action()
    }
    private var cachedSource: String?
    private var observesSourceEdits = false
    private var pendingCharacterEdit: (range: NSRange, delta: Int)?
    fileprivate var approvedEdit: (range: NSRange, replacement: String)?
    fileprivate var pendingPaste: (raw: String, preserve: Bool)?
    fileprivate var pendingMultipleEdit: MultipleSelectionNewlineEdit?
    var pendingDisjointEdits: [CollaborativeTextReplacement]?
    private(set) var sourceRevision = 0
    private(set) var sourceReadCount = 0
    private let highlightPresentation = EditorHighlightPresentation()
    // TextKit 1 drops extra insertion points and merges adjacent ranges. Keep the editor's
    // complete selection while projecting its first range onto the native view.
    fileprivate private(set) var projectedSelections: [NSRange]?
    private var upstreamCarets: Set<Int> = []
    private var verticalCursorX: CGFloat?
    private var verticalMovementColumns: [Int: CGFloat] = [:]
    private var selectionExtensions: [SelectionExtension]?

    private enum SelectionDragMode { case adding, rectangle }
    private struct SelectionDrag {
        let mode: SelectionDragMode
        let anchor: NSPoint
        let initialSelections: [SelectionExtension]
        var moved = false
    }
    private var selectionDrag: SelectionDrag?

    var pageGuideColumn: Int? {
        didSet { if oldValue != pageGuideColumn { needsDisplay = true } }
    }

    /// AppKit can resize the document view to its glyphs after the scroll view lays out.
    var minimumPageGuideWidth: CGFloat = 0

    override var frame: NSRect {
        get { super.frame }
        set {
            var frame = newValue
            frame.size.width = max(frame.width, minimumPageGuideWidth)
            super.frame = frame
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: max(newSize.width, minimumPageGuideWidth), height: newSize.height))
    }

    var pageGuideX: CGFloat? {
        guard let pageGuideColumn, let font = appliedBodyFont ?? font, let textContainer else { return nil }
        let columnWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        return textContainerOrigin.x + textContainer.lineFragmentPadding + CGFloat(pageGuideColumn) * columnWidth
    }

    var currentLineHighlightRange: NSRange? { highlightPresentation.currentLine }
    var matchingBracketHighlightRange: NSRange? { highlightPresentation.matchingBracket }
    var selectedWordHighlight: String? { highlightPresentation.selectedWord }

    func applyHighlights(_ settings: EditorHighlightSettings, palette: EditorThemePalette) {
        highlightPresentation.configure(settings, palette: palette, in: self)
    }

    func refreshHighlights(matchesCrossedBracket: Bool = false) {
        highlightPresentation.updateSelection(in: self, matchesCrossedBracket: matchesCrossedBracket)
    }

    func cancelTransientHighlights() {
        highlightPresentation.clearSelection(in: self)
    }
    /// フォントファミリーから書体を取り出す処理。テストでフォントの追加・削除を再現するときだけ差し替える。
    var fontResolver = EditorFontResolver.system
    /// 最後に適用したスタイルと、そのときに解決した本文フォント。
    private var appliedTextStyle: EditorTextStyle?
    private(set) var appliedBodyFont: NSFont?
    private var observesFontSetChanges = false

    var sourceText: String {
        if let cachedSource { return cachedSource }
        var source = super.string
        source.makeContiguousUTF8()
        sourceReadCount += 1
        cachedSource = source
        return source
    }

    convenience init() { self.init(frame: .zero) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Preserve AppKit's text storage, layout manager, and ownership of the text system.
        if layoutManager != nil, let old = textContainer, !(old is EditorTextContainer) {
            let container = EditorTextContainer(size: old.size)
            container.lineFragmentPadding = old.lineFragmentPadding
            container.widthTracksTextView = old.widthTracksTextView
            container.heightTracksTextView = old.heightTracksTextView
            replaceTextContainer(container)
        }
        observeSourceEdits()
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        observeSourceEdits()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeSourceEdits()
    }

    private func observeSourceEdits() {
        guard !observesSourceEdits else { return }
        observesSourceEdits = true
        NotificationCenter.default.addObserver(self, selector: #selector(sourceStorageDidChange(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: textStorage)
        // 本文フォントにない文字の代替フォントを、AppKit の補正より先に付ける。
        textStorage?.delegate = self
    }

    func configureWrappedLineIndent(active: Bool, extraColumns: Int) {
        (textContainer as? EditorTextContainer)?.configureWrappedLineIndent(active: active,
            extraColumns: extraColumns)
    }

    func configureWrappedLineIndentMetrics(spaceWidth: CGFloat, tabWidth: Int) {
        (textContainer as? EditorTextContainer)?.configureIndentMetrics(spaceWidth: spaceWidth,
            tabWidth: tabWidth)
    }

    /// `EditorTextStyle.apply(to:)` から呼ばれる。フォントファミリーを使っている間だけ、フォントの
    /// 追加・削除の通知を受ける。スタイルの値は同じでも、解決するフォントが変わることがあるため（#103）。
    func prepareToApplyTextStyle(_ style: EditorTextStyle, font: NSFont) {
        appliedTextStyle = style
        appliedBodyFont = font
        let usesFamily = style.font.isFamily
        guard usesFamily != observesFontSetChanges else { return }
        observesFontSetChanges = usesFamily
        if usesFamily {
            NotificationCenter.default.addObserver(self, selector: #selector(fontSetDidChange(_:)),
                name: NSFont.fontSetChangedNotification, object: nil)
        } else {
            NotificationCenter.default.removeObserver(self, name: NSFont.fontSetChangedNotification, object: nil)
        }
    }

    /// 選んだフォントファミリーが解決する書体が、適用したときと変わっていればスタイルを適用し直す。
    /// 見つからなかったフォントがインストールされたときや、使っているフォントが削除されたときに変わる。
    /// 書体が同じなら何もしないので、通知のたびに全文をレイアウトし直すことはない。
    @discardableResult
    func reapplyTextStyleIfFontResolutionChanged() -> Bool {
        guard let style = appliedTextStyle, style.font.isFamily else { return false }
        let font = style.font.font(size: CGFloat(style.fontSize), resolver: fontResolver)
        guard font != appliedBodyFont else { return false }
        style.apply(to: self)
        // 行番号は本文フォントの行の高さで位置を決める。折り返さない表示では本文の幅も変わる。
        (enclosingScrollView?.verticalRulerView as? MarkdownLineNumberRulerView)?.refresh()
        enclosingScrollView?.needsLayout = true
        return true
    }

    @objc nonisolated private func fontSetDidChange(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { _ = self.reapplyTextStyleIfFontResolutionChanged() }
        } else {
            Task { @MainActor [weak self] in self?.reapplyTextStyleIfFontResolutionChanged() }
        }
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard isEditable, editorSession?.canEdit(in: self) != false else { return false }
        let allowed = withoutNativeUndo {
            super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        }
        if allowed, let replacementString {
            pendingCharacterEdit = (affectedCharRange, replacementString.utf16.count - affectedCharRange.length)
            approvedEdit = (affectedCharRange, replacementString)
        }
        return allowed
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard isEditable, editorSession?.canEdit(in: self) != false else { return false }
        return withoutNativeUndo {
            super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        }
    }

    @objc private func sourceStorageDidChange(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        verticalCursorX = nil
        verticalMovementColumns.removeAll()
        selectionExtensions = nil
        (textContainer as? EditorTextContainer)?.invalidateLineIndentation()
        let expected = pendingCharacterEdit
        pendingCharacterEdit = nil
        if editorSession == nil || commandModel?.textView === self {
            commandModel?.sourceStorageDidChange(range: expected?.range ?? NSRange(location: 0, length: 0),
                delta: expected?.delta ?? 0,
                undoing: expected == nil || undoManager?.isUndoing == true || undoManager?.isRedoing == true)
        }
        cachedSource = nil
        sourceRevision += 1
        highlightPresentation.clearSelection(in: self)
        refreshPlaceholderVisibility()
    }

    /// Guidance drawn while the document is empty. It is never part of the text, so it is not
    /// saved, copied, or read back as content (#28).
    var placeholder: String? {
        didSet {
            guard placeholder != oldValue else { return }
            setAccessibilityPlaceholderValue(placeholder)
            needsDisplay = true
        }
    }
    private var drewPlaceholder = false

    var showsPlaceholder: Bool {
        guard let placeholder, !placeholder.isEmpty else { return false }
        return (textStorage?.length ?? 0) == 0 && !hasMarkedText()
    }

    private func refreshPlaceholderVisibility() {
        guard showsPlaceholder != drewPlaceholder else { return }
        needsDisplay = true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard isEditable, editorSession?.canEdit(in: self) != false else { return }
        editorSession?.finishTyping()
        collapseMultipleSelections()
        isUpdatingMarkedText = true
        defer { isUpdatingMarkedText = false }
        withoutNativeUndo {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
        refreshHighlights()
        refreshPlaceholderVisibility()
    }

    private func drawPlaceholder() {
        drewPlaceholder = showsPlaceholder
        guard drewPlaceholder, let placeholder else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y)
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.placeholderTextColor]
        if let font = font ?? typingAttributes[.font] as? NSFont { attributes[.font] = font }
        if let paragraph = defaultParagraphStyle { attributes[.paragraphStyle] = paragraph }
        let width = max(0, bounds.width - origin.x - textContainerInset.width - padding)
        (placeholder as NSString).draw(with: NSRect(origin: origin, size: NSSize(width: width, height: bounds.height)),
                                       options: [.usesLineFragmentOrigin], attributes: attributes)
    }

    var onFocused: (() -> Void)?
    var onBlurred: (() -> Void)?
    weak var commandModel: MarkdownEditorModel?
    var imageImportMode: ImageImportMode = .managedCopy
    var onImageDrop: ((URL, Int) -> Void)?
    var onImagePaste: ((Data) -> Void)?
    var imagePasteboard: NSPasteboard = .general
    private var cameraTarget: ImageImportTarget?
    var hoverDocumentContext = DocumentContext(fileURL: nil)
    var loadsExternalLinkPreviews = false
    private let linkHover = MarkdownLinkHoverPopover()
    private var hoverTrackingArea: NSTrackingArea?
    private var hoverRevision = -1
    private var hoverLinks: [MarkdownHoverLink] = []

    func cancelLinkHover() { linkHover.cancel() }
    var whitespaceOptions = EditorWhitespaceOptions()
    var whitespaceTabWidth = 4
    var documentFormat = MarkdownTextFormat()
    private var invisiblePlan: InvisibleCharacterPlan?

    override func updateTrackingAreas() {
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        super.updateTrackingAreas()
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited,
                                            .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let source = sourceText
        if commandModel?.usesSharedAnalysis == true {
            guard let snapshot = commandModel?.matchingSnapshot else { linkHover.cancel(); return }
            hoverLinks = snapshot.hoverLinks
        } else if hoverRevision != sourceRevision {
            hoverRevision = sourceRevision
            hoverLinks = MarkdownLinkHover.links(in: source)
        }
        guard let layoutManager, let textContainer else {
            linkHover.cancel()
            return
        }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x,
                                     y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else {
            linkHover.cancel()
            return
        }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard let link = hoverLinks.first(where: { NSLocationInRange(index, $0.sourceRange) }) else {
            linkHover.cancel()
            return
        }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(point) else {
            linkHover.cancel()
            return
        }
        linkHover.show(link.url, relativeTo: glyphRect, of: self,
                       context: hoverDocumentContext, source: source,
                       loadsExternalPages: loadsExternalLinkPreviews)
    }

    override func mouseExited(with event: NSEvent) {
        linkHover.cancel()
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        editorSession?.finishTyping()
        linkHover.cancel()
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if isSelectable, !hasMarkedText(), modifiers == .command || modifiers == .option {
            window?.makeFirstResponder(self)
            let initialSelections = currentSelectionExtensions.map { selection in
                SelectionExtension(anchor: selection.anchor, active: selection.active)
            }
            selectionDrag = SelectionDrag(mode: modifiers == .command ? .adding : .rectangle,
                anchor: convert(event.locationInWindow, from: nil), initialSelections: initialSelections)
            return
        }
        if modifiers.isEmpty { collapseMultipleSelections() }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag = selectionDrag else { super.mouseDragged(with: event); return }
        _ = autoscroll(with: event)
        drag.moved = true
        selectionDrag = drag
        updateSelectionDrag(drag, to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag = selectionDrag else { super.mouseUp(with: event); return }
        selectionDrag = nil
        if drag.moved {
            updateSelectionDrag(drag, to: convert(event.locationInWindow, from: nil))
            return
        }
        let insertion = insertion(at: drag.anchor)
        switch drag.mode {
        case .adding:
            let initialRanges = MarkdownMultipleSelections.normalized(drag.initialSelections.map(\.range))
            let ranges = MarkdownMultipleSelections.togglingCaret(at: insertion.location, in: initialRanges)
            if let removed = initialRanges.first(where: { !ranges.contains($0) }) {
                applySelectionExtensions(drag.initialSelections.filter { !$0.isContained(in: removed) })
            } else if ranges.count > initialRanges.count {
                let caret = SelectionExtension(anchor: insertion.location, active: insertion)
                applySelectionExtensions(addingSelectionExtension(caret, to: drag.initialSelections))
            }
        case .rectangle:
            applyEditorSelections([insertion.range], upstream: upstreamPositions(in: [insertion]))
        }
    }

    private func updateSelectionDrag(_ drag: SelectionDrag, to point: NSPoint) {
        switch drag.mode {
        case .adding:
            let start = insertion(at: drag.anchor)
            let end = insertion(at: point)
            let selection = SelectionExtension(anchor: start.location, active: end)
            applySelectionExtensions(addingSelectionExtension(selection, to: drag.initialSelections))
        case .rectangle:
            applySelectionExtensions(rectangularSelections(from: drag.anchor, to: point))
        }
    }

    private func addingSelectionExtension(_ selection: SelectionExtension,
                                          to initial: [SelectionExtension]) -> [SelectionExtension] {
        let initialRanges = MarkdownMultipleSelections.normalized(initial.map(\.range))
        let merged = MarkdownMultipleSelections.adding(selection.range, to: initialRanges)
        guard let range = merged.first(where: { selection.isContained(in: $0) }) else { return initial }
        if range != selection.range, initialRanges.contains(range) { return initial }

        let forward = selection.anchor <= selection.active.location
        let anchor = forward ? range.location : NSMaxRange(range)
        let location = forward ? NSMaxRange(range) : range.location
        let active = location == selection.active.location ? selection.active
            : SelectionInsertion(location: location, affinity: caretAffinity(at: location))
        let retained = initial.filter { !$0.isContained(in: range) }
        return (retained + [SelectionExtension(anchor: anchor, active: active)])
            .sorted { $0.range.location < $1.range.location }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let characters = event.characters ?? ""
        isHandlingTypingKey = editorSession != nil && modifiers.subtracting(.shift).isEmpty &&
            event.specialKey == nil && !characters.isEmpty &&
            characters.rangeOfCharacter(from: .controlCharacters) == nil
        if !isHandlingTypingKey { editorSession?.finishTyping() }
        defer { isHandlingTypingKey = false }
        if isSelectable, !hasMarkedText(), modifiers == [.control, .shift] {
            switch event.specialKey {
            case .upArrow: addVerticalCursor(direction: -1); return
            case .downArrow: addVerticalCursor(direction: 1); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !collapseMultipleSelections() { super.cancelOperation(sender) }
    }

    @discardableResult
    private func collapseMultipleSelections() -> Bool {
        if let extensions = selectionExtensions, extensions.count > 1,
           let first = extensions.min(by: { $0.range.location < $1.range.location }) {
            applyEditorSelections([first.range], upstream: upstreamPositions(in: [first.active]))
            return true
        }
        let ranges = editorSelectedRanges
        guard ranges.count > 1, let first = ranges.first else { return false }
        applyEditorSelections([first], upstream: effectiveUpstreamCarets)
        return true
    }

    static let collaborativeReadinessNotification = Notification.Name("MKTownEditor.editorReadyForCollaborativeText")
    private var readinessNotificationTask: Task<Void, Never>?

    override var isEditable: Bool {
        didSet {
            if !isEditable { readinessNotificationTask?.cancel() }
            else if !oldValue { notifyCollaborativeReadiness() }
        }
    }

    /// AppKit may finish a composition while changing editability. Suppress the
    /// resulting notification so updateNSView can restore the last committed source.
    fileprivate func applyEditability(_ editable: Bool) {
        isChangingEditability = true
        defer { isChangingEditability = false }
        isEditable = editable
        if !editable, hasMarkedText() { unmarkText() }
    }

    override func unmarkText() {
        let wasMarked = hasMarkedText()
        withoutNativeUndo { super.unmarkText() }
        if wasMarked, !isUpdatingMarkedText, !isInsertingEditorText {
            editorCoordinator?.compositionDidEnd()
        }
        refreshPlaceholderVisibility()
        notifyCollaborativeReadiness()
    }

    private func notifyCollaborativeReadiness() {
        readinessNotificationTask?.cancel()
        // Defer until updateNSView has finished changing the editor's state.
        readinessNotificationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, self.isEditable, !self.hasMarkedText() else { return }
            NotificationCenter.default.post(name: Self.collaborativeReadinessNotification, object: self)
        }
    }

    override func didChangeText() {
        linkHover.cancel()
        super.didChangeText()
    }

    func refreshInvisibles() {
        invisiblePlan = whitespaceOptions.showsCharacters || whitespaceOptions.showsIndentGuides
            ? InvisibleCharacterPlan(source: sourceText, tabWidth: max(1, whitespaceTabWidth),
                                     format: documentFormat, showsCharacters: whitespaceOptions.showsCharacters) : nil
        needsDisplay = true
    }
    private(set) var foldedPlans: [MarkdownFoldPlan] = [] {
        didSet { foldedHeaderLocations = Set(foldedPlans.map(\.headerLocation)) }
    }
    private(set) var foldedHeaderLocations: Set<Int> = []
    private var selectionBeforeImageDrag: NSRange?
    private var imageDropLocation: Int? {
        didSet { needsDisplay = true }
    }

    func toggleFold(at location: Int) -> Bool {
        guard let plan = MarkdownFoldPlan.at(location, in: sourceText) else { return false }
        if let index = foldedPlans.firstIndex(where: { $0.headerLocation == plan.headerLocation }) {
            foldedPlans.remove(at: index)
        } else {
            foldedPlans.append(plan)
            if NSLocationInRange(selectedRange().location, plan.hiddenRange) {
                setSelectedRange(NSRange(location: plan.headerLocation, length: 0))
            }
        }
        refreshFolds()
        return true
    }

    func clearFolds() {
        guard !foldedPlans.isEmpty else { return }
        foldedPlans.removeAll()
        refreshFolds()
    }

    func unfold(containing selection: NSRange) {
        unfold(containing: [selection])
    }

    func unfold(containing selections: [NSRange]) {
        let before = foldedPlans.count
        foldedPlans.removeAll { plan in
            selections.contains { selection in
                selection.length == 0
                    ? NSLocationInRange(selection.location, plan.hiddenRange)
                    : NSIntersectionRange(selection, plan.hiddenRange).length > 0
            }
        }
        if foldedPlans.count != before { refreshFolds() }
    }

    private func refreshFolds() {
        let length = (sourceText as NSString).length
        layoutManager?.invalidateGlyphs(forCharacterRange: NSRange(location: 0, length: length),
            changeInLength: 0, actualCharacterRange: nil)
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        needsDisplay = true
    }

    func firstVisibleSourceLocation(in scrollView: NSScrollView) -> Int? {
        let visible = convert(scrollView.contentView.bounds, from: scrollView.contentView)
        return sourceLocation(atY: visible.minY)
    }

    fileprivate func scrollAnchor() -> (location: Int, offset: CGFloat)? {
        guard let scrollView = enclosingScrollView, scrollView.contentView.bounds.minY > 0,
              let location = firstVisibleSourceLocation(in: scrollView),
              let row = caretRect(at: location, affinity: .downstream) else { return nil }
        let top = convert(scrollView.contentView.bounds, from: scrollView.contentView).minY
        return (location, top - row.minY)
    }

    fileprivate func restoreScrollAnchor(at location: Int, offset: CGFloat) {
        guard let scrollView = enclosingScrollView,
              let row = caretRect(at: location, affinity: .downstream) else { return }
        let clip = scrollView.contentView
        let y = convert(NSPoint(x: 0, y: row.minY + offset), to: clip).y
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    func visibleSourceLocations(in scrollView: NSScrollView) -> ClosedRange<Int>? {
        let visible = convert(scrollView.contentView.bounds, from: scrollView.contentView)
        guard let first = sourceLocation(atY: visible.minY),
              let last = sourceLocation(atY: max(visible.minY, visible.maxY.nextDown)) else { return nil }
        return first...max(first, last)
    }

    private func sourceLocation(atY y: CGFloat) -> Int? {
        guard let layoutManager, let textContainer, let textStorage else { return nil }
        let containerY = y - textContainerOrigin.y
        guard containerY > 0, textStorage.length > 0 else { return 0 }
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: containerY)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard layoutManager.isValidGlyphIndex(glyph) else { return textStorage.length }
        var glyphRange = NSRange()
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphRange)
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        if containerY >= fragment.maxY, NSMaxRange(characters) >= textStorage.length {
            return textStorage.length
        }
        return min(textStorage.length, characters.location)
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            refreshHighlights()
            onFocused?()
        }
        return didBecome
    }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            editorSession?.finishTyping()
            if editorSession != nil, hasMarkedText() { unmarkText() }
            cancelTransientHighlights()
            onBlurred?()
        }
        return didResign
    }

    override func insertNewline(_ sender: Any?) {
        if insertAtMultipleSelections("\n") { return }
        if commandModel?.continueListOrQuote() == true { return }
        super.insertNewline(sender)
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        if !insertAtMultipleSelections("\n") { super.insertNewlineIgnoringFieldEditor(sender) }
    }

    override func insertLineBreak(_ sender: Any?) {
        if !insertAtMultipleSelections("\u{2028}") { super.insertLineBreak(sender) }
    }

    override func insertTab(_ sender: Any?) {
        if insertAtMultipleSelections("\t") { return }
        if commandModel?.advanceSnippetPlaceholder(backwards: false) == true { return }
        if commandModel?.expandSnippetTrigger() == true { return }
        if commandModel?.moveTableCell(backwards: false) == true { return }
        if commandModel?.changeIndentation(.indent, includesPlainText: true) == true { return }
        super.insertTab(sender)
    }

    override func insertTabIgnoringFieldEditor(_ sender: Any?) {
        if !insertAtMultipleSelections("\t") { super.insertTabIgnoringFieldEditor(sender) }
    }

    override func insertSingleQuoteIgnoringSubstitution(_ sender: Any?) {
        if !insertAtMultipleSelections("'") { super.insertSingleQuoteIgnoringSubstitution(sender) }
    }

    override func insertDoubleQuoteIgnoringSubstitution(_ sender: Any?) {
        if !insertAtMultipleSelections("\"") { super.insertDoubleQuoteIgnoringSubstitution(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if commandModel?.advanceSnippetPlaceholder(backwards: true) == true { return }
        if commandModel?.moveTableCell(backwards: true) == true { return }
        if commandModel?.changeIndentation(.outdent, includesPlainText: true) == true { return }
        super.insertBacktab(sender)
    }

    private var firstPeriodSpace: (caret: Int, revision: Int, time: TimeInterval)?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let oldNative = selectedRanges
        let oldProjection = projectedSelections
        projectedSelections = nil
        selectionExtensions = nil
        upstreamCarets.removeAll()
        if ranges != oldNative || oldProjection != nil || affinity != selectionAffinity {
            verticalCursorX = nil
            verticalMovementColumns.removeAll()
        }
        if ranges != oldNative { firstPeriodSpace = nil }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if oldProjection != nil { needsDisplay = true }
    }

    fileprivate func applyEditorSelections(_ ranges: [NSRange], affinity: NSSelectionAffinity = .downstream,
                                            upstream: Set<Int> = []) {
        selectionExtensions = nil
        let selections = MarkdownMultipleSelections.normalized(ranges)
        guard let first = selections.first else { return }
        var upstream = upstream.intersection(selections.lazy.filter { $0.length == 0 }.map(\.location))
        if first.length == 0, affinity == .upstream { upstream.insert(first.location) }
        guard selections != editorSelectedRanges || upstream != effectiveUpstreamCarets else { return }
        let primaryAffinity: NSSelectionAffinity = first.length == 0 && upstream.contains(first.location)
            ? .upstream : affinity
        verticalCursorX = nil
        verticalMovementColumns.removeAll()
        firstPeriodSpace = nil
        let hasAdjacentRanges = zip(selections, selections.dropFirst()).contains {
            NSMaxRange($0.0) == $0.1.location
        }
        if selections.count > 1, hasAdjacentRanges || selections.contains(where: { $0.length == 0 }) {
            projectedSelections = selections
            upstreamCarets = upstream
            super.setSelectedRanges([NSValue(range: first)], affinity: primaryAffinity, stillSelecting: false)
        } else {
            projectedSelections = nil
            upstreamCarets.removeAll()
            super.setSelectedRanges(selections.map(NSValue.init(range:)), affinity: primaryAffinity, stillSelecting: false)
        }
        needsDisplay = true
    }

    private var effectiveUpstreamCarets: Set<Int> {
        if projectedSelections != nil { return upstreamCarets }
        let range = selectedRange()
        return range.length == 0 && selectionAffinity == .upstream ? [range.location] : []
    }

    private struct SelectionRow {
        let rect: NSRect
        let range: NSRange
        var wraps = false
    }

    private struct SelectionInsertion {
        let location: Int
        let affinity: NSSelectionAffinity

        var range: NSRange { NSRange(location: location, length: 0) }
        var upstreamLocation: Int? { affinity == .upstream ? location : nil }
    }

    private struct SelectionExtension {
        let anchor: Int
        var active: SelectionInsertion
        var verticalColumn: CGFloat? = nil

        var range: NSRange {
            NSRange(location: min(anchor, active.location), length: abs(anchor - active.location))
        }

        func isContained(in outer: NSRange) -> Bool {
            if range.length == 0 { return range == outer || NSLocationInRange(range.location, outer) }
            return range.location >= outer.location && NSMaxRange(range) <= NSMaxRange(outer)
        }
    }

    private func upstreamPositions(in insertions: [SelectionInsertion]) -> Set<Int> {
        Set(insertions.compactMap(\.upstreamLocation))
    }

    private func selectionRow(atY y: CGFloat) -> SelectionRow? {
        guard let layoutManager, let textContainer, let textStorage else { return nil }
        let origin = textContainerOrigin
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: max(0, y - origin.y))
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if layoutManager.extraLineFragmentTextContainer === textContainer,
           !extra.isEmpty, point.y >= extra.minY {
            return SelectionRow(rect: extra.offsetBy(dx: origin.x, dy: origin.y),
                                range: NSRange(location: textStorage.length, length: 0))
        }
        guard layoutManager.isValidGlyphIndex(glyph) else { return nil }
        var glyphRange = NSRange()
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphRange)
        guard rect.height > 0 else { return nil }
        var range = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let end = NSMaxRange(range)
        let source = textStorage.mutableString
        let endsWithNewline = range.length > 0 && Self.isRowBreak(source.character(at: end - 1))
        // The next row starts after the newline. Dragging beyond the right edge must not select it.
        if endsWithNewline {
            range.length -= 1
            if range.length > 0, source.character(at: end - 1) == 10, source.character(at: end - 2) == 13 {
                range.length -= 1
            }
        }
        return SelectionRow(rect: rect.offsetBy(dx: origin.x, dy: origin.y), range: range,
                            wraps: !endsWithNewline && end < source.length)
    }

    private static func isRowBreak(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map(CharacterSet.newlines.contains) ?? false
    }

    private func insertion(at point: NSPoint) -> SelectionInsertion {
        guard let row = selectionRow(atY: point.y) else {
            return SelectionInsertion(location: characterIndexForInsertion(at: point), affinity: .downstream)
        }
        return insertion(atX: point.x, in: row)
    }

    private func insertion(atX x: CGFloat, in row: SelectionRow) -> SelectionInsertion {
        let end = NSMaxRange(row.range)
        let index = characterIndexForInsertion(at: NSPoint(x: x, y: row.rect.midY))
        let location = min(max(row.range.location, index), end)
        return SelectionInsertion(location: location, affinity: row.wraps && location == end ? .upstream : .downstream)
    }

    private func rectangularSelections(from anchor: NSPoint, to point: NSPoint) -> [SelectionExtension] {
        guard var row = selectionRow(atY: min(anchor.y, point.y)),
              let last = selectionRow(atY: max(anchor.y, point.y)) else { return [] }
        var selections: [SelectionExtension] = []
        while true {
            let start = insertion(atX: anchor.x, in: row)
            let end = insertion(atX: point.x, in: row)
            selections.append(SelectionExtension(anchor: start.location, active: end))
            guard row.rect.minY < last.rect.minY,
                  let next = selectionRow(atY: row.rect.maxY), next.rect.minY > row.rect.minY else { break }
            row = next
        }
        return selections
    }

    private func addVerticalCursor(direction: Int) {
        let ranges = editorSelectedRanges
        guard let edge = direction < 0 ? ranges.first : ranges.last else { return }
        let location = direction < 0 ? edge.location : NSMaxRange(edge)
        guard let caret = caretRect(at: location, affinity: caretAffinity(at: location)) else { return }
        let x = verticalCursorX ?? caret.minX
        guard let next = verticalCursorTarget(from: caret, x: x, direction: direction), next.location != location else { return }
        let added = SelectionExtension(anchor: next.location, active: next)
        applySelectionExtensions(addingSelectionExtension(added, to: currentSelectionExtensions))
        verticalCursorX = x
        if let rect = caretRect(at: next.location, affinity: next.affinity) {
            scrollToVisible(rect.insetBy(dx: -1, dy: 0))
        }
    }

    private func verticalCursorTarget(from caret: NSRect, x: CGFloat, direction: Int,
                                      page: Bool = false) -> SelectionInsertion? {
        if page {
            let distance = max(caret.height, visibleRect.height - caret.height)
            let y = caret.midY + CGFloat(direction) * distance
            guard let target = selectionRow(atY: y), (target.rect.minY..<target.rect.maxY).contains(y) else { return nil }
            return insertion(atX: x, in: target)
        }
        guard let row = selectionRow(atY: caret.midY),
              let target = selectionRow(atY: direction < 0 ? row.rect.minY - 0.5 : row.rect.maxY),
              row.rect.minY != target.rect.minY else { return nil }
        return insertion(atX: x, in: target)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let firstSpace = firstPeriodSpace
        firstPeriodSpace = nil
        guard isEditable, editorSession?.canEdit(in: self) != false else { return }
        let wasMarked = hasMarkedText()
        let selection = selectedRange()
        if isHandlingTypingKey, !wasMarked, editorSelectedRanges.count == 1, selection.length == 0,
           replacementRange.location == NSNotFound || replacementRange == selection {
            coalescibleInsertion = (insertString as? String) ?? (insertString as? NSAttributedString)?.string
        }
        isInsertingEditorText = true
        defer {
            coalescibleInsertion = nil
            isInsertingEditorText = false
            if wasMarked { editorCoordinator?.compositionDidEnd() }
        }
        if replacementRange.location == NSNotFound,
           let value = (insertString as? String) ?? (insertString as? NSAttributedString)?.string,
           insertAtMultipleSelections(value) { return }
        if insertString as? String == " ", replacementRange.location == NSNotFound,
           let coordinator = delegate as? MarkdownTextEditor.Coordinator,
           coordinator.proofing.insertsPeriodOnDoubleSpace, !hasMarkedText(),
           selectedRanges.count == 1, selectedRange().length == 0 {
            let selection = selectedRange()
            let time = ProcessInfo.processInfo.systemUptime
            if let firstSpace, firstSpace.caret == selection.location,
               firstSpace.revision == sourceRevision, time - firstSpace.time <= 0.5 {
                let space = NSRange(location: selection.location - 1, length: 1)
                if coordinator.allowsProofingEdit(space, in: self) {
                    withoutNativeUndo { super.insertText(". ", replacementRange: space) }
                    return
                }
            }
            let source = sourceText as NSString
            let followsWord = selection.location > 0 && CharacterSet.alphanumerics.contains(
                source.substring(with: source.rangeOfComposedCharacterSequence(at: selection.location - 1))
                    .unicodeScalars.first ?? " ")
            // A space before a closing dollar can make inline math unrecognizable.
            // Check that boundary before inserting the first space.
            let beforeDollar = selection.location < source.length && source.character(at: selection.location) == 36
            let mayStart = followsWord && (!beforeDollar || coordinator.allowsProofingEdit(selection, in: self))
            let revision = sourceRevision
            withoutNativeUndo { super.insertText(insertString, replacementRange: replacementRange) }
            if mayStart, sourceRevision == revision + 1, selectedRange().location == selection.location + 1 {
                firstPeriodSpace = (selection.location + 1, sourceRevision, time)
            }
            return
        }
        if let typed = insertString as? String,
           commandModel?.completeSymbol(typed, replacementRange: replacementRange) == true { return }
        withoutNativeUndo { super.insertText(insertString, replacementRange: replacementRange) }
    }

    private var rangesForMultipleEdit: [NSRange]? {
        let ranges = editorSelectedRanges
        return isEditable && !hasMarkedText() && ranges.count > 1 ? ranges : nil
    }

    private func insertAtMultipleSelections(_ value: String) -> Bool {
        guard let ranges = rangesForMultipleEdit else { return false }
        replaceMultipleSelections(in: ranges, with: value)
        return true
    }

    fileprivate struct MultipleSelectionNewlineEdit {
        let ranges: [NSRange]
        let replacement: String
        let preservingNewlines: Bool
        var sourceBeforeDecomposing: String? = nil

        func apply(to document: inout MarkdownDocument, source: String) -> Bool {
            if let sourceBeforeDecomposing,
               !MarkdownTextFormat.identicalText(document.text, sourceBeforeDecomposing) { return false }
            guard document.replaceText(in: ranges, with: replacement,
                                       preservingNewlines: preservingNewlines) else { return false }
            if sourceBeforeDecomposing != nil {
                // Decomposition only changes newlines when an entire selection or grapheme was removed.
                guard document.text.utf8.lazy.filter({ $0 == 10 }).count == source.utf8.lazy.filter({ $0 == 10 }).count
                else { return false }
                document.text = source
                return true
            }
            return MarkdownTextFormat.identicalText(document.text, source)
        }
    }

    private typealias SelectionReplacement = (range: NSRange, value: String)

    @discardableResult
    private func replaceMultipleSelections(in proposed: [NSRange], with raw: String,
                                           preservingNewlines: Bool = false) -> Bool {
        let ranges = MarkdownMultipleSelections.normalized(proposed)
        let value = MarkdownTextFormat.normalizedText(raw)
        return replaceMultipleSelections(ranges.map { ($0, value) }, newlineEdit: MultipleSelectionNewlineEdit(
            ranges: ranges.filter { $0.length > 0 || !value.isEmpty }, replacement: raw,
            preservingNewlines: preservingNewlines))
    }

    @discardableResult
    private func replaceMultipleSelections(_ edits: [SelectionReplacement], newlineEdit: MultipleSelectionNewlineEdit) -> Bool {
        guard let storage = textStorage else { return false }
        let replaced = edits.filter { $0.range.length > 0 || !$0.value.isEmpty }
        guard !replaced.isEmpty else { return false }
        breakUndoCoalescing()
        guard shouldChangeText(inRanges: replaced.map { NSValue(range: $0.range) },
                               replacementStrings: replaced.map { $0.value }) else { return false }
        approvedEdit = nil
        pendingCharacterEdit = nil
        pendingMultipleEdit = newlineEdit
        pendingDisjointEdits = replaced.map {
            CollaborativeTextReplacement(range: $0.range, replacement: $0.value)
        }
        defer {
            pendingMultipleEdit = nil
            pendingDisjointEdits = nil
        }
        storage.beginEditing()
        for edit in replaced.reversed() { replaceEditorCharacters(in: edit.range, with: edit.value) }
        storage.endEditing()
        var offset = 0
        let carets = edits.map { edit in
            let length = edit.value.utf16.count
            let caret = NSRange(location: edit.range.location + offset + length, length: 0)
            offset += length - edit.range.length
            return caret
        }
        setEditorSelectedRanges(carets)
        didChangeText()
        breakUndoCoalescing()
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if !deleteAtMultipleSelections(forward: false) { super.deleteBackward(sender) }
    }

    override func deleteBackwardByDecomposingPreviousCharacter(_ sender: Any?) {
        guard let ranges = rangesForMultipleEdit else { return super.deleteBackwardByDecomposingPreviousCharacter(sender) }
        let original = sourceText
        let source = original as NSString
        var edits: [SelectionReplacement] = []
        for selection in ranges {
            let edit = decomposingDeletion(at: selection, in: source)
            if let last = edits.last, NSMaxRange(last.range) > edit.range.location {
                // A text selection takes precedence when another caret would modify the same text.
                edits[edits.count - 1] = (NSUnionRange(last.range, edit.range), "")
            } else {
                edits.append(edit)
            }
        }
        let deletions = edits.filter { $0.range.length > 0 && $0.value.isEmpty }.map { $0.range }
        replaceMultipleSelections(edits, newlineEdit: MultipleSelectionNewlineEdit(
            ranges: deletions, replacement: "", preservingNewlines: false, sourceBeforeDecomposing: original))
    }

    private func decomposingDeletion(at selection: NSRange, in source: NSString) -> SelectionReplacement {
        guard selection.length == 0, selection.location > 0, selection.location <= source.length
        else { return (selection, "") }
        let range = source.rangeOfComposedCharacterSequence(at: selection.location - 1)
        guard NSMaxRange(range) == selection.location else { return (selection, "") }
        let previous = source.substring(with: range)
        if previous == "\r\n" { return (range, "") }
        var decomposed = previous.decomposedStringWithCanonicalMapping
        decomposed.unicodeScalars.removeLast()
        return (range, MarkdownTextFormat.normalizedText(decomposed))
    }

    override func deleteForward(_ sender: Any?) {
        if !deleteAtMultipleSelections(forward: true) { super.deleteForward(sender) }
    }

    override func deleteWordBackward(_ sender: Any?) {
        if !deleteAtMultipleSelections(forward: false, byWord: true) { super.deleteWordBackward(sender) }
    }

    override func deleteWordForward(_ sender: Any?) {
        if !deleteAtMultipleSelections(forward: true, byWord: true) { super.deleteWordForward(sender) }
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        if !deleteAtMultipleSelections(endingAt: { location, _ in self.lineEdge(from: location, forward: false) }) {
            super.deleteToBeginningOfLine(sender)
        }
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        if !deleteAtMultipleSelections(endingAt: { location, _ in self.lineEdge(from: location, forward: true) }) {
            super.deleteToEndOfLine(sender)
        }
    }

    override func deleteToBeginningOfParagraph(_ sender: Any?) {
        if !deleteAtMultipleSelections(endingAt: { location, source in
            source.paragraphRange(for: NSRange(location: location, length: 0)).location
        }) { super.deleteToBeginningOfParagraph(sender) }
    }

    override func deleteToEndOfParagraph(_ sender: Any?) {
        if !deleteAtMultipleSelections(endingAt: { location, source in
            var end = 0
            var contentsEnd = 0
            source.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd,
                                     for: NSRange(location: location, length: 0))
            return location < contentsEnd ? contentsEnd : end
        }) { super.deleteToEndOfParagraph(sender) }
    }

    override func delete(_ sender: Any?) {
        guard let ranges = rangesForMultipleEdit else { return super.delete(sender) }
        replaceMultipleSelections(in: ranges, with: "")
    }

    private func deleteAtMultipleSelections(forward: Bool, byWord: Bool = false) -> Bool {
        deleteAtMultipleSelections { location, source in
            horizontalCursorLocation(from: location, forward: forward, byWord: byWord, source: source)
        }
    }

    private func deleteAtMultipleSelections(endingAt locationFor: (Int, NSString) -> Int) -> Bool {
        guard let ranges = rangesForMultipleEdit else { return false }
        let source = sourceText as NSString
        let deletions = ranges.map { range in
            guard range.length == 0 else { return range }
            let index = locationFor(range.location, source)
            return NSRange(location: min(range.location, index), length: abs(index - range.location))
        }
        replaceMultipleSelections(in: deletions, with: "")
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: false) { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: true) { super.moveRight(sender) }
    }

    override func moveBackward(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: false) { super.moveBackward(sender) }
    }

    override func moveForward(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: true) { super.moveForward(sender) }
    }

    override func moveWordLeft(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: false, byWord: true) { super.moveWordLeft(sender) }
    }

    override func moveWordRight(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: true, byWord: true) { super.moveWordRight(sender) }
    }

    override func moveWordBackward(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: false, byWord: true) { super.moveWordBackward(sender) }
    }

    override func moveWordForward(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: true, byWord: true) { super.moveWordForward(sender) }
    }

    override func moveUp(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: -1) { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: 1) { super.moveDown(sender) }
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        if !moveMultipleSelectionsToLineEdge(forward: false) { super.moveToBeginningOfLine(sender) }
    }

    override func moveToEndOfLine(_ sender: Any?) {
        if !moveMultipleSelectionsToLineEdge(forward: true) { super.moveToEndOfLine(sender) }
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        if !moveMultipleSelectionsToVisualLineEdge(right: false) { super.moveToLeftEndOfLine(sender) }
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        if !moveMultipleSelectionsToVisualLineEdge(right: true) { super.moveToRightEndOfLine(sender) }
    }

    override func moveToBeginningOfParagraph(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: false) { super.moveToBeginningOfParagraph(sender) }
    }

    override func moveToEndOfParagraph(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: true) { super.moveToEndOfParagraph(sender) }
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: false, extending: true) { super.moveLeftAndModifySelection(sender) }
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: true, extending: true) { super.moveRightAndModifySelection(sender) }
    }

    override func moveBackwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: false, extending: true) { super.moveBackwardAndModifySelection(sender) }
    }

    override func moveForwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: true, extending: true) { super.moveForwardAndModifySelection(sender) }
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: false, byWord: true, extending: true) {
            super.moveWordLeftAndModifySelection(sender)
        }
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVisually(right: true, byWord: true, extending: true) {
            super.moveWordRightAndModifySelection(sender)
        }
    }

    override func moveWordBackwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: false, byWord: true, extending: true) {
            super.moveWordBackwardAndModifySelection(sender)
        }
    }

    override func moveWordForwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsHorizontally(forward: true, byWord: true, extending: true) {
            super.moveWordForwardAndModifySelection(sender)
        }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: -1, extending: true) { super.moveUpAndModifySelection(sender) }
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: 1, extending: true) { super.moveDownAndModifySelection(sender) }
    }

    override func pageUpAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: -1, extending: true, page: true) {
            super.pageUpAndModifySelection(sender)
        }
    }

    override func pageDownAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsVertically(direction: 1, extending: true, page: true) {
            super.pageDownAndModifySelection(sender)
        }
    }

    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToLineEdge(forward: false, extending: true) {
            super.moveToBeginningOfLineAndModifySelection(sender)
        }
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToLineEdge(forward: true, extending: true) {
            super.moveToEndOfLineAndModifySelection(sender)
        }
    }

    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToVisualLineEdge(right: false, extending: true) {
            super.moveToLeftEndOfLineAndModifySelection(sender)
        }
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToVisualLineEdge(right: true, extending: true) {
            super.moveToRightEndOfLineAndModifySelection(sender)
        }
    }

    override func moveToBeginningOfParagraphAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: false, extending: true) {
            super.moveToBeginningOfParagraphAndModifySelection(sender)
        }
    }

    override func moveToEndOfParagraphAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: true, extending: true) {
            super.moveToEndOfParagraphAndModifySelection(sender)
        }
    }

    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: false, extending: true, acrossParagraphs: true) {
            super.moveParagraphBackwardAndModifySelection(sender)
        }
    }

    override func moveParagraphForwardAndModifySelection(_ sender: Any?) {
        if !moveMultipleSelectionsToParagraphEdge(forward: true, extending: true, acrossParagraphs: true) {
            super.moveParagraphForwardAndModifySelection(sender)
        }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        if !extendMultipleSelections(to: { _ in SelectionInsertion(location: 0, affinity: .downstream) }) {
            super.moveToBeginningOfDocumentAndModifySelection(sender)
        }
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        let end = textStorage?.length ?? 0
        if !extendMultipleSelections(to: { _ in SelectionInsertion(location: end, affinity: .downstream) }) {
            super.moveToEndOfDocumentAndModifySelection(sender)
        }
    }

    private func canMoveMultipleSelections(extending: Bool) -> Bool {
        !hasMarkedText() && (editorSelectedRanges.count > 1 || (extending && selectionExtensions != nil))
    }

    private var currentSelectionExtensions: [SelectionExtension] {
        selectionExtensions ?? editorSelectedRanges.map { range in
            let location = NSMaxRange(range)
            return SelectionExtension(anchor: range.location,
                active: SelectionInsertion(location: location, affinity: caretAffinity(at: location)),
                verticalColumn: verticalMovementColumns[location])
        }
    }

    private func applySelectionExtensions(_ extensions: [SelectionExtension]) {
        guard let first = extensions.first else { return }
        applyEditorSelections(extensions.map(\.range), upstream: upstreamPositions(in: extensions.map(\.active)))
        if extensions.count > 1 || first.range.length > 0 { selectionExtensions = extensions }
    }

    private func extendMultipleSelections(to target: (SelectionInsertion) -> SelectionInsertion) -> Bool {
        updateMultipleSelectionExtensions { selection in
            selection.active = target(selection.active)
            selection.verticalColumn = nil
        }
    }

    private func updateMultipleSelectionExtensions(_ update: (inout SelectionExtension) -> Void) -> Bool {
        guard canMoveMultipleSelections(extending: true) else { return false }
        var extensions = currentSelectionExtensions
        for index in extensions.indices { update(&extensions[index]) }

        // The displayed union can combine overlapping ranges. Keep their original anchors
        // and active ends separate so reversing the movement can separate the ranges again.
        applySelectionExtensions(extensions)
        if let active = extensions.first?.active { scrollRangeToVisible(active.range) }
        return true
    }

    private func moveMultipleSelectionsHorizontally(forward: Bool, byWord: Bool = false, extending: Bool = false) -> Bool {
        guard canMoveMultipleSelections(extending: extending) else { return false }
        let source = sourceText as NSString
        if extending {
            return extendMultipleSelections { active in
                let location = horizontalCursorLocation(from: active.location, forward: forward, byWord: byWord, source: source)
                return SelectionInsertion(location: location, affinity: active.affinity)
            }
        }
        let ranges = editorSelectedRanges
        setEditorSelectedRanges(ranges.map { range in
            let edge = forward ? NSMaxRange(range) : range.location
            let location = range.length > 0 && !byWord ? edge
                : horizontalCursorLocation(from: edge, forward: forward, byWord: byWord, source: source)
            return NSRange(location: location, length: 0)
        })
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func moveMultipleSelectionsVisually(right: Bool, byWord: Bool = false, extending: Bool = false) -> Bool {
        guard canMoveMultipleSelections(extending: extending), let storage = textStorage else { return false }
        var cachedLocations: [NSRange: [Int]] = [:]
        func locations(in row: SelectionRow) -> [Int] {
            if let cached = cachedLocations[row.range] { return cached }
            let locations = visualInsertionLocations(in: row)
            cachedLocations[row.range] = locations
            return locations
        }
        if extending {
            return extendMultipleSelections { active in
                visualHorizontalTarget(for: active.range, right: right, byWord: byWord, storage: storage,
                                       locations: locations, affinity: active.affinity)
            }
        }
        let targets = editorSelectedRanges.map {
            visualHorizontalTarget(for: $0, right: right, byWord: byWord, storage: storage, locations: locations)
        }
        applyEditorSelections(targets.map(\.range), upstream: upstreamPositions(in: targets))
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func visualInsertionLocations(in row: SelectionRow) -> [Int] {
        let start = row.range.location
        guard row.range.length > 0 else { return [start] }
        let content = start...NSMaxRange(row.range)
        return lineInsertionPoints(at: start, inDisplayOrder: true).map(\.location).filter { content.contains($0) }
    }

    private func visualHorizontalTarget(for range: NSRange, right: Bool, byWord: Bool, storage: NSTextStorage,
                                        locations: (SelectionRow) -> [Int],
                                        affinity: NSSelectionAffinity? = nil) -> SelectionInsertion {
        let affinity = affinity ?? caretAffinity(at: range.location)
        let source = storage.mutableString
        func logicalTarget(forward: Bool) -> SelectionInsertion {
            let edge = forward ? NSMaxRange(range) : range.location
            let offset = range.length > 0 && !byWord ? edge
                : horizontalCursorLocation(from: edge, forward: forward, byWord: byWord, source: source)
            return SelectionInsertion(location: offset, affinity: affinity)
        }
        guard let caret = caretRect(at: range.location, affinity: affinity), let row = selectionRow(atY: caret.midY) else {
            return logicalTarget(forward: right)
        }
        let offsets = locations(row)
        guard var position = offsets.firstIndex(of: range.location) else { return logicalTarget(forward: right) }
        let forward = right != ((offsets.first ?? 0) > (offsets.last ?? 0))

        if range.length > 0 {
            guard let end = offsets.firstIndex(of: NSMaxRange(range)) else { return logicalTarget(forward: forward) }
            position = right ? max(position, end) : min(position, end)
            if !byWord {
                let location = visualSelectionEdge(of: range, in: row, right: right) ?? offsets[position]
                return SelectionInsertion(location: location, affinity: affinity)
            }
        }

        let step = right ? 1 : -1
        let following = stride(from: position + step, to: right ? offsets.count : -1, by: step)
        if byWord {
            let stops = visualWordStops(in: row, offsets: offsets, storage: storage, right: right)
            if let next = following.first(where: { stops.contains(offsets[$0]) }) {
                return SelectionInsertion(location: offsets[next], affinity: affinity)
            }
            return logicalTarget(forward: forward)
        }
        let next = position + step
        if offsets.indices.contains(next) {
            return SelectionInsertion(location: offsets[next], affinity: affinity)
        }

        // Continue from the opposite visual edge of the adjacent display line. A soft wrap
        // shares an insertion offset with the current line, so skip that duplicate offset.
        let y = forward ? row.rect.maxY : row.rect.minY - 0.5
        if let adjacent = selectionRow(atY: y), adjacent.rect.minY != row.rect.minY {
            let adjacentOffsets = locations(adjacent)
            let candidate = right ? adjacentOffsets.first(where: { $0 != offsets[position] })
                : adjacentOffsets.last(where: { $0 != offsets[position] })
            if let candidate { return SelectionInsertion(location: candidate, affinity: affinity) }
        }
        return SelectionInsertion(location: offsets[position], affinity: affinity)
    }

    private func visualSelectionEdge(of range: NSRange, in row: SelectionRow, right: Bool) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var paintedBounds = NSRect.null
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs,
            in: textContainer) { rect, _ in paintedBounds = paintedBounds.union(rect) }
        guard !paintedBounds.isNull else { return nil }
        // At a bidi boundary, the primary insertion at the painted edge can have a
        // different offset from the logical selection endpoint.
        let fragmentX = row.rect.minX - textContainerOrigin.x
        let edge = (right ? paintedBounds.maxX : paintedBounds.minX) - fragmentX
        return lineInsertionPoints(at: row.range.location, inDisplayOrder: true)
            .min { abs($0.x - edge) < abs($1.x - edge) }?.location
    }

    private func visualWordStops(in row: SelectionRow, offsets: [Int], storage: NSTextStorage, right: Bool) -> Set<Int> {
        let displayOrder = Dictionary(offsets.enumerated().map { ($0.element, $0.offset) },
                                      uniquingKeysWith: { first, _ in first })
        var stops: Set<Int> = []
        var offset = row.range.location
        while offset < NSMaxRange(row.range) {
            let end = storage.nextWord(from: offset, forward: true)
            guard end > offset, end <= NSMaxRange(row.range) else { break }
            let start = storage.nextWord(from: end, forward: false)
            if let left = displayOrder[start], let rightEdge = displayOrder[end] {
                stops.insert(right == (left < rightEdge) ? end : start)
            }
            offset = end
        }
        return stops
    }

    private func moveMultipleSelectionsVertically(direction: Int, extending: Bool = false, page: Bool = false) -> Bool {
        guard canMoveMultipleSelections(extending: extending) else { return false }
        if extending {
            return updateMultipleSelectionExtensions { selection in
                let active = selection.active
                guard let caret = caretRect(at: active.location, affinity: active.affinity) else { return }
                let column = selection.verticalColumn ?? caret.minX
                selection.verticalColumn = column
                let boundary = SelectionInsertion(location: direction < 0 ? 0 : textStorage?.length ?? active.location,
                                                  affinity: .downstream)
                selection.active = verticalCursorTarget(from: caret, x: column, direction: direction, page: page) ?? boundary
            }
        }
        let ranges = editorSelectedRanges
        var targets: [SelectionInsertion] = []
        var columns: [Int: CGFloat] = [:]
        var visited: Set<Int> = []
        for range in ranges {
            let edge = direction < 0 ? range.location : NSMaxRange(range)
            let affinity = caretAffinity(at: edge)
            let caret = caretRect(at: edge, affinity: affinity)
            let x = verticalMovementColumns[edge] ?? caret?.minX
            var target = SelectionInsertion(location: edge, affinity: affinity)
            if let caret, let x, let next = verticalCursorTarget(from: caret, x: x, direction: direction) {
                target = next
            }
            // When two carets land together, retain the earlier selection's column and affinity.
            guard visited.insert(target.location).inserted else { continue }
            targets.append(target)
            columns[target.location] = x
        }
        applyEditorSelections(targets.map(\.range), upstream: upstreamPositions(in: targets))
        if targets.count > 1 { verticalMovementColumns = columns }
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func moveMultipleSelectionsToLineEdge(forward: Bool, extending: Bool = false) -> Bool {
        if extending {
            return extendMultipleSelections {
                lineEdgeInsertion(from: $0.location, forward: forward, affinity: $0.affinity)
            }
        }
        return moveMultipleSelections(forward: forward) { lineEdgeInsertion(from: $0, forward: forward) }
    }

    private func moveMultipleSelectionsToVisualLineEdge(right: Bool, extending: Bool = false) -> Bool {
        if extending {
            return extendMultipleSelections { active in
                let forward = visualLineEdgeIsLogicalEnd(from: active.location, right: right, affinity: active.affinity)
                return lineEdgeInsertion(from: active.location, forward: forward, affinity: active.affinity)
            }
        }
        return moveMultipleSelections { range in
            let forward = visualLineEdgeIsLogicalEnd(from: range.location, right: right,
                                                      affinity: caretAffinity(at: range.location))
            return lineEdgeInsertion(from: forward ? NSMaxRange(range) : range.location, forward: forward)
        }
    }

    private func visualLineEdgeIsLogicalEnd(from location: Int, right: Bool, affinity: NSSelectionAffinity) -> Bool {
        guard let caret = caretRect(at: location, affinity: affinity), let row = selectionRow(atY: caret.midY)
        else { return right }
        let offsets = visualInsertionLocations(in: row)
        guard let first = offsets.first, let last = offsets.last else { return right }
        return right != (first > last)
    }

    private func moveMultipleSelectionsToParagraphEdge(forward: Bool, extending: Bool = false,
                                                       acrossParagraphs: Bool = false) -> Bool {
        guard let source = textStorage?.mutableString else { return false }
        func target(from location: Int) -> SelectionInsertion {
            var start = 0
            var end = 0
            var contentsEnd = 0
            source.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd,
                                     for: NSRange(location: location, length: 0))
            let adjacent = forward ? end : start - 1
            if acrossParagraphs, location == (forward ? contentsEnd : start),
               adjacent != location, (0...source.length).contains(adjacent) {
                source.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd,
                                         for: NSRange(location: adjacent, length: 0))
                if forward { contentsEnd = max(adjacent, contentsEnd) }
            }
            return SelectionInsertion(location: forward ? contentsEnd : start, affinity: .downstream)
        }
        if extending { return extendMultipleSelections { target(from: $0.location) } }
        return moveMultipleSelections(forward: forward, to: target)
    }

    private func moveMultipleSelections(forward: Bool, to insertion: (Int) -> SelectionInsertion) -> Bool {
        moveMultipleSelections { insertion(forward ? NSMaxRange($0) : $0.location) }
    }

    private func moveMultipleSelections(to insertion: (NSRange) -> SelectionInsertion) -> Bool {
        let ranges = editorSelectedRanges
        guard !hasMarkedText(), ranges.count > 1 else { return false }
        let targets = ranges.map(insertion)
        applyEditorSelections(targets.map(\.range), upstream: upstreamPositions(in: targets))
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func lineEdge(from location: Int, forward: Bool) -> Int {
        lineEdgeInsertion(from: location, forward: forward).location
    }

    private func lineEdgeInsertion(from location: Int, forward: Bool,
                                   affinity: NSSelectionAffinity? = nil) -> SelectionInsertion {
        let affinity = affinity ?? caretAffinity(at: location)
        guard let caret = caretRect(at: location, affinity: affinity), let row = selectionRow(atY: caret.midY) else {
            return SelectionInsertion(location: location, affinity: affinity)
        }
        return SelectionInsertion(location: forward ? NSMaxRange(row.range) : row.range.location,
                                  affinity: forward && row.wraps ? .upstream : .downstream)
    }

    private func horizontalCursorLocation(from location: Int, forward: Bool, byWord: Bool, source: NSString) -> Int {
        guard forward ? location < source.length : location > 0 else { return location }
        if byWord, let storage = textStorage { return storage.nextWord(from: location, forward: forward) }
        let range = source.rangeOfComposedCharacterSequence(at: forward ? location : location - 1)
        return forward ? NSMaxRange(range) : range.location
    }

    override func smartDeleteRange(forProposedRange proposedCharRange: NSRange) -> NSRange {
        let range = super.smartDeleteRange(forProposedRange: proposedCharRange)
        guard let coordinator = delegate as? MarkdownTextEditor.Coordinator else { return range }
        return coordinator.allowsProofingEdit(range, in: self) ? range : proposedCharRange
    }

    override func smartInsert(for pasteString: String, replacing charRangeToReplace: NSRange,
                              before beforeString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                              after afterString: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        let end = NSRange(location: NSMaxRange(charRangeToReplace), length: 0)
        if let coordinator = delegate as? MarkdownTextEditor.Coordinator,
           !coordinator.allowsProofingEdit(charRangeToReplace, in: self)
               || !coordinator.allowsProofingEdit(end, in: self) {
            beforeString?.pointee = nil
            afterString?.pointee = nil
            return
        }
        super.smartInsert(for: pasteString, replacing: charRangeToReplace, before: beforeString, after: afterString)
    }

    override var rangeForUserCompletion: NSRange {
        let fallback = super.rangeForUserCompletion
        guard !hasMarkedText(), selectedRange().length == 0 else { return fallback }
        let text = sourceText as NSString
        let end = selectedRange().location
        var start = end
        while start > 0, end - start < 32 {
            let unit = text.character(at: start - 1)
            if (65...90).contains(unit) || (97...122).contains(unit) ||
                (48...57).contains(unit) || unit == 95 || unit == 43 || unit == 45 {
                start -= 1
            } else { break }
        }
        guard start > 0, text.character(at: start - 1) == 58 else { return fallback }
        return NSRange(location: start - 1, length: end - start + 1)
    }

    override func completions(forPartialWordRange charRange: NSRange,
                              indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        let matches = MarkdownEmoji.completions(in: sourceText, range: charRange)
        if !matches.isEmpty {
            index.pointee = 0
            return matches
        }
        return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        guard let projectedSelections else { return super.writablePasteboardTypes }
        return projectedSelections.contains(where: { $0.length > 0 }) ? [.string] : []
    }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let projectedSelections else { return super.writeSelection(to: pasteboard, type: type) }
        guard type == .string,
              let text = MarkdownMultipleSelections.clipboardText(in: sourceText,
                   selections: projectedSelections, separator: "") else { return false }
        return pasteboard.setString(text, forType: type)
    }

    override func copy(_ sender: Any?) {
        guard projectedSelections != nil else { return super.copy(sender) }
        copyProjectedSelections()
    }

    override func cut(_ sender: Any?) {
        guard projectedSelections != nil else { return super.cut(sender) }
        guard let ranges = rangesForMultipleEdit, copyProjectedSelections() else { return }
        replaceMultipleSelections(in: ranges, with: "")
    }

    @discardableResult
    private func copyProjectedSelections() -> Bool {
        let types = writablePasteboardTypes
        guard !types.isEmpty else { return false }
        return writeSelection(to: imagePasteboard, types: types)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if let ranges = rangesForMultipleEdit, let raw = imagePasteboard.string(forType: .string) {
            replaceMultipleSelections(in: ranges, with: raw)
            return
        }
        guard !hasMarkedText(), editorSelectedRanges.count == 1 else {
            super.paste(sender)
            return
        }
        if let onImagePaste, let data = Self.imageData(in: imagePasteboard) {
            onImagePaste(data)
            return
        }
        if let value = imagePasteboard.string(forType: .string) {
            if commandModel?.pasteURLAsLink(value) == true { return }
            if value.utf8.contains(13) || value.utf8.contains(10) {
                pasteText(value, from: imagePasteboard, preservingNewlines: false)
                return
            }
        }
        super.paste(sender)
    }

    var canImportImage: Bool {
        guard let model = commandModel else { return false }
        return model.textView === self && model.canExecuteCommand && model.imageImport == nil
    }

    // AppKit uses this requestor both for the Edit menu and to populate the standard
    // contextual menu. Capture the insertion point before the device returns its scan.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard sendType == nil, let returnType, ImageImportSource.supports(returnType) else {
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }
        cameraTarget = canImportImage ? ImageImportTarget(self) : nil
        return cameraTarget == nil ? nil : self
    }

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        guard pboard.types?.contains(where: { ImageImportSource.supports($0) }) == true else {
            return super.readSelection(from: pboard)
        }
        defer { cameraTarget = nil }
        guard canImportImage, let cameraTarget else { return false }
        return beginImageImport(from: pboard, isCamera: true, target: cameraTarget)
    }

    // Paste and Match Style, plain-text drag and drop, and the standard paste
    // fallback use the same LF buffer as keyboard paste.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable else { return false }
        guard type == .string, let raw = pboard.string(forType: type) else {
            return super.readSelection(from: pboard, type: type)
        }
        if let ranges = rangesForMultipleEdit { return replaceMultipleSelections(in: ranges, with: raw) }
        if !hasMarkedText(), raw.utf8.contains(13) || raw.utf8.contains(10) {
            return pasteText(raw, from: pboard, preservingNewlines: false)
        }
        guard raw.utf8.contains(13) else { return super.readSelection(from: pboard, type: type) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString(MarkdownTextFormat.normalizedText(raw), forType: type)
        if pboard.types?.contains(Self.smartPasteType) == true {
            board.setData(Data(), forType: Self.smartPasteType)
        }
        return super.readSelection(from: board, type: type)
    }

    func pastePreservingNewlines() {
        pasteClipboardText(preservingNewlines: true)
    }

    func pasteNormalizingWhitespace() {
        pasteClipboardText(preservingNewlines: false) { raw in
            EditorTextTransformation.normalizingWhitespaceForPaste(
                raw, dialect: commandModel?.markdownDialect ?? .extended)
        }
    }

    private func pasteClipboardText(preservingNewlines: Bool, transform: (String) -> String = { $0 }) {
        guard isEditable, !hasMarkedText(),
              let raw = imagePasteboard.string(forType: .string) else { return }
        let value = transform(raw)
        guard !value.isEmpty else { return }
        if let ranges = rangesForMultipleEdit {
            replaceMultipleSelections(in: ranges, with: value, preservingNewlines: preservingNewlines)
            return
        }
        pasteText(value, from: imagePasteboard, preservingNewlines: preservingNewlines)
    }

    // AppKit's pasteboard marker says that the clipboard text can be treated as whole words.
    private static let smartPasteType = NSPasteboard.PasteboardType("NeXT smart paste pasteboard type")

    @discardableResult
    private func pasteText(_ raw: String, from board: NSPasteboard, preservingNewlines: Bool) -> Bool {
        var before: NSString?
        var after: NSString?
        if smartInsertDeleteEnabled, board.types?.contains(Self.smartPasteType) == true {
            smartInsert(for: raw, replacing: selectedRange(), before: &before, after: &after)
        }
        let value = (before as String? ?? "") + raw + (after as String? ?? "")
        return replaceSelection(with: value, preservingNewlines: preservingNewlines)
    }

    @discardableResult
    func replaceSelection(with raw: String, preservingNewlines: Bool) -> Bool {
        let normalized = MarkdownTextFormat.normalizedText(raw)
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: normalized) else { return false }
        breakUndoCoalescing()
        pendingPaste = (raw, preservingNewlines)
        defer { pendingPaste = nil }
        replaceEditorCharacters(in: range, with: normalized)
        setSelectedRange(NSRange(location: range.location + normalized.utf16.count, length: 0))
        didChangeText()
        breakUndoCoalescing()
        return true
    }

    @objc private func pasteURLAsPlainText(_ sender: Any?) {
        guard isEditable else { return }
        super.paste(sender)
    }

    static func imageData(in pasteboard: NSPasteboard) -> Data? {
        pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditable else { return [] }
        guard Self.imageURL(in: sender.draggingPasteboard) != nil, onImageDrop != nil,
              !hasMarkedText() else { return super.draggingEntered(sender) }
        selectionBeforeImageDrag = selectedRange()
        imageDropLocation = dropInsertionLocation(for: sender.draggingLocation)
        return imageImportMode == .managedCopy ? .copy : .link
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditable else { return [] }
        guard Self.imageURL(in: sender.draggingPasteboard) != nil, onImageDrop != nil,
              !hasMarkedText() else { return super.draggingUpdated(sender) }
        setSelectedRange(NSRange(location: dropInsertionLocation(for: sender.draggingLocation), length: 0))
        imageDropLocation = selectedRange().location
        return imageImportMode == .managedCopy ? .copy : .link
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let selectionBeforeImageDrag {
            setSelectedRange(selectionBeforeImageDrag)
            self.selectionBeforeImageDrag = nil
            imageDropLocation = nil
            return
        }
        selectionBeforeImageDrag = nil
        imageDropLocation = nil
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        guard let url = Self.imageURL(in: sender.draggingPasteboard), let onImageDrop,
              !hasMarkedText() else { return super.performDragOperation(sender) }
        let location = dropInsertionLocation(for: sender.draggingLocation)
        if editorSession != nil { window?.makeFirstResponder(self) }
        setSelectedRange(NSRange(location: location, length: 0))
        selectionBeforeImageDrag = nil
        imageDropLocation = nil
        onImageDrop(url, location)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawPlaceholder()
        drawInvisibles(in: dirtyRect)
        if window?.firstResponder === self, window?.isKeyWindow == true,
           let projectedSelections, let visible = selectionLocations(in: dirtyRect) {
            insertionPointColor.setFill()
            let width = 1 / (window?.backingScaleFactor ?? 1)
            for range in projectedSelections.dropFirst() where range.length == 0 && visible.contains(range.location) {
                if var caret = caretRect(at: range.location, affinity: caretAffinity(at: range.location)) {
                    caret.size.width = width
                    caret.intersection(dirtyRect).fill()
                }
            }
        }
        guard let imageDropLocation,
              let indicator = imageDropIndicatorRect(at: imageDropLocation),
              indicator.intersects(dirtyRect) else { return }
        NSColor.controlAccentColor.setFill()
        indicator.fill()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawAdditionalSelectionOutlines(in: rect)
        if let x = pageGuideX, let color = textColor {
            let scale = window?.backingScaleFactor ?? 1
            let guide = NSRect(x: (x * scale).rounded() / scale, y: rect.minY,
                               width: 1 / scale, height: rect.height)
            color.withAlphaComponent(0.3).setFill()
            guide.intersection(rect).fill()
            color.withAlphaComponent(0.45).setFill()
            for tick in pageGuideTicks(in: rect) {
                NSRect(x: (tick.x * scale).rounded() / scale, y: tick.y - 3,
                       width: 1 / scale, height: 3).intersection(rect).fill()
            }
        }
        let showsSearch = commandModel?.hasDocumentSearchHighlights == true
        guard showsSearch || highlightPresentation.hasHighlights,
              let layoutManager, let textContainer else { return }
        highlightPresentation.drawCurrentLine(in: rect, textView: self, layoutManager: layoutManager,
                                              textContainer: textContainer)
        guard showsSearch || highlightPresentation.hasMarks else { return }
        let origin = textContainerOrigin
        let containerRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        highlightPresentation.drawMarks(visible: visible, textView: self, layoutManager: layoutManager,
                                        textContainer: textContainer)
        guard showsSearch, let commandModel else { return }
        // A border leaves the editor's foreground and background colors intact and is drawn
        // below the selection and glyphs. Neither text storage nor native Find uses this state.
        let color = EditorThemePalette.readable(.findHighlightColor, on: backgroundColor)
        color.setStroke()
        for range in commandModel.documentSearchHighlights(overlapping: visible) {
            let intersection = NSIntersectionRange(range, visible)
            let glyphs = layoutManager.glyphRange(forCharacterRange: intersection, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
                let frame = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0.5)
                guard frame.width > 0, frame.height > 0 else { return }
                NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2).stroke()
            }
        }
    }

    private func selectionLocations(in rect: NSRect) -> ClosedRange<Int>? {
        guard let first = selectionRow(atY: rect.minY), let last = selectionRow(atY: rect.maxY),
              first.range.location <= NSMaxRange(last.range) else { return nil }
        return first.range.location...NSMaxRange(last.range)
    }

    private func drawAdditionalSelectionOutlines(in dirtyRect: NSRect) {
        guard let projectedSelections, let layoutManager, let textContainer,
              let locations = selectionLocations(in: dirtyRect) else { return }
        let visible = NSRange(location: locations.lowerBound, length: locations.upperBound - locations.lowerBound)
        let active = window?.firstResponder === self && window?.isKeyWindow == true
        let color = active ? selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor
            : .unemphasizedSelectedTextBackgroundColor
        // TextKit only supplies the selected foreground for the native selection. An outline
        // leaves syntax colors readable when the theme's selection fill requires a different foreground.
        EditorThemePalette.readable(color, on: backgroundColor).setStroke()
        let origin = textContainerOrigin
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: dirtyRect).addClip()
        for range in projectedSelections.dropFirst() {
            let intersection = NSIntersectionRange(range, visible)
            guard intersection.length > 0 else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: intersection, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs,
                in: textContainer) { rect, _ in
                let outline = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0.5)
                if !outline.isEmpty { NSBezierPath(rect: outline).stroke() }
            }
        }
    }

    private func drawInvisibles(in dirtyRect: NSRect) {
        guard !hasMarkedText(), let invisiblePlan, let layoutManager, let textContainer else { return }
        let containerRect = dirtyRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let start = visible.location
        let end = NSMaxRange(visible)
        func firstVisible<Item>(_ items: [Item], location: (Item) -> Int) -> Int {
            var low = 0
            var high = items.count
            while low < high {
                let middle = (low + high) / 2
                if location(items[middle]) < start { low = middle + 1 }
                else { high = middle }
            }
            return low
        }
        func glyph(_ location: Int) -> (NSRange, NSRect)? {
            let range = layoutManager.glyphRange(forCharacterRange: NSRange(location: location, length: 1),
                                                 actualCharacterRange: nil)
            guard range.length > 0 else { return nil }
            let rect = layoutManager.boundingRect(forGlyphRange: range, in: textContainer)
            return (range, rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y))
        }
        if whitespaceOptions.showsIndentGuides {
            let first = firstVisible(invisiblePlan.guides, location: { $0 })
            for location in invisiblePlan.guides[first...].prefix(while: { $0 < end }) {
                guard let (range, rect) = glyph(location) else { continue }
                let line = layoutManager.lineFragmentRect(forGlyphAt: range.location,
                                                          effectiveRange: nil)
                let path = NSBezierPath()
                let x = rect.maxX - 1
                path.move(to: NSPoint(x: x, y: line.minY + textContainerOrigin.y))
                path.line(to: NSPoint(x: x, y: line.maxY + textContainerOrigin.y))
                path.lineWidth = 1
                NSColor.tertiaryLabelColor.withAlphaComponent(0.35).setStroke()
                path.stroke()
            }
        }
        if whitespaceOptions.showsCharacters {
            let font = NSFont.systemFont(ofSize: 9)
            let first = firstVisible(invisiblePlan.marks, location: { $0.location })
            for mark in invisiblePlan.marks[first...].prefix(while: { $0.location < end }) {
                guard let (range, rect) = glyph(mark.location) else { continue }
                let symbol: String
                let color: NSColor
                switch mark.kind {
                case .space: symbol = "·"; color = .tertiaryLabelColor
                case .trailingSpace: symbol = "·"; color = .systemOrange
                case .tab: symbol = "→"; color = .tertiaryLabelColor
                case .newline: symbol = "¶"; color = .tertiaryLabelColor
                case .differentNewline: symbol = "↵"; color = .systemOrange
                case let .control(code):
                    symbol = switch code {
                    case 0...0x1F: String(UnicodeScalar(0x2400 + UInt32(code))!)
                    case 0x7F: "␡"
                    default: "◇"
                    }
                    color = .systemOrange
                case .zeroWidth:
                    symbol = "¦"
                    color = .systemOrange
                }
                let attributes: [NSAttributedString.Key: Any] = [.font: font,
                    .foregroundColor: color.withAlphaComponent(0.75)]
                let size = (symbol as NSString).size(withAttributes: attributes)
                let isNewline = mark.kind == .newline || mark.kind == .differentNewline
                var point = NSPoint(x: isNewline ? rect.maxX : rect.midX - size.width / 2, y: rect.minY)
                switch mark.kind {
                case .control where rect.isEmpty, .zeroWidth where rect.isEmpty:
                    let line = layoutManager.lineFragmentRect(forGlyphAt: range.location, effectiveRange: nil)
                    let position = layoutManager.location(forGlyphAt: range.location)
                    point = NSPoint(x: line.minX + position.x + textContainerOrigin.x - size.width / 2,
                                    y: line.minY + textContainerOrigin.y)
                default:
                    break
                }
                (symbol as NSString).draw(at: point, withAttributes: attributes)
            }
        }
    }

    func imageDropIndicatorRect(at location: Int) -> NSRect? {
        guard let caret = caretRect(at: location) else { return nil }
        return NSRect(x: caret.minX, y: caret.minY, width: 2, height: max(caret.height, font?.pointSize ?? 13))
    }

    private func caretAffinity(at location: Int) -> NSSelectionAffinity {
        if projectedSelections == nil { return selectionAffinity }
        return upstreamCarets.contains(location) ? .upstream : .downstream
    }

    private func caretRect(at location: Int, affinity: NSSelectionAffinity? = nil) -> NSRect? {
        guard let layoutManager, let textContainer, let textStorage,
              (0...textStorage.length).contains(location) else { return nil }
        if location == textStorage.length {
            layoutManager.ensureLayout(for: textContainer)
            if layoutManager.extraLineFragmentTextContainer === textContainer {
                let extra = layoutManager.extraLineFragmentUsedRect
                let origin = textContainerOrigin
                return NSRect(x: origin.x + extra.midX, y: origin.y + extra.minY, width: 0, height: extra.height)
            }
        }
        guard textStorage.length > 0 else { return nil }
        // The text input client only reports screen rectangles for visible offsets. Use
        // local layout coordinates so secondary carets outside the viewport can move too.
        let isUpstream = (affinity ?? selectionAffinity) == .upstream && location > 0
            && !Self.isRowBreak(textStorage.mutableString.character(at: location - 1))
        let character = isUpstream ? location - 1 : min(location, textStorage.length - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard fragment.height > 0,
              let point = lineInsertionPoints(at: character).first(where: { $0.location == location }) else { return nil }
        let row = fragment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return NSRect(x: row.minX + point.x, y: row.minY, width: 0, height: row.height)
    }

    private func lineInsertionPoints(at character: Int, inDisplayOrder: Bool = false) -> [(location: Int, x: CGFloat)] {
        guard let layoutManager else { return [] }
        let count = layoutManager.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
            inDisplayOrder: inDisplayOrder, positions: nil, characterIndexes: nil)
        guard count > 0 else { return [] }
        var positions = [CGFloat](repeating: 0, count: count)
        var indexes = [Int](repeating: 0, count: count)
        layoutManager.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
            inDisplayOrder: inDisplayOrder, positions: &positions, characterIndexes: &indexes)
        return zip(indexes, positions).map { (location: $0.0, x: $0.1) }
    }

    func dropInsertionLocation(for windowPoint: NSPoint) -> Int {
        guard let layoutManager, let textContainer else { return (sourceText as NSString).length }
        let local = convert(windowPoint, from: nil)
        let containerPoint = NSPoint(x: local.x - textContainerOrigin.x,
                                     y: local.y - textContainerOrigin.y)
        return min((sourceText as NSString).length,
                   layoutManager.characterIndex(for: containerPoint, in: textContainer,
                                                fractionOfDistanceBetweenInsertionPoints: nil))
    }

    static func imageURL(in pasteboard: NSPasteboard) -> URL? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, urls.count == 1,
              let url = urls.first, url.isFileURL,
              UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return nil }
        return url
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        makeMarkdownMenu(baseMenu: super.menu(for: event), at: dropInsertionLocation(for: event.locationInWindow))
    }

    func makeMarkdownMenu(baseMenu: NSMenu?, at location: Int? = nil) -> NSMenu {
        let menu = (baseMenu?.copy() as? NSMenu) ?? NSMenu()
        if let image = localImage(at: location ?? selectedRange().location) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let extract = NSMenuItem(title: String(localized: "この画像からテキストを取り出す…"),
                                     action: #selector(extractImageText(_:)), keyEquivalent: "")
            extract.target = self
            extract.representedObject = image
            extract.isEnabled = canImportImage
            menu.addItem(extract)
        }
        if isEditable, selectedRange().length > 0,
           let value = imagePasteboard.string(forType: .string),
           MarkdownURLPaste.validURL(value) != nil {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let plainPaste = NSMenuItem(title: String(localized: "URL をそのまま貼り付け"),
                                        action: #selector(pasteURLAsPlainText(_:)), keyEquivalent: "")
            plainPaste.target = self
            menu.addItem(plainPaste)
        }
        for group in EditorCommand.contextGroups {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for command in group { add(command, to: menu) }
        }
        menu.addItem(.separator())
        let markdownMenu = NSMenu(title: "Markdown")
        let headingItem = NSMenuItem(title: String(localized: "見出しレベル"), action: nil, keyEquivalent: "")
        let headingMenu = NSMenu(title: String(localized: "見出しレベル"))
        for level in 0...6 {
            add(.heading(level: level), to: headingMenu)
        }
        headingItem.submenu = headingMenu
        markdownMenu.addItem(headingItem)
        let codeItem = NSMenuItem(title: String(localized: "コードブロック"), action: nil, keyEquivalent: "")
        let codeMenu = NSMenu(title: String(localized: "コードブロック"))
        add(.codeBlock(language: nil), to: codeMenu)
        for language in MarkdownCodeLanguage.allCases {
            add(.codeBlock(language: language), to: codeMenu)
        }
        codeItem.submenu = codeMenu
        markdownMenu.addItem(codeItem)
        markdownMenu.addItem(.separator())
        for command in EditorCommand.contextMarkdown {
            add(command, to: markdownMenu)
        }
        let markdownItem = NSMenuItem(title: "Markdown", action: nil, keyEquivalent: "")
        markdownItem.submenu = markdownMenu
        menu.addItem(markdownItem)
        return menu
    }

    private struct LocalImage {
        let destination: String
        let insertionLocation: Int
        let revision: Int
        let documentURL: URL?
    }

    private func localImage(at location: Int) -> LocalImage? {
        guard let model = commandModel, hoverDocumentContext.directoryURL != nil,
              (0..<sourceText.utf16.count).contains(location) else { return nil }
        let lineRange = (sourceText as NSString).lineRange(for: NSRange(location: location, length: 0))
        guard (sourceText as NSString).substring(with: lineRange).contains("![") else { return nil }
        let snapshot = model.matchingSnapshot
        guard !model.usesSharedAnalysis || snapshot != nil else { return nil }
        let analysis = snapshot?.analysis ?? MarkdownAnalysis(sourceText, dialect: model.markdownDialect)
        let visible = MarkdownSafeHTML.resourceText(in: sourceText, analysis: analysis)
        let line = (visible.text as NSString).substring(with: lineRange)
        guard let image = MarkdownImageLayout.image(at: location - lineRange.location, in: line,
                                                    references: visible.references),
              hoverDocumentContext.resolveLocalResource(image.destination) != nil else { return nil }
        return LocalImage(destination: image.destination, insertionLocation: lineRange.location + NSMaxRange(image.range),
                          revision: sourceRevision, documentURL: hoverDocumentContext.fileURL)
    }

    @objc private func extractImageText(_ item: NSMenuItem) {
        guard canImportImage, let image = item.representedObject as? LocalImage,
              image.revision == sourceRevision, image.documentURL == hoverDocumentContext.fileURL else { return }
        beginImageImport(destination: image.destination, insertionLocation: image.insertionLocation)
    }

    private func add(_ command: EditorCommand, to menu: NSMenu) {
        let item = NSMenuItem(title: command.title, action: #selector(performMarkdownCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        item.isEnabled = command.canExecute(in: commandModel)
        menu.addItem(item)
    }

    /// Menus validate their items again just before showing them, so availability must come from here.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let available = clipboardAvailability(for: menuItem.action) { return available }
        if menuItem.action == #selector(extractImageText(_:)) { return canImportImage }
        if menuItem.action == #selector(performMarkdownCommand(_:)) {
            guard let command = menuItem.representedObject as? EditorCommand else { return false }
            return command.canExecute(in: commandModel)
        }
        if let selection = proofingOption(for: menuItem.action),
           let settings = (delegate as? MarkdownTextEditor.Coordinator)?.proofingSettingsStore {
            // The active insertion point may suppress a saved proofreading option temporarily.
            menuItem.state = settings.proofing[keyPath: selection] ? .on : .off
            return isEditable
        }
        return super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        clipboardAvailability(for: item.action) ?? super.validateUserInterfaceItem(item)
    }

    private func clipboardAvailability(for action: Selector?) -> Bool? {
        guard let projectedSelections else { return nil }
        switch action {
        case #selector(copy(_:)): return projectedSelections.contains(where: { $0.length > 0 })
        case #selector(cut(_:)): return isEditable && projectedSelections.contains(where: { $0.length > 0 })
        default: return nil
        }
    }

    // The standard Edit submenus send these actions through the AppKit responder chain.
    override func toggleContinuousSpellChecking(_ sender: Any?) {
        if !toggleStoredProofingOption(\.checksSpelling) { super.toggleContinuousSpellChecking(sender) }
    }

    override func toggleGrammarChecking(_ sender: Any?) {
        if !toggleStoredProofingOption(\.checksGrammar) { super.toggleGrammarChecking(sender) }
    }

    override func toggleAutomaticSpellingCorrection(_ sender: Any?) {
        if !toggleStoredProofingOption(\.correctsSpelling) { super.toggleAutomaticSpellingCorrection(sender) }
    }

    override func toggleAutomaticQuoteSubstitution(_ sender: Any?) {
        if !toggleStoredProofingOption(\.usesSmartQuotes) { super.toggleAutomaticQuoteSubstitution(sender) }
    }

    override func toggleAutomaticDashSubstitution(_ sender: Any?) {
        if !toggleStoredProofingOption(\.usesSmartDashes) { super.toggleAutomaticDashSubstitution(sender) }
    }

    override func toggleAutomaticTextReplacement(_ sender: Any?) {
        if !toggleStoredProofingOption(\.usesTextReplacement) { super.toggleAutomaticTextReplacement(sender) }
    }

    override func toggleSmartInsertDelete(_ sender: Any?) {
        if !toggleStoredProofingOption(\.usesSmartInsertDelete) { super.toggleSmartInsertDelete(sender) }
    }

    private func proofingOption(for action: Selector?) -> KeyPath<EditorProofingSettings, Bool>? {
        switch action {
        case #selector(toggleContinuousSpellChecking(_:)): \.checksSpelling
        case #selector(toggleGrammarChecking(_:)): \.checksGrammar
        case #selector(toggleAutomaticSpellingCorrection(_:)): \.correctsSpelling
        case #selector(toggleAutomaticQuoteSubstitution(_:)): \.usesSmartQuotes
        case #selector(toggleAutomaticDashSubstitution(_:)): \.usesSmartDashes
        case #selector(toggleAutomaticTextReplacement(_:)): \.usesTextReplacement
        case #selector(toggleSmartInsertDelete(_:)): \.usesSmartInsertDelete
        default: nil
        }
    }

    /// A text view that is not attached to the document settings keeps AppKit's default action.
    private func toggleStoredProofingOption(_ option: WritableKeyPath<EditorProofingSettings, Bool>) -> Bool {
        guard let coordinator = delegate as? MarkdownTextEditor.Coordinator,
              let settings = coordinator.proofingSettingsStore else { return false }
        guard isEditable else { return true }
        settings.proofing[keyPath: option].toggle()
        coordinator.proofing = settings.proofing
        coordinator.applyProofing()
        return true
    }

    @objc private func performMarkdownCommand(_ item: NSMenuItem) {
        guard let command = item.representedObject as? EditorCommand else { return }
        command.perform(on: commandModel)
    }
}

enum EditorPageGuide {
    struct Boundary: Equatable {
        let range: NSRange
        let fraction: CGFloat
    }

    static func boundary(after column: Int, from start: Int, in source: NSString,
                         tabWidth: Int) -> Boundary? {
        guard column > 0 else { return nil }
        var location = start
        var columns = 0
        let tabWidth = max(1, tabWidth)
        while location < source.length {
            let first = source.character(at: location)
            let range: NSRange
            let width: Int
            switch first {
            case 0x0A...0x0D, 0x85, 0x2028, 0x2029:
                return nil
            case 0x09:
                range = NSRange(location: location, length: 1)
                width = tabWidth - columns % tabWidth
            case 0...0x7F where location + 1 == source.length || source.character(at: location + 1) < 0x80:
                range = NSRange(location: location, length: 1)
                width = 1
            default:
                range = source.rangeOfComposedCharacterSequence(at: location)
                let character = source.substring(with: range)
                width = character.unicodeScalars.contains(where: EditorUnicode.occupiesTwoColumns) ? 2 : 1
            }
            if columns + width >= column {
                return Boundary(range: range, fraction: CGFloat(column - columns) / CGFloat(width))
            }
            columns += width
            location = NSMaxRange(range)
        }
        return nil
    }
}

extension EditorTextView {
    func pageGuideTicks(in rect: NSRect) -> [NSPoint] {
        guard let column = pageGuideColumn, let guideX = pageGuideX,
              let manager = layoutManager, let container = textContainer,
              let source = textStorage?.mutableString, source.length > 0 else { return [] }
        let origin = textContainerOrigin
        let visible = manager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let lineIndex = (enclosingScrollView?.verticalRulerView as? MarkdownLineNumberRulerView)?.index
        var previousStart: Int?
        var boundary: EditorPageGuide.Boundary?
        var ticks: [NSPoint] = []
        manager.enumerateLineFragments(forGlyphRange: visible) { fragment, _, _, glyphs, _ in
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard characters.length > 0 else { return }
            let start: Int
            if let lineIndex {
                start = lineIndex.start(containing: characters.location)
            } else {
                var lineStart = 0
                source.getLineStart(&lineStart, end: nil, contentsEnd: nil,
                                    for: NSRange(location: characters.location, length: 0))
                start = lineStart
            }
            if previousStart != start {
                previousStart = start
                boundary = EditorPageGuide.boundary(after: column, from: start, in: source,
                                                     tabWidth: self.whitespaceTabWidth)
            }
            guard let boundary, NSLocationInRange(boundary.range.location, characters) else { return }
            let target = manager.glyphRange(forCharacterRange: boundary.range, actualCharacterRange: nil)
            guard target.length > 0 else { return }
            let frame = manager.boundingRect(forGlyphRange: target, in: container)
            guard frame.width > 0 else { return }
            var bidiLevel: UInt8 = 0
            _ = manager.getGlyphs(in: NSRange(location: target.location, length: 1), glyphs: nil,
                                  properties: nil, characterIndexes: nil, bidiLevels: &bidiLevel)
            let fraction = bidiLevel.isMultiple(of: 2) ? boundary.fraction : 1 - boundary.fraction
            let x = origin.x + frame.minX + fraction * frame.width
            let y = origin.y + fragment.maxY
            if abs(x - guideX) > 1, x >= rect.minX, x <= rect.maxX, y > rect.minY, y - 3 < rect.maxY {
                ticks.append(NSPoint(x: x, y: y))
            }
        }
        return ticks
    }
}

extension EditorTextView: @MainActor NSTextStorageDelegate {
    /// 本文の置き換え、入力、フォントの再設定は、すべてここを通る。
    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        FallbackFontAssigner.shared.assignFonts(in: textStorage, range: editedRange)
    }
}

extension EditorTextView: @preconcurrency NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard let font = appliedBodyFont else { return false }
        // 日本語だけの行にも本文フォントの ascent を確保する。代替フォントだけで
        // baseline を決めると、後から Menlo の英数字を入力したときに既存の文字が下がる。
        // 大きい代替フォントの領域は縮めず、baseline の移動分だけ下側の領域も広げる。
        let minimumBaseline = layoutManager.defaultBaselineOffset(for: font)
        let adjustment = max(0, minimumBaseline - baselineOffset.pointee)
        guard adjustment > 0 else { return false }
        baselineOffset.pointee += adjustment
        lineFragmentRect.pointee.size.height += adjustment
        lineFragmentUsedRect.pointee.size.height += adjustment
        return true
    }

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard !foldedPlans.isEmpty else { return 0 }
        var properties = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        var changed = false
        for offset in properties.indices where foldedPlans.contains(where: {
            NSLocationInRange(charIndexes[offset], $0.hiddenRange)
        }) {
            properties[offset] = .null
            changed = true
        }
        guard changed else { return 0 }
        properties.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            layoutManager.setGlyphs(glyphs, properties: base, characterIndexes: charIndexes,
                font: aFont, forGlyphRange: glyphRange)
        }
        return glyphRange.length
    }
}
