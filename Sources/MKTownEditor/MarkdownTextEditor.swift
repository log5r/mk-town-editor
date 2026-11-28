import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MarkdownTextEditor: NSViewRepresentable {
    @Binding var text: String
    let model: MarkdownEditorModel
    var document: Binding<MarkdownDocument>?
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
        Coordinator(text: $text, model: model, document: document)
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
        textView.string = text
        textView.isRichText = false
        textView.updateEditorEditability(isEditable)
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textStyle.apply(to: textView)
        textView.whitespaceOptions = whitespaceOptions
        textView.whitespaceTabWidth = textStyle.tabWidth
        textView.documentFormat = document?.wrappedValue.format ?? MarkdownTextFormat()
        textView.refreshInvisibles()
        context.coordinator.appliedTextStyle = textStyle
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        scrollView.documentView = textView
        textView.pageGuideColumn = layoutOptions.showsPageGuide ? layoutOptions.pageGuideColumn : nil
        layoutOptions.apply(to: textView, in: scrollView)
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
        context.coordinator.isRestoringSession = true
        model.connect(textView, scrollView: scrollView)
        textView.commandModel = model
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
        textView.onFocused = { [weak textView, weak model, weak coordinator = context.coordinator] in
            guard let textView, let model else { return }
            model.editorDidGainFocus(textView)
            coordinator?.applyProofingLanguage()
            coordinator?.refreshSyntax()
        }
        textView.onBlurred = { [weak coordinator = context.coordinator] in
            Task { @MainActor [weak coordinator] in coordinator?.refreshSyntax() }
        }
        scrollView.onWindowAttached = { [weak textView, weak model, weak coordinator = context.coordinator, weak scrollView] in
            guard let textView, let model, let coordinator, let scrollView else { return }
            guard model.textView === textView else { return }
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
        coordinator.cancelTypewriterFollow()
        coordinator.cancelVisibleSourceChange()
        if let textView = scrollView.documentView as? NSTextView {
            (textView as? EditorTextView)?.cancelLinkHover()
            (textView as? EditorTextView)?.cancelTransientHighlights()
            coordinator.model.disconnect(textView, scrollView: scrollView)
        }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        model.beginViewUpdate()
        defer { model.endViewUpdate() }
        guard let textView = scrollView.documentView as? EditorTextView else { return }
        context.coordinator.document = document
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
        let selections = textView.selectedRanges.map(\.rangeValue)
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
        textView.setSelectedRanges(restored.map(NSValue.init(range:)), affinity: .upstream,
                                   stillSelecting: false)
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
        var document: Binding<MarkdownDocument>?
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

        init(text: Binding<String>, model: MarkdownEditorModel, document: Binding<MarkdownDocument>? = nil) {
            _text = text
            self.model = model
            self.document = document
        }

        func textDidChange(_ notification: Notification) {
            guard let textView, textView.isEditable else { return }
            if let editor = textView as? EditorTextView, editor.isChangingEditability { return }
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
                text = source
                return
            }
            var updated = document.wrappedValue
            let previousFormat = updated.format
            let undoManager = editor.undoManager
            let undoing = undoManager?.isUndoing == true || undoManager?.isRedoing == true
            let paste = editor.pendingPaste
            if !undoing, let edit = editor.approvedEdit,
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
            if let undoManager, !undoing, previousFormat != updated.format {
                registerFormatUndo(from: updated.format, to: previousFormat, in: undoManager)
            }
            document.wrappedValue = updated
            editor.documentFormat = updated.format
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
                MarkdownSyntaxHighlighter.apply(to: textView, spans: displaySpans ?? [], palette: palette)
                if usesInlineLivePresentation,
                   let displaySpans {
                    inlineLiveDisplay = MarkdownInlineLiveDisplay(textView: textView,
                        ranges: MarkdownInlineLivePresentation.markerRanges(in: source,
                            spans: displaySpans,
                            analysis: analysis))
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
            let selections = textView.window?.firstResponder === textView
                ? textView.selectedRanges.map(\.rangeValue) : []
            inlineLiveDisplay?.update(in: textView,
                activeLines: MarkdownInlineLivePresentation.activeLines(in: source, selections: selections),
                force: needsBase)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, model.textView === textView else { return }
            model.beginViewUpdate()
            defer { model.endViewUpdate() }
            (textView as? EditorTextView)?.unfold(containing: textView.selectedRange())
            model.selectionDidChange(textView.selectedRanges.map(\.rangeValue))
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
            let protected = dialectPending || proofingRangesWereDiscarded || textView.selectedRanges.contains {
                let selection = $0.rangeValue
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
    private var cachedSource: String?
    private var observesSourceEdits = false
    private var pendingCharacterEdit: (range: NSRange, delta: Int)?
    fileprivate var approvedEdit: (range: NSRange, replacement: String)?
    fileprivate var pendingPaste: (raw: String, preserve: Bool)?
    private(set) var sourceRevision = 0
    private(set) var sourceReadCount = 0
    private let highlightPresentation = EditorHighlightPresentation()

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
        guard isEditable else { return false }
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if allowed, let replacementString {
            pendingCharacterEdit = (affectedCharRange, replacementString.utf16.count - affectedCharRange.length)
            approvedEdit = (affectedCharRange, replacementString)
        }
        return allowed
    }

    @objc private func sourceStorageDidChange(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        (textContainer as? EditorTextContainer)?.invalidateLineIndentation()
        let expected = pendingCharacterEdit
        pendingCharacterEdit = nil
        commandModel?.sourceStorageDidChange(range: expected?.range ?? NSRange(location: 0, length: 0), delta: expected?.delta ?? 0,
            undoing: expected == nil || undoManager?.isUndoing == true || undoManager?.isRedoing == true)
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
        guard isEditable else { return }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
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
        linkHover.cancel()
        super.mouseDown(with: event)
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
        super.unmarkText()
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
        let before = foldedPlans.count
        foldedPlans.removeAll { plan in
            selection.length == 0
                ? NSLocationInRange(selection.location, plan.hiddenRange)
                : NSIntersectionRange(selection, plan.hiddenRange).length > 0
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
            cancelTransientHighlights()
            onBlurred?()
        }
        return didResign
    }

    override func insertNewline(_ sender: Any?) {
        if commandModel?.continueListOrQuote() == true { return }
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        if commandModel?.advanceSnippetPlaceholder(backwards: false) == true { return }
        if commandModel?.expandSnippetTrigger() == true { return }
        if commandModel?.moveTableCell(backwards: false) == true { return }
        if commandModel?.changeIndentation(.indent, includesPlainText: true) == true { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if commandModel?.advanceSnippetPlaceholder(backwards: true) == true { return }
        if commandModel?.moveTableCell(backwards: true) == true { return }
        if commandModel?.changeIndentation(.outdent, includesPlainText: true) == true { return }
        super.insertBacktab(sender)
    }

    private var firstPeriodSpace: (caret: Int, revision: Int, time: TimeInterval)?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if ranges != selectedRanges { firstPeriodSpace = nil }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let firstSpace = firstPeriodSpace
        firstPeriodSpace = nil
        guard isEditable else { return }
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
                    super.insertText(". ", replacementRange: space)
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
            super.insertText(insertString, replacementRange: replacementRange)
            if mayStart, sourceRevision == revision + 1, selectedRange().location == selection.location + 1 {
                firstPeriodSpace = (selection.location + 1, sourceRevision, time)
            }
            return
        }
        if let typed = insertString as? String,
           commandModel?.completeSymbol(typed, replacementRange: replacementRange) == true { return }
        super.insertText(insertString, replacementRange: replacementRange)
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

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        guard !hasMarkedText(), selectedRanges.count == 1 else {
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

    // Paste and Match Style, plain-text drag and drop, and the standard paste
    // fallback use the same LF buffer as keyboard paste.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable else { return false }
        guard type == .string, let raw = pboard.string(forType: type) else {
            return super.readSelection(from: pboard, type: type)
        }
        if !hasMarkedText(), selectedRanges.count == 1, raw.utf8.contains(13) || raw.utf8.contains(10) {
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
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
              let raw = imagePasteboard.string(forType: .string) else { return }
        pasteText(raw, from: imagePasteboard, preservingNewlines: true)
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
        guard let imageDropLocation,
              let indicator = imageDropIndicatorRect(at: imageDropLocation),
              indicator.intersects(dirtyRect) else { return }
        NSColor.controlAccentColor.setFill()
        indicator.fill()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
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
        guard let window, location >= 0,
              location <= (sourceText as NSString).length else { return nil }
        let screen = firstRect(forCharacterRange: NSRange(location: location, length: 0),
                               actualRange: nil)
        let local = convert(window.convertFromScreen(screen), from: nil)
        return NSRect(x: local.minX, y: local.minY, width: 2,
                      height: max(local.height, font?.pointSize ?? 13))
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
        makeMarkdownMenu(baseMenu: super.menu(for: event))
    }

    func makeMarkdownMenu(baseMenu: NSMenu?) -> NSMenu {
        let menu = (baseMenu?.copy() as? NSMenu) ?? NSMenu()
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

    private func add(_ command: EditorCommand, to menu: NSMenu) {
        let item = NSMenuItem(title: command.title, action: #selector(performMarkdownCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        item.isEnabled = command.canExecute(in: commandModel)
        menu.addItem(item)
    }

    /// Menus validate their items again just before showing them, so availability must come from here.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
