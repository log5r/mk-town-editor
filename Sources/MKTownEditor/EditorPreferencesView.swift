import AppKit
import SwiftUI

struct EditorPreferencesView: View {
    @ObservedObject var settingsStore: EditorSettingsStore
    @State private var extensionError: String?
    @State private var themeLibraryTarget: ThemeTarget = .editor
    /// エディタのフォントの候補。エディタの設定を開いたときと、フォントの追加・削除の通知で読み直す。
    @State private var installedFontFamilies: [EditorFontFamily] = []
    @AppStorage("graphvizRendererPath") private var graphvizPath = ""
    @AppStorage("plantUMLJarPath") private var plantUMLPath = ""

    /// The Settings window follows the macOS convention: a toolbar tab per area and controls
    /// that take effect as soon as they change, with no Save button (#52).
    enum Pane: String, CaseIterable {
        case general, editor, preview, themes, proofing, statistics, snippets, extensions, keyboard

        var title: String {
            switch self {
            case .general: String(localized: "一般")
            case .editor: String(localized: "エディタ")
            case .preview: String(localized: "プレビュー")
            case .themes: String(localized: "配色")
            case .proofing: String(localized: "校正")
            case .statistics: String(localized: "統計")
            case .snippets: String(localized: "スニペット")
            case .extensions: String(localized: "拡張")
            case .keyboard: String(localized: "キーボード")
            }
        }

        var symbolName: String {
            switch self {
            case .general: "gearshape"
            case .editor: "square.and.pencil"
            case .preview: "eye"
            case .themes: "paintpalette"
            case .proofing: "textformat.abc.dottedunderline"
            case .statistics: "chart.bar"
            case .snippets: "text.insert"
            case .extensions: "puzzlepiece.extension"
            case .keyboard: "keyboard"
            }
        }
    }

    private static let paneStorageKey = "settingsPane"
    @AppStorage(EditorPreferencesView.paneStorageKey) private var selectedPane = Pane.general

    static func selectPane(_ pane: Pane) {
        UserDefaults.standard.set(pane.rawValue, forKey: paneStorageKey)
    }

    var body: some View {
        TabView(selection: $selectedPane) {
            ForEach(Pane.allCases, id: \.self) { pane in
                paneContent(pane)
                    .tabItem { Label(pane.title, systemImage: pane.symbolName) }
                    .tag(pane)
            }
        }
        .frame(width: 600, height: 520)
        .alert("拡張を読み込めません", isPresented: Binding(get: { extensionError != nil },
            set: { if !$0 { extensionError = nil } })) {
            Button("OK") { extensionError = nil }
        } message: { Text(extensionError ?? "") }
    }

    @ViewBuilder
    private func paneContent(_ pane: Pane) -> some View {
        switch pane {
        case .general: generalPane
        case .editor: editorPane
        case .preview: previewPane
        case .themes: ThemeLibraryView(settingsStore: settingsStore, target: $themeLibraryTarget)
        case .proofing: proofingPane
        case .statistics: statisticsPane
        case .snippets: snippetsPane
        case .extensions: extensionsPane
        case .keyboard:
            EditorShortcutPreferencesView(settingsStore: settingsStore)
                .padding(20)
        }
    }

    private var generalPane: some View {
        Form {
            Section("書類") {
                Picker("書類を開いたときの表示", selection: binding(\.documentOpeningMode, default: .default)) {
                    ForEach(DocumentOpeningMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("添付ファイルの保存先", selection: binding(\.attachmentDirectory, default: .assets)) {
                    ForEach(AttachmentDirectory.allCases, id: \.self) { directory in
                        Text(directory.title).tag(directory)
                    }
                }
                Picker("Markdown構文", selection: binding(\.markdownDialect, default: .extended)) {
                    ForEach(MarkdownDialect.allCases, id: \.self) { dialect in
                        Text(dialect.title).tag(dialect)
                    }
                }
                Toggle("改行コードが混在する書類を開くときに確認", isOn: binding(\.asksAboutMixedNewlines, default: true))
                if settingsStore.hasSuppressedMixedNewlinePrompts {
                    Button("確認を省略した書類でも再び確認する") { settingsStore.resetMixedNewlinePrompts() }
                        .disabled(settingsStore.app.asksAboutMixedNewlines == false)
                }
            }
            Section("文字コードの自動判別") {
                let enabled = settingsStore.encodingCandidates
                let disabled = MarkdownTextEncoding.allCases.filter { !enabled.contains($0) }
                ForEach(enabled + disabled) { encoding in
                    HStack {
                        Toggle(encoding.title, isOn: Binding(
                            get: { enabled.contains(encoding) },
                            set: { settingsStore.setDetectionEnabled($0, for: encoding) }))
                            .toggleStyle(.checkbox)
                        Spacer()
                        if let index = enabled.firstIndex(of: encoding) {
                            Button { settingsStore.moveEncodingCandidate(encoding, by: -1) } label: {
                                Image(systemName: "chevron.up")
                            }
                            .accessibilityLabel("\(encoding.title)の優先順位を上げる")
                            .disabled(index == 0)
                            Button { settingsStore.moveEncodingCandidate(encoding, by: 1) } label: {
                                Image(systemName: "chevron.down")
                            }
                            .accessibilityLabel("\(encoding.title)の優先順位を下げる")
                            .disabled(index == enabled.count - 1)
                        }
                    }
                }
                Text("BOMや文字コードの宣言がない場合に使う候補です。複数の候補で読めるときは上の候補を優先します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("ネットワーク") {
                Toggle("リモート画像を読み込む", isOn: binding(\.loadsRemoteImages, default: false))
                Toggle("外部リンクのホバー時にページ情報を取得", isOn: binding(\.loadsExternalLinkPreviews, default: false))
            }
            commandLineSection
            SettingsArchiveSection(settingsStore: settingsStore)
        }
        .formStyle(.grouped)
    }

    private var commandLineSection: some View {
        Section("コマンドライン") {
            if let executable = Bundle.main.url(forAuxiliaryExecutable: "mktown-open"),
               FileManager.default.isExecutableFile(atPath: executable.path) {
                Button("インストールコマンドをコピー") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(Self.commandLineInstallationCommand(for: executable), forType: .string)
                }
                Text("コピーしたコマンドをターミナルで実行すると、~/.local/bin にシンボリックリンクを作成します。新しいターミナルでも使うには、末尾の export 行を ~/.zshrc などのシェル設定に追加してください。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("このビルドには mktown-open が含まれていません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func commandLineInstallationCommand(for executable: URL) -> String {
        // Close and reopen the shell's single-quoted string at each apostrophe in the path.
        let quotedPath = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return """
        mkdir -p "$HOME/.local/bin" && ln -s \(quotedPath) "$HOME/.local/bin/mktown-open" &&
        export PATH="$HOME/.local/bin:$PATH"
        """
    }

    private var editorPane: some View {
        Form {
            Section("文字") {
                fontControls
                Stepper(value: binding(\.fontSize), in: 10...32, step: 1) {
                    Text("文字サイズ: \(Int(settingsStore.app.fontSize)) pt")
                }
                Stepper(value: binding(\.lineSpacing), in: 0...12, step: 1) {
                    Text("行間: \(Int(settingsStore.app.lineSpacing)) pt")
                }
                Stepper(value: binding(\.horizontalMargin, default: 18), in: 8...48, step: 2) {
                    Text("左右の余白: \(Int(settingsStore.app.horizontalMargin ?? 18)) pt")
                }
                Stepper(value: binding(\.verticalMargin, default: 18), in: 8...48, step: 2) {
                    Text("上下の余白: \(Int(settingsStore.app.verticalMargin ?? 18)) pt")
                }
            }
            Section("表示") {
                themeControls(for: .editor)
                Text("既定の配色は紺色です。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("行番号を表示", isOn: binding(\.showsLineNumbers, default: true))
                Toggle("行を折り返す", isOn: binding(\.wrapsLines))
                wrappedLineIndentControls
                Toggle("不可視文字を表示", isOn: binding(\.showsInvisibleCharacters, default: false))
                Toggle("インデントガイドを表示", isOn: binding(\.showsIndentGuides, default: false))
                Toggle("ミニマップを表示", isOn: binding(\.showsMinimap, default: false))
                Toggle("編集中以外のMarkdown記号を控えめに表示", isOn: binding(\.usesInlineLivePresentation, default: false))
                pageGuideControls
                Toggle("タイプライターモード", isOn: binding(\.usesTypewriterMode, default: false))
                scrollPastEndControls
            }
            Section("強調表示") {
                Toggle("現在行を強調", isOn: binding(\.highlightOptions.currentLine))
                Toggle("対応する括弧を強調", isOn: binding(\.highlightOptions.matchingBrackets))
                Toggle("選択した単語の出現箇所を強調", isOn: binding(\.highlightOptions.selectedWord))
                Stepper(value: binding(\.highlightOptions.wordDelay), in: EditorHighlightSettings.wordDelayRange, step: 0.05) {
                    let milliseconds = Int((settingsStore.app.highlightOptions.wordDelay * 1_000).rounded())
                    Text("単語を強調するまでの待ち時間: \(milliseconds) ミリ秒")
                }
                .disabled(!settingsStore.app.highlightOptions.selectedWord)
            }
            Section("字下げと表") {
                Picker("字下げに使う文字", selection: binding(\.indentationStyle, default: .spaces)) {
                    ForEach(EditorIndentationStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                Toggle("書類の字下げを自動検出", isOn: binding(\.detectsIndentation, default: false))
                Stepper(value: binding(\.tabWidth, default: 4), in: 2...8) {
                    Text("タブ幅: \(settingsStore.app.tabWidth ?? 4) 文字")
                }
                Stepper(value: binding(\.listIndentWidth, default: 2), in: 2...8) {
                    Text("リストの字下げ: \(settingsStore.app.listIndentWidth ?? 2) 文字")
                }
                Stepper(value: binding(\.codeIndentWidth, default: 4), in: 2...8) {
                    Text("コードの字下げ: \(settingsStore.app.codeIndentWidth ?? 4) 文字")
                }
                Toggle("表の最後でTabを押したら行を追加", isOn: binding(\.tableAddsRowOnTab, default: true))
            }
            Section("行末の空白") {
                Toggle("保存時に行末の空白を削除", isOn: binding(\.trimsTrailingWhitespaceOnSave, default: false))
                Toggle("空白だけの行も対象にする", isOn: binding(\.trimsWhitespaceOnlyLines, default: false))
                Text("Markdownの改行とコードブロック内の空白は保持します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("字種とUnicodeの変換") {
                Toggle("英数字の全角・半角を変換", isOn: binding(\.textTransformationOptions.convertsAlphanumerics))
                Toggle("記号の全角・半角を変換", isOn: binding(\.textTransformationOptions.convertsSymbols))
                Toggle("カタカナの全角・半角を変換", isOn: binding(\.textTransformationOptions.convertsKana))
                Toggle("コードとURLを変換対象から除外", isOn: binding(\.textTransformationOptions.preservesCodeAndURLs))
            }
        }
        .formStyle(.grouped)
    }

    private var wrappedLineIndentControls: some View {
        Group {
            Toggle("折り返し行を字下げ", isOn: binding(\.indentsWrappedLines, default: false))
            editorLayoutNumber("折り返し行の追加字下げ（桁）",
                               value: binding(\.wrappedLineIndent, default: EditorLayoutOptions.defaultWrappedLineIndent),
                               in: EditorLayoutOptions.wrappedLineIndentRange)
                .disabled(settingsStore.app.indentsWrappedLines != true)
        }
    }

    private var pageGuideControls: some View {
        Group {
            Toggle("ページガイドを表示", isOn: binding(\.showsPageGuide, default: false))
            editorLayoutNumber("ページガイドの位置（桁）",
                               value: binding(\.pageGuideColumn, default: EditorLayoutOptions.defaultPageGuideColumn),
                               in: EditorLayoutOptions.pageGuideColumnRange)
                .disabled(settingsStore.app.showsPageGuide != true)
        }
    }

    private var scrollPastEndControls: some View {
        Group {
            Toggle("文末より先へスクロール", isOn: binding(\.scrollsPastEnd, default: false))
            editorLayoutNumber("文末の余白（画面の高さに対する%）",
                               value: binding(\.scrollPastEndPercentage,
                                              default: EditorLayoutOptions.defaultScrollPastEndPercentage),
                               in: EditorLayoutOptions.scrollPastEndPercentageRange)
                .disabled(settingsStore.app.scrollsPastEnd != true)
        }
    }

    private func editorLayoutNumber(_ title: LocalizedStringKey, value: Binding<Int>,
                                    in range: ClosedRange<Int>) -> some View {
        LabeledContent(title) {
            HStack {
                TextField(title, value: value, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Stepper(title, value: value, in: range)
                    .labelsHidden()
            }
        }
    }

    private var previewPane: some View {
        Form {
            Section("表示") {
                themeControls(for: .preview)
                Text("「システム」の明るさはmacOSの外観に合わせて変わります。")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(value: binding(\.previewBodyWidth, default: 900), in: 560...1200, step: 40) {
                    Text("本文の最大幅: \(settingsStore.app.previewBodyWidth ?? 900) pt")
                }
            }
            Section("Markdownの解釈") {
                Toggle("本文の改行をそのまま表示", isOn: binding(\.preservesSoftLineBreaksInPreview, default: false))
                Text("オンにすると、段落内の改行1つもプレビューで改行します。オフにすると空白として表示します。原文と書き出しには影響しません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("フロントマター") {
                Toggle("プレビューにフロントマターを表示", isOn: binding(\.showsFrontMatterInPreview, default: false))
                Toggle("Obsidianのプロパティを整形して表示", isOn: binding(\.formatsFrontMatterInPreview, default: false))
                    .disabled(!(settingsStore.app.showsFrontMatterInPreview ?? false))
                Text("先頭のYAMLを項目ごとに小さな文字で表示します。オフにするとYAMLをそのまま表示します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("外部の図描画器") {
                HStack {
                    TextField("Graphviz dot の実行ファイル", text: $graphvizPath)
                    Button("選択…") { chooseDiagramTool(for: .graphviz) }
                }
                Text(graphvizStatus)
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("PlantUML の JAR ファイル", text: $plantUMLPath)
                    Button("選択…") { chooseDiagramTool(for: .plantuml) }
                }
                Text(plantUMLStatus)
                    .font(.caption).foregroundStyle(.secondary)
                Text("使用する描画器だけを指定してください。PlantUMLにはJavaが必要です。図の本文は外部サーバーへ送信しません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var proofingPane: some View {
        Form {
            Section("スペルと文法") {
                Picker("スペルチェックの言語", selection: proofingBinding(\.language)) {
                    ForEach(ProofingLanguage.allCases, id: \.self) { language in
                        Text(language.title).tag(language)
                    }
                }
                Toggle("スペルチェック", isOn: proofingBinding(\.checksSpelling))
                Toggle("自動訂正", isOn: proofingBinding(\.correctsSpelling))
                Toggle("スペルと一緒に文法をチェック", isOn: proofingBinding(\.checksGrammar))
            }
            Section("自動置換") {
                Toggle("スマート引用符", isOn: proofingBinding(\.usesSmartQuotes))
                Toggle("スマートダッシュ", isOn: proofingBinding(\.usesSmartDashes))
                Toggle("テキスト置換", isOn: proofingBinding(\.usesTextReplacement))
                Toggle("スペースを2回押してピリオドを入力", isOn: proofingBinding(\.insertsPeriodOnDoubleSpace))
                Toggle("スマートコピー／ペースト", isOn: proofingBinding(\.usesSmartInsertDelete))
                Text("テキスト置換にはmacOSのユーザ辞書を使います。コード・URL・フロントマター・数式では自動訂正と自動置換を一時停止します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("用語辞書") {
                Toggle("コード内を除外", isOn: terminologyOptionBinding(\.excludesCode))
                Toggle("引用内を除外", isOn: terminologyOptionBinding(\.excludesQuotes))
                ForEach(settingsStore.app.terminologyEntries ?? []) { entry in
                    HStack {
                        TextField("避ける表記", text: terminologyBinding(entry.id, \.prohibited))
                        Text("→")
                        TextField("推奨表記", text: terminologyBinding(entry.id, \.preferred))
                        Button { moveTerminology(entry.id, by: -1) } label: {
                            Image(systemName: "arrow.up")
                        }
                        .accessibilityLabel("優先順を上げる")
                        .disabled(terminologyIndex(entry.id) == 0)
                        Button { moveTerminology(entry.id, by: 1) } label: {
                            Image(systemName: "arrow.down")
                        }
                        .accessibilityLabel("優先順を下げる")
                        .disabled(terminologyIndex(entry.id) >=
                                  (settingsStore.app.terminologyEntries?.count ?? 0) - 1)
                        Button(role: .destructive) { removeTerminology(entry.id) } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("用語を削除")
                    }
                }
                Button("用語を追加") {
                    var settings = settingsStore.app
                    settings.terminologyEntries = (settings.terminologyEntries ?? []) +
                        [TerminologyEntry(prohibited: "", preferred: "")]
                    settingsStore.setAppSettings(settings)
                }
                Text("上の項目を優先して照合します。空欄の項目は照合しません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var statisticsPane: some View {
        Form {
            Section("文字数の数え方") {
                Picker("数える単位", selection: binding(\.statisticsPreferences.count.unit)) {
                    ForEach(DocumentCountUnit.allCases, id: \.self) { unit in
                        Text(unit.title).tag(unit)
                    }
                }
                if settingsStore.app.statisticsPreferences.count.unit == .bytes {
                    Picker("バイト数を数える文字コード", selection: binding(\.statisticsPreferences.count.encoding)) {
                        ForEach(MarkdownTextEncoding.allCases) { encoding in
                            Text(encoding.title).tag(encoding)
                        }
                    }
                }
                Picker("数える前のUnicode正規化", selection: binding(\.statisticsPreferences.count.normalization)) {
                    Text("正規化しない").tag(DocumentCountNormalization.none)
                    ForEach(DocumentCountNormalization.allCases.filter { $0 != .none }, id: \.self) { mode in
                        Text(verbatim: mode.rawValue.uppercased()).tag(mode)
                    }
                }
            }
            Section("空白と改行") {
                Toggle("改行を除外", isOn: binding(\.statisticsPreferences.count.excludeNewlines))
                Toggle("空白を除外", isOn: binding(\.statisticsPreferences.count.excludeWhitespace))
                Toggle("連続する空白を1つとして数える", isOn: binding(\.statisticsPreferences.count.collapseWhitespace))
                    .disabled(settingsStore.app.statisticsPreferences.count.excludeWhitespace)
            }
            Section("Markdown") {
                Toggle("Markdownの記号を除外", isOn: binding(\.statisticsPreferences.count.excludeMarkdownSyntax))
                Toggle("リンク先URLを除外", isOn: binding(\.statisticsPreferences.count.excludeLinkDestinations))
                Toggle("コードブロックを除外", isOn: binding(\.statisticsPreferences.count.excludeCodeBlocks))
                Toggle("フロントマターを除外", isOn: binding(\.statisticsPreferences.count.excludeFrontMatter))
            }
            Section("ステータスバーの表示項目") {
                ForEach(DocumentStatusField.allCases, id: \.self) { field in
                    Toggle(field.title, isOn: statusFieldBinding(field))
                }
                .toggleStyle(.checkbox)
            }
        }
        .formStyle(.grouped)
    }

    private func statusFieldBinding(_ field: DocumentStatusField) -> Binding<Bool> {
        let fields = binding(\.statisticsPreferences.statusFields)
        return Binding(get: { fields.wrappedValue.contains(field) }, set: { visible in
            if visible {
                fields.wrappedValue.insert(field)
            } else {
                fields.wrappedValue.remove(field)
            }
        })
    }

    private var snippetsPane: some View {
        Form {
            Section {
                ForEach(settingsStore.app.snippets ?? []) { snippet in
                    VStack(alignment: .leading) {
                        HStack {
                            TextField("短縮語", text: snippetBinding(snippet.id, \.trigger))
                            Button("削除", role: .destructive) { removeSnippet(snippet.id) }
                        }
                        TextEditor(text: snippetBinding(snippet.id, \.template))
                            .frame(height: 64)
                            .accessibilityLabel("\(snippet.trigger) のテンプレート")
                    }
                }
                Button("スニペットを追加") {
                    var settings = settingsStore.app
                    settings.snippets = (settings.snippets ?? []) +
                        [EditorSnippet(trigger: "", template: "${1:入力}$0")]
                    settingsStore.setAppSettings(settings)
                }
            } footer: {
                Text("${1:文字}、${2:文字}をTabで順に選択し、$0を最後のカーソル位置にします。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var extensionsPane: some View {
        Form {
            Section {
                ForEach(settingsStore.app.extensionPackages ?? []) { package in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(package.name)
                            Text("テーマ \(package.theme == nil ? 0 : 1)・スニペット \(package.snippets.count)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("削除", role: .destructive) { removeExtension(package.id) }
                    }
                }
                Button("JSON拡張を読み込む…") { importExtension() }
            } footer: {
                Text("宣言的なテーマとスニペットのみを読み込みます。コードは実行しません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// エディタのフォント。ほかの設定と同じポップアップボタンで、標準装備・等幅・その他の順に並べる。
    /// フォントパネルを使わない理由は docs/editor-font-selection.md を参照。
    @ViewBuilder
    private var fontControls: some View {
        let selected = settingsStore.app.editorFont
        let options = EditorFontOptions(installed: installedFontFamilies, selected: selected)
        Picker("フォント", selection: binding(\.editorFont)) {
            Section("標準") {
                ForEach(EditorFontChoice.allCases, id: \.self) { choice in
                    Text(choice.title).tag(EditorFont.builtIn(choice))
                }
            }
            if let unlisted = options.unlistedFamily {
                // 保存したフォントが見つからないときも選択中の項目を出し、ポップアップを空欄にしない。
                Group {
                    if options.isMissing {
                        Text("\(unlisted)（見つかりません）")
                    } else {
                        Text(verbatim: selected.title)
                    }
                }
                .tag(EditorFont.family(unlisted))
            }
            if !options.monospaced.isEmpty {
                Section("等幅フォント") {
                    ForEach(options.monospaced, id: \.name) { family in
                        Text(family.displayName).tag(EditorFont.family(family.name))
                    }
                }
            }
            if !options.proportional.isEmpty {
                Section("その他のフォント") {
                    ForEach(options.proportional, id: \.name) { family in
                        Text(family.displayName).tag(EditorFont.family(family.name))
                    }
                }
            }
        }
        .onAppear { reloadInstalledFontFamilies() }
        .onReceive(NotificationCenter.default.publisher(for: NSFont.fontSetChangedNotification)) { _ in
            reloadInstalledFontFamilies()
        }
        if options.isMissing {
            Text("選んだフォントが見つからないため、システム等幅で表示しています。フォントをインストールし直すと元に戻ります。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Text(verbatim: EditorFontOptions.sampleText)
            .font(Font(selected.font(size: 13) as CTFont))
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("フォントの見本"))
            .accessibilityValue(Text(verbatim: selected.title))
    }

    private func reloadInstalledFontFamilies() {
        let families = EditorFontFamily.installed()
        if families != installedFontFamilies { installedFontFamilies = families }
    }

    /// 配色の選択。外観に合わせて切り替えるときはライト用とダーク用の2つ、切り替えないときは1つを出す。
    @ViewBuilder
    private func themeControls(for target: ThemeTarget) -> some View {
        Toggle("macOSの外観に合わせて配色を切り替える", isOn: binding(target.followsAppearanceKeyPath, default: false))
        if settingsStore.app.followsAppearance(for: target) {
            Picker("ライト外観の配色", selection: themeBinding(for: target, slot: .light)) {
                PreviewThemeOptions(target: target, settings: settingsStore.app)
            }
            Picker("ダーク外観の配色", selection: themeBinding(for: target, slot: .dark)) {
                PreviewThemeOptions(target: target, settings: settingsStore.app)
            }
        } else {
            Picker("配色", selection: themeBinding(for: target, slot: .fixed)) {
                PreviewThemeOptions(target: target, settings: settingsStore.app)
            }
        }
        Button("カスタムテーマを読み込む…") { importExtension(selectingThemeFor: target) }
        Button("配色を編集…") {
            themeLibraryTarget = target
            selectedPane = .themes
        }
    }

    private func themeBinding(for target: ThemeTarget, slot: ThemeSlot) -> Binding<ThemeLibraryID> {
        Binding(
            get: { settingsStore.app.themeChoice(for: target, slot: slot) },
            set: { id in
                var settings = settingsStore.app
                settings.selectTheme(id, for: target, slot: slot)
                settingsStore.setAppSettings(settings)
            }
        )
    }

    /// `target` を指定すると、読み込んだ拡張のテーマをそのままその配色（プレビューか編集画面）に選ぶ。
    /// 外観に合わせて切り替えている場合は、読み込んだときの外観の側に選ぶ。
    private func importExtension(selectingThemeFor target: ThemeTarget? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.beginAttached { response in
            guard response == .OK, let url = panel.url else { return }
            loadExtension(from: url, selectingThemeFor: target)
        }
    }

    private func loadExtension(from url: URL, selectingThemeFor target: ThemeTarget? = nil) {
        do {
            var settings = settingsStore.app
            let package = try DeclarativeExtension.load(from: url)
            if let target, package.theme != nil {
                try settings.importTheme(package, selecting: target, appearance: settingsStore.appearance)
            } else {
                settings.installExtension(package)
            }
            settingsStore.setAppSettings(settings)
        } catch { extensionError = error.localizedDescription }
    }

    private func removeExtension(_ id: String) {
        var settings = settingsStore.app
        settings.removeExtension(id)
        settingsStore.setAppSettings(settings)
    }

    private func chooseDiagramTool(for kind: ExternalDiagramKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginAttached { response in
            guard response == .OK, let path = panel.url?.path else { return }
            if kind == .graphviz { graphvizPath = path }
            else { plantUMLPath = path }
        }
    }

    private var graphvizStatus: String {
        if graphvizPath.isEmpty { return String(localized: "未設定") }
        return FileManager.default.isExecutableFile(atPath: graphvizPath)
            ? String(localized: "利用可能") : String(localized: "実行ファイルが見つかりません。")
    }

    private var plantUMLStatus: String {
        if plantUMLPath.isEmpty { return String(localized: "未設定") }
        return FileManager.default.fileExists(atPath: plantUMLPath)
            ? String(localized: "選択済み") : String(localized: "JARファイルが見つかりません。")
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AppEditorSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settingsStore.app[keyPath: keyPath] },
            set: { value in
                var settings = settingsStore.app
                settings[keyPath: keyPath] = value
                settingsStore.setAppSettings(settings)
            }
        )
    }

    private func binding<Value>(
        _ keyPath: WritableKeyPath<AppEditorSettings, Value?>,
        default defaultValue: Value
    ) -> Binding<Value> {
        Binding(
            get: { settingsStore.app[keyPath: keyPath] ?? defaultValue },
            set: { value in
                var settings = settingsStore.app
                settings[keyPath: keyPath] = value
                settingsStore.setAppSettings(settings)
            }
        )
    }

    private func proofingBinding<Value>(_ keyPath: WritableKeyPath<EditorProofingSettings, Value>) -> Binding<Value> {
        Binding(get: { settingsStore.proofing[keyPath: keyPath] },
                set: { settingsStore.proofing[keyPath: keyPath] = $0 })
    }

    private func terminologyOptionBinding(_ keyPath: WritableKeyPath<TerminologyOptions, Bool>) -> Binding<Bool> {
        Binding(get: { (settingsStore.app.terminologyOptions ?? TerminologyOptions())[keyPath: keyPath] },
                set: { value in
                    var settings = settingsStore.app
                    var options = settings.terminologyOptions ?? TerminologyOptions()
                    options[keyPath: keyPath] = value
                    settings.terminologyOptions = options
                    settingsStore.setAppSettings(settings)
                })
    }

    private func terminologyBinding(_ id: UUID,
                                    _ keyPath: WritableKeyPath<TerminologyEntry, String>) -> Binding<String> {
        Binding(get: {
            (settingsStore.app.terminologyEntries ?? []).first(where: { $0.id == id })?[keyPath: keyPath] ?? ""
        }, set: { value in
            var settings = settingsStore.app
            guard let index = settings.terminologyEntries?.firstIndex(where: { $0.id == id }) else { return }
            settings.terminologyEntries?[index][keyPath: keyPath] = value
            settingsStore.setAppSettings(settings)
        })
    }

    private func terminologyIndex(_ id: UUID) -> Int {
        settingsStore.app.terminologyEntries?.firstIndex(where: { $0.id == id }) ?? 0
    }

    private func moveTerminology(_ id: UUID, by offset: Int) {
        var settings = settingsStore.app
        guard let index = settings.terminologyEntries?.firstIndex(where: { $0.id == id }),
              let count = settings.terminologyEntries?.count,
              (0..<count).contains(index + offset) else { return }
        settings.terminologyEntries?.swapAt(index, index + offset)
        settingsStore.setAppSettings(settings)
    }

    private func removeTerminology(_ id: UUID) {
        var settings = settingsStore.app
        settings.terminologyEntries?.removeAll { $0.id == id }
        settingsStore.setAppSettings(settings)
    }

    private func snippetBinding(_ id: UUID, _ keyPath: WritableKeyPath<EditorSnippet, String>) -> Binding<String> {
        Binding(get: {
            (settingsStore.app.snippets ?? []).first(where: { $0.id == id })?[keyPath: keyPath] ?? ""
        }, set: { value in
            var settings = settingsStore.app
            guard let index = settings.snippets?.firstIndex(where: { $0.id == id }) else { return }
            settings.snippets?[index][keyPath: keyPath] = value
            settingsStore.setAppSettings(settings)
        })
    }

    private func removeSnippet(_ id: UUID) {
        var settings = settingsStore.app
        settings.snippets?.removeAll { $0.id == id }
        settingsStore.setAppSettings(settings)
    }
}

struct FolderEditorSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var settingsStore: EditorSettingsStore
    let folderURL: URL

    private var folder: FolderEditorSettings { settingsStore.folderSettings(for: folderURL) }

    var body: some View {
        Form {
            Text(folderURL.path).font(.caption).textSelection(.enabled)
            Text("フォルダの設定はアプリ設定より優先されます。未指定の項目は親フォルダ、次にアプリ設定を使います。")
                .font(.caption).foregroundStyle(.secondary)
            widthRow(String(localized: "タブ幅"), keyPath: \.tabWidth,
                     inherited: settingsStore.textStyle(for: folderURL.appendingPathComponent("sample.md")).tabWidth)
            widthRow(String(localized: "リストの字下げ"), keyPath: \.listIndentWidth,
                     inherited: settingsStore.layoutOptions(for: folderURL.appendingPathComponent("sample.md")).listIndentWidth)
            widthRow(String(localized: "コードの字下げ"), keyPath: \.codeIndentWidth,
                     inherited: settingsStore.layoutOptions(for: folderURL.appendingPathComponent("sample.md")).codeIndentWidth)
            Picker("字下げに使う文字", selection: optionalBinding(\.indentationStyle)) {
                Text("継承").tag(nil as EditorIndentationStyle?)
                ForEach(EditorIndentationStyle.allCases, id: \.self) { style in
                    Text(style.title).tag(Optional(style))
                }
            }
            booleanRow("書類の字下げを自動検出", keyPath: \.detectsIndentation)
            booleanRow("保存時に行末の空白を削除", keyPath: \.trimsTrailingWhitespaceOnSave)
            booleanRow("空白だけの行も対象にする", keyPath: \.trimsWhitespaceOnlyLines)
            Picker("添付ファイルの保存先", selection: optionalBinding(\.attachmentDirectory)) {
                Text("継承").tag(nil as AttachmentDirectory?)
                ForEach(AttachmentDirectory.allCases, id: \.self) { directory in
                    Text(directory.title).tag(Optional(directory))
                }
            }
            Picker("Markdown構文", selection: optionalBinding(\.markdownDialect)) {
                Text("継承").tag(nil as MarkdownDialect?)
                ForEach(MarkdownDialect.allCases, id: \.self) { dialect in
                    Text(dialect.title).tag(Optional(dialect))
                }
            }
            Text("現在の文書に適用: 保存先 \(settingsStore.attachmentDirectory(for: folderURL.appendingPathComponent("sample.md")).title)、構文 \(settingsStore.markdownDialect(for: folderURL.appendingPathComponent("sample.md")).title)")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .formStyle(.grouped)
        .frame(width: 500)
    }

    private func booleanRow(_ title: LocalizedStringKey,
                            keyPath: WritableKeyPath<FolderEditorSettings, Bool?>) -> some View {
        Picker(title, selection: optionalBinding(keyPath)) {
            Text("継承").tag(nil as Bool?)
            Text("オン").tag(Optional(true))
            Text("オフ").tag(Optional(false))
        }
    }

    private func widthRow(_ title: String,
                          keyPath: WritableKeyPath<FolderEditorSettings, Int?>,
                          inherited: Int) -> some View {
        HStack {
            Stepper(value: Binding(
                get: { folder[keyPath: keyPath] ?? inherited },
                set: { value in update { $0[keyPath: keyPath] = value } }
            ), in: 2...8) {
                Text("\(title): \(folder[keyPath: keyPath] ?? inherited) 文字")
            }
            Button("継承") { update { $0[keyPath: keyPath] = nil } }
                .disabled(folder[keyPath: keyPath] == nil)
        }
    }

    private func optionalBinding<Value>(
        _ keyPath: WritableKeyPath<FolderEditorSettings, Value?>
    ) -> Binding<Value?> {
        Binding(get: { folder[keyPath: keyPath] },
                set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private func update(_ change: (inout FolderEditorSettings) -> Void) {
        var value = folder
        change(&value)
        settingsStore.setFolderSettings(value, for: folderURL)
    }
}

struct SnippetPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let snippets: [EditorSnippet]
    let onSelect: (EditorSnippet) -> Void
    @State private var selectedID: UUID?
    @State private var didSubmit = false

    private func insert(_ snippet: EditorSnippet) {
        // The sheet closes asynchronously, so a second click could arrive before it is gone.
        guard !didSubmit else { return }
        didSubmit = true
        onSelect(snippet)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("スニペットを挿入").font(.headline)
            let available = snippets.filter { !$0.template.isEmpty }
            List(available, selection: Binding(
                get: { ListKeyboardSelection.resolved(selectedID, in: available.map(\.id)) },
                set: { selectedID = $0 })) { snippet in
                VStack(alignment: .leading) {
                    Text(snippet.trigger.isEmpty ? "定型文" : snippet.trigger)
                    Text(snippet.template).lineLimit(2).font(.caption)
                        .foregroundStyle(.secondary)
                }
                .activatesOnClick { insert(snippet) }
            }
            .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                guard ListKeyboardSelection.isKeyboardActivation else { return }
                if let snippet = available.first(where: { ids.contains($0.id) }) { insert(snippet) }
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("挿入") {
                    let id = ListKeyboardSelection.resolved(selectedID, in: available.map(\.id))
                    if let snippet = available.first(where: { $0.id == id }) { insert(snippet) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(available.isEmpty)
            }
        }
        .padding()
        .frame(width: 420, height: 320)
    }
}

struct CommandPaletteMatchesKey: PreferenceKey {
    static var defaultValue: [EditorCommand] { [] }
    static func reduce(value: inout [EditorCommand], nextValue: () -> [EditorCommand]) { value = nextValue() }
}

struct CommandPaletteView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settingsStore: EditorSettingsStore
    @ObservedObject var model: MarkdownEditorModel
    var deferSheetCommand: ((EditorCommand) -> Void)? = nil
    @State private var query = ""
    @State private var selectedCommand: EditorCommand?
    @State private var didSubmit = false

    private var matches: [EditorCommand] {
        EditorCommand.paletteMatches(query, in: model,
            shortcutLabel: { settingsStore.shortcut(for: $0)?.label })
    }

    var body: some View {
        let matches = matches
        let selection = Binding(get: { ListKeyboardSelection.resolved(selectedCommand, in: matches) },
                                set: { selectedCommand = $0 })
        VStack(spacing: 10) {
            TextField("コマンド名またはショートカット", text: $query)
                .textFieldStyle(.roundedBorder)
                .movesListSelection(selection, in: matches)
                .onSubmit { if let command = selection.wrappedValue { execute(command) } }
            List(matches, id: \.self, selection: selection) { command in
                HStack {
                    Label(command.title, systemImage: command.symbolName)
                    Spacer()
                    if let shortcut = settingsStore.shortcut(for: command)?.label {
                        Text(shortcut).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .activatesOnClick { execute(command) }
            }
            .contextMenu(forSelectionType: EditorCommand.self) { _ in } primaryAction: { commands in
                guard ListKeyboardSelection.isKeyboardActivation else { return }
                if let command = commands.first { execute(command) }
            }
            if matches.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 500, height: 420)
        .preference(key: CommandPaletteMatchesKey.self, value: matches)
    }

    private func execute(_ command: EditorCommand) {
        guard !didSubmit else { return }
        didSubmit = true
        let opensSheet = command == .inspectUnicode || command == .insertUnicode || command == .sortLinesWithOptions
        if opensSheet { deferSheetCommand?(command) }
        dismiss()
        model.showingCommandPalette = false
        if !opensSheet || deferSheetCommand == nil { command.perform(on: model) }
    }
}
