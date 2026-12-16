import SwiftUI
import UIKit

struct MobileEditorWorkspace: View {
    @Binding var document: MarkdownDocument
    @AppStorage private(set) var showsFrontMatter: Bool
    @AppStorage private(set) var formatsFrontMatter: Bool
    @AppStorage private(set) var preservesSoftLineBreaks: Bool
    @AppStorage private(set) var editorFont: MobileEditorFont
    @State private var showingSettings = false
    @State private var editorState = MobileEditorState()
    @State private var selection = MobileTextSelection()
    @StateObject private var previewStore = MobilePreviewStore()
    @State private var exporting = false
    @State private var exportError: String?
    @State private var previewPosition: Int?
    @State private var editorFocused = false
    @State private var showingEditConflict = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(document: Binding<MarkdownDocument>, preferences: UserDefaults = .standard) {
        _document = document
        _showsFrontMatter = AppStorage(wrappedValue: false, "mobile.showsFrontMatterInPreview", store: preferences)
        _formatsFrontMatter = AppStorage(wrappedValue: false, "mobile.formatsFrontMatterInPreview", store: preferences)
        _preservesSoftLineBreaks = AppStorage(wrappedValue: false, "mobile.preservesSoftLineBreaksInPreview", store: preferences)
        // AppStorage reads an unknown stored value as the default.
        _editorFont = AppStorage(wrappedValue: .default, MobileEditorFont.storageKey, store: preferences)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = MobileEditorLayout(width: geometry.size.width,
                accessibilityText: dynamicTypeSize.isAccessibilitySize,
                presentation: editorState.presentation, compactPreview: editorState.compactPreview)
            let previewSource = layout.previewSource(document.text).map(MarkdownSourceText.init)
            HStack(spacing: 0) {
                if layout.showsEditor {
                    // Not TextEditor: it jumps while typing in long wrapped documents (issue #84).
                    MobileMarkdownTextView(text: $document.text, selection: selection, isFocused: $editorFocused,
                        isFindNavigatorPresented: $editorState.showsFindNavigator, font: editorFont,
                        onConflict: { showingEditConflict = true })
                        .modifier(MobileFindNavigator(editorState: $editorState))
                }
                if layout.showsEditor && layout.showsPreview { Divider() }
                if layout.showsPreview { previewContent }
            }
            .onChange(of: previewSource, initial: true) { _, source in
                previewStore.update(source: source?.text)
            }
            .onChange(of: layout.showsEditor) { _, visible in
                if !visible {
                    editorFocused = false
                    editorState.dismissFindNavigator()
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("検索・置換", systemImage: "magnifyingglass") {
                        editorState.showFindNavigator()
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityIdentifier("findAndReplace")
                }
                if !(layout.showsEditor && layout.showsPreview) {
                    ToolbarItem(placement: .primaryAction) {
                        Button(layout.showsEditor ? String(localized: "プレビュー") : String(localized: "編集"),
                               systemImage: layout.showsEditor ? "eye" : "square.and.pencil") {
                            editorFocused = false
                            editorState.togglePreview(showsEditor: layout.showsEditor)
                        }
                        .accessibilityIdentifier("togglePreview")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("表示", systemImage: "rectangle.split.2x1") {
                        Picker("表示", selection: $editorState.presentation) {
                            Text("自動").tag(MobileEditorPresentation.automatic)
                            Text("編集").tag(MobileEditorPresentation.editor)
                            Text("プレビュー").tag(MobileEditorPresentation.preview)
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("コピーを書き出す", systemImage: "square.and.arrow.up") { exporting = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("設定", systemImage: "gearshape") {
                        editorFocused = false
                        showingSettings = true
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("openSettings")
                }
            }
        }
        .onDisappear { previewStore.cancel() }
        .sheet(isPresented: $showingSettings) {
            MobilePreferencesView(editorFont: $editorFont, preservesSoftLineBreaks: $preservesSoftLineBreaks,
                showsFrontMatter: $showsFrontMatter, formatsFrontMatter: $formatsFrontMatter)
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: MarkdownDocument.markdownType) { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert("入力内容と外部の変更が競合しました", isPresented: $showingEditConflict) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("本文に両方の内容を残しました。LOCAL（入力内容）とEXTERNAL（外部の変更）を確認し、不要な部分と競合記号を削除してください。")
        }
        .alert("書き出しできませんでした", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    private var previewContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if showsFrontMatter, let frontMatter = previewStore.preview.frontMatter {
                    MobileFrontMatterPreviewView(raw: frontMatter.raw,
                        rows: previewStore.preview.frontMatterRows, formatsProperties: formatsFrontMatter)
                }
                ForEach(previewStore.preview.blocks) { block in
                    previewBlock(block)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .textSelection(.enabled)
        }
        .scrollPosition(id: $previewPosition)
        .accessibilityIdentifier("markdownPreview")
    }

    @ViewBuilder
    private func previewBlock(_ block: MobileMarkdownPreview.Block) -> some View {
        if block.isRule {
            Divider()
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let marker = block.listMarker { Text(marker) }
                Text(block.displayText(preservesSoftLineBreaks: preservesSoftLineBreaks))
                    .font(font(for: block))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(block.headingLevel == nil ? [] : .isHeader)
            }
            .accessibilityElement(children: .combine)
            .padding(.leading, CGFloat(min(block.indentation, 4)) * 12)
            .padding(block.isCode || block.isQuote ? 12 : 0)
            .background(block.isCode || block.isQuote ? Color(uiColor: .secondarySystemBackground) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func font(for block: MobileMarkdownPreview.Block) -> Font {
        if block.isCode { return .body.monospaced() }
        switch block.headingLevel {
        case 1: return .largeTitle.bold()
        case 2: return .title.bold()
        case 3: return .title2.bold()
        case .some: return .headline
        case nil: return .body
        }
    }
}

/// Native find presentation must follow the editor's insertion and navigation transition.
/// `MobileMarkdownTextView` presents and dismisses the system find navigator from
/// `showsFindNavigator`. This modifier delays new requests and adds the result count row.
struct MobileFindNavigator: ViewModifier {
    @Binding var editorState: MobileEditorState
    @ScaledMetric(relativeTo: .caption) private var counterHeight = 28

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
                // Keep the editor's drawing out of the separate count row.
                .clipped()
            if editorState.showsFindNavigator {
                MobileFindResultCounter()
                    .frame(height: counterHeight)
                    .padding(.horizontal, 12)
                    .background(.bar)
            }
        }
        .task(id: editorState.findRequested) {
            guard editorState.findRequested else { return }
            // A yield alone can still run before UIKit finishes installing the find interaction.
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard !Task.isCancelled else { return }
            editorState.presentRequestedFindNavigator()
        }
    }
}

/// UIKit can hide its in-field counter when the current index gains a digit.
/// Keep the system search/replace controls and give the count its own layout space.
struct MobileFindResultCounter: UIViewRepresentable {
    func makeUIView(context: Context) -> CounterLabel { CounterLabel() }
    func updateUIView(_ view: CounterLabel, context: Context) { view.startIfNeeded() }
    static func dismantleUIView(_ view: CounterLabel, coordinator: ()) { view.stop() }

    final class CounterLabel: UILabel {
        private weak var editor: UITextView?
        private var refreshTask: Task<Void, Never>?

        init() {
            super.init(frame: .zero)
            font = .preferredFont(forTextStyle: .caption1)
            adjustsFontForContentSizeCategory = true
            textColor = .secondaryLabel
            textAlignment = .right
            accessibilityIdentifier = "findResultCount"
            accessibilityLabel = String(localized: "検索・置換")
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { stop() } else { startIfNeeded() }
        }

        func startIfNeeded() {
            guard window != nil, refreshTask == nil else { return }
            refreshTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.window != nil else { return }
                    self.refresh()
                    // UIFindSession has no public result-change notification. Read its
                    // inexpensive state only while the find navigator is presented.
                    do { try await Task.sleep(for: .milliseconds(50)) }
                    catch { return }
                }
            }
        }

        func stop() {
            refreshTask?.cancel()
            refreshTask = nil
            editor = nil
        }

        private func refresh() {
            if editor?.window == nil { editor = findEditor() }
            guard let editor, let interaction = editor.findInteraction,
                  let current = interaction.activeFindSession else {
                if text != nil { text = nil; accessibilityValue = nil }
                return
            }
            let total = max(0, current.resultCount)
            let index = current.highlightedResultIndex
            let summary = (0..<total).contains(index) ? "\(index + 1) / \(total)" : "\(total)"
            if text != summary {
                text = summary
                accessibilityValue = summary
                invalidateIntrinsicContentSize()
            }
        }

        private func findEditor() -> UITextView? {
            func editor(in view: UIView) -> UITextView? {
                if let textView = view as? UITextView, textView.isFindInteractionEnabled { return textView }
                return view.subviews.lazy.compactMap { editor(in: $0) }.first
            }
            var ancestor = superview
            while let view = ancestor {
                if let found = editor(in: view) { return found }
                ancestor = view.superview
            }
            return nil
        }
    }
}

struct MobilePreferencesView: View {
    @Binding var editorFont: MobileEditorFont
    @Binding var preservesSoftLineBreaks: Bool
    @Binding var showsFrontMatter: Bool
    @Binding var formatsFrontMatter: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("フォント", selection: $editorFont) {
                        ForEach(MobileEditorFont.Category.allCases, id: \.self) { category in
                            Section(category.title) {
                                ForEach(MobileEditorFont.options(in: category), id: \.self) { font in
                                    // Each option is shown in its own font, at the editor's size.
                                    Text(verbatim: font.title)
                                        .font(Font(MobileMarkdownTextView.font(for: dynamicTypeSize, choice: font)))
                                        .tag(font)
                                }
                            }
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("editorFont")
                } header: {
                    Text("エディタ")
                } footer: {
                    Text("文字の大きさは、システムのテキストサイズの設定に従います。")
                }
                Section {
                    Toggle("本文の改行をそのまま表示", isOn: $preservesSoftLineBreaks)
                        .accessibilityIdentifier("preserveLineBreaks")
                } header: {
                    Text("Markdownの解釈")
                } footer: {
                    Text("オンにすると、段落内の改行1つもプレビューで改行します。オフにすると空白として表示します。原文と書き出しには影響しません。")
                }
                Section {
                    Toggle("フロントマターを表示", isOn: $showsFrontMatter)
                        .accessibilityIdentifier("showFrontMatter")
                    Toggle("Obsidianのプロパティを整形して表示", isOn: $formatsFrontMatter)
                        .disabled(!showsFrontMatter)
                        .accessibilityIdentifier("formatFrontMatter")
                } header: {
                    Text("フロントマター")
                } footer: {
                    Text("先頭のYAMLを項目ごとに小さな文字で表示します。オフにするとYAMLをそのまま表示します。")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                        .accessibilityIdentifier("closeSettings")
                }
            }
        }
    }
}

extension MobileEditorFont {
    var title: String {
        switch self {
        case .monospacedSystem: String(localized: "システム等幅")
        case .menlo: "Menlo"
        case .courierNew: "Courier New"
        case .system: String(localized: "システム")
        case .hiraginoSans: String(localized: "ヒラギノ角ゴシック")
        case .serifSystem: String(localized: "システムセリフ（New York）")
        case .hiraginoMincho: String(localized: "ヒラギノ明朝")
        case .georgia: "Georgia"
        case .roundedSystem: String(localized: "システム丸ゴシック（SF Rounded）")
        case .hiraginoMaruGothic: String(localized: "ヒラギノ丸ゴ")
        }
    }
}

extension MobileEditorFont.Category {
    var title: String {
        switch self {
        case .monospaced: String(localized: "等幅")
        case .gothic: String(localized: "ゴシック")
        case .serif: String(localized: "明朝・セリフ")
        case .rounded: String(localized: "丸ゴシック")
        }
    }
}

struct MobileFrontMatterPreviewView: View {
    let raw: String
    let rows: [FrontMatterPreviewProperties.Row]?
    let formatsProperties: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("フロントマター")
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
            if formatsProperties, let rows {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            Text(verbatim: row.key).foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                            propertyValue(row)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.key).foregroundStyle(.secondary)
                            propertyValue(row)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(verbatim: raw).font(.caption.monospaced())
            }
        }
        .font(.caption)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("frontMatterPreview")
    }

    private func propertyValue(_ row: FrontMatterPreviewProperties.Row) -> some View {
        Text(verbatim: row.values.joined(separator: " · "))
            .font(row.isVerbatim ? .caption.monospaced() : .caption)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
