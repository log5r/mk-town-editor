import AppKit
import SwiftUI

/// 編集画面の配色。プレビューと同じ `PreviewTheme`（紺色・紙色・標準装備・カスタム）から作る。
///
/// 編集画面だけにある要素（Markdownの記号、選択範囲、カーソル、行番号）の色は共通の色から導く。
/// カスタムテーマでは強調表示の色も指定できる。
/// 対応は docs/preview-themes.md の「編集画面の配色」を参照。
struct EditorThemePalette: Equatable {
    /// 設定が未保存のときの編集画面の配色。
    static let defaultTheme: PreviewTheme = .navy
    /// 文字色に求める背景とのコントラスト比（WCAG AA）。テーマの色が届かなければ明度を補正する。
    static let minimumContrast = DeclarativeExtension.Theme.minimumContrast
    /// 選択範囲の背景に混ぜるリンク色の割合。
    static let selectionTint: CGFloat = 0.3

    let theme: PreviewTheme
    let background: NSColor
    let text: NSColor
    let selection: NSColor
    /// 選択中の文字の色。本文の色が選択範囲の背景に対して読みにくいテーマでは、明度を補正した色になる。
    let selectedText: NSColor
    let insertionPoint: NSColor
    let lineNumber: NSColor
    let currentLineHighlight: NSColor
    let matchingBracketBackground: NSColor
    let matchingBracketOutline: NSColor
    let selectedWordHighlight: NSColor
    /// テーマの背景の明るさに合わせた外観。
    let appearanceName: NSAppearance.Name
    let heading: NSColor
    let code: NSColor
    let link: NSColor
    let marker: NSColor
    let quoteMarker: NSColor
    let listMarker: NSColor
    let taskMarker: NSColor
    let tableMarker: NSColor
    private let tokens: [CodeSyntaxToken: NSColor]

    /// 色はテーマから決まるため、テーマが同じなら同じ配色とみなす。
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.theme == rhs.theme }

    /// 「紺色」の配色。テーマを選ばない編集画面（テストの既定など）もこれを使う。
    @MainActor static let navy = EditorThemePalette(colors: .navy)!

    /// `theme` が色を定めていなければ「紺色」の配色にする。「システム」は「紺色」として扱う。
    @MainActor
    init(theme: PreviewTheme) {
        self = Self(colors: theme.editorColors) ?? .navy
    }

    /// `colors` の色で配色を作る。`colors` は配色の同一性の判定にも使う。
    @MainActor
    private init?(colors: PreviewTheme) {
        guard let background = colors.editorBackground, let body = colors.bodyColor,
              let headingColor = colors.headingColor, let linkColor = colors.linkColor,
              let codeColor = colors.codeColor else { return nil }
        func readable(_ color: NSColor) -> NSColor { Self.readable(color, on: background) }
        let custom = colors.definition?.editorColors
        let usesExactColors = colors.definition?.allowsLowContrast == true
        func foreground(_ keyPath: KeyPath<DeclarativeExtension.Theme.EditorColors, String?>,
                        fallback: @autoclosure () -> NSColor) -> NSColor {
            guard let color = custom?.color(keyPath) else { return readable(fallback()) }
            return usesExactColors ? color : readable(color)
        }
        let syntax = Dictionary(uniqueKeysWithValues: CodeSyntaxToken.allCases.map { token in
            (token, CodeSyntaxPalette.color(for: token, theme: colors))
        })
        theme = colors
        self.background = background
        let text = foreground(\.body, fallback: body)
        self.text = text
        // 見出しの色が本文と同じテーマ（GitHub風、Tomorrow、Tomorrow Night）は、見出しをリンク色で区別する。
        let heading = foreground(\.heading, fallback: Self.distinct(headingColor, from: body) ?? linkColor)
        self.heading = heading
        let link = foreground(\.link, fallback: linkColor)
        self.link = link
        // コードの色が本文と同じテーマは、文字列の字句の色でコードを区別する。
        code = foreground(\.code, fallback: Self.distinct(codeColor, from: body) ?? syntax[.string].flatMap { $0 } ?? codeColor)
        // 記号は控えめに見せるため、コメントの色を使う。字句の色がないテーマは本文の色にする。
        let comment = syntax[.comment].flatMap { $0 } ?? body
        marker = foreground(\.marker, fallback: comment)
        lineNumber = foreground(\.lineNumber, fallback: comment)
        quoteMarker = foreground(\.quoteMarker, fallback: syntax[.attribute].flatMap { $0 } ?? comment)
        listMarker = foreground(\.listMarker, fallback: syntax[.keyword].flatMap { $0 } ?? comment)
        taskMarker = foreground(\.taskMarker, fallback: syntax[.inserted].flatMap { $0 } ?? comment)
        tableMarker = foreground(\.tableMarker, fallback: syntax[.type].flatMap { $0 } ?? comment)
        // プレビューと同じく、テーマが定めていない字句はコードの色にする。
        tokens = Dictionary(uniqueKeysWithValues: syntax.map { token, preview in
            let explicit = custom?.syntaxColor(for: token)
            let color = explicit ?? preview ?? codeColor
            return (token, usesExactColors && explicit != nil ? color : readable(color))
        })
        let selection = custom?.color(\.selection)
            ?? Self.blend(custom?.color(\.link) ?? linkColor, over: background, fraction: Self.selectionTint)
        self.selection = selection
        // 本文の色は背景に対して検査済みでも、リンク色を混ぜた選択範囲の背景では足りない場合がある。
        let selectionText = custom?.color(\.selectedText)
        selectedText = usesExactColors && selectionText != nil
            ? selectionText ?? text : Self.readable(selectionText ?? text, on: selection)
        let highlights = colors.definition?.editorHighlights
        let foregrounds = [text, heading, code, link, marker, quoteMarker, listMarker, taskMarker, tableMarker]
            + Array(tokens.values)
        currentLineHighlight = highlights?.color(\.currentLine)
            ?? Self.highlightFill(text, over: background, fraction: 0.13, foregrounds: foregrounds)
        matchingBracketBackground = highlights?.color(\.matchingBracketBackground)
            ?? Self.highlightFill(heading, over: background, fraction: 0.18, foregrounds: foregrounds)
        let bracketOutline = highlights?.color(\.matchingBracketOutline)
        matchingBracketOutline = usesExactColors && bracketOutline != nil
            ? bracketOutline ?? link : Self.readable(bracketOutline ?? link, on: matchingBracketBackground)
        selectedWordHighlight = highlights?.color(\.selectedWord)
            ?? Self.highlightFill(link, over: background, fraction: 0.24, foregrounds: foregrounds)
        insertionPoint = foreground(\.insertionPoint, fallback: text)
        appearanceName = colors.editorColorScheme == .dark ? .darkAqua : .aqua
    }

    func color(for role: MarkdownSyntaxSpan.Role) -> NSColor {
        switch role {
        case .heading: heading
        case .code: code
        case .link: link
        case .marker: marker
        case .quoteMarker: quoteMarker
        case .listMarker: listMarker
        case .taskMarker: taskMarker
        case .tableMarker: tableMarker
        case .codeToken(let token): tokens[token] ?? code
        }
    }

    /// 選択中の文字の属性。選択範囲では字句の色をやめて本文の色にし、選択色とのコントラストを保つ。
    var selectedTextAttributes: [NSAttributedString.Key: Any] {
        [.backgroundColor: selection, .foregroundColor: selectedText]
    }

    /// 背景・文字・選択範囲・カーソル・行番号を反映する。字句の色は `MarkdownSyntaxHighlighter.apply` が当てる。
    /// システムの色（プレースホルダー、不可視文字、スクロールバー、検索の強調）は、外観を合わせて背景になじませる。
    @MainActor
    func apply(to textView: NSTextView, in scrollView: NSScrollView) {
        let appearance = NSAppearance(named: appearanceName)
        if scrollView.appearance?.name != appearance?.name { scrollView.appearance = appearance }
        scrollView.backgroundColor = background
        textView.backgroundColor = background
        // 文字色の変更は文字列全体の属性を書き換えるため、変わるときだけ行う。
        if textView.textColor != text { textView.textColor = text }
        textView.insertionPointColor = insertionPoint
        textView.selectedTextAttributes = selectedTextAttributes
        (scrollView.verticalRulerView as? MarkdownLineNumberRulerView)?.palette = self
    }

    /// `color` が `other` と同じ色なら `nil` を返す。
    private static func distinct(_ color: NSColor, from other: NSColor) -> NSColor? {
        guard let first = color.usingColorSpace(.sRGB), let second = other.usingColorSpace(.sRGB) else { return color }
        let same = abs(first.redComponent - second.redComponent) < 0.002 &&
            abs(first.greenComponent - second.greenComponent) < 0.002 &&
            abs(first.blueComponent - second.blueComponent) < 0.002
        return same ? nil : color
    }

    static func blend(_ color: NSColor, over background: NSColor, fraction: CGFloat) -> NSColor {
        guard let top = color.usingColorSpace(.sRGB), let base = background.usingColorSpace(.sRGB) else {
            return color
        }
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { b + (a - b) * fraction }
        return NSColor(srgbRed: mix(top.redComponent, base.redComponent),
                       green: mix(top.greenComponent, base.greenComponent),
                       blue: mix(top.blueComponent, base.blueComponent), alpha: 1)
    }

    @MainActor
    private static func highlightFill(_ tint: NSColor, over background: NSColor, fraction: CGFloat,
                                      foregrounds: [NSColor]) -> NSColor {
        func isReadable(on fill: NSColor) -> Bool {
            foregrounds.allSatisfy { PreviewTypography.contrastRatio($0, fill) >= minimumContrast }
        }
        let initial = blend(tint, over: background, fraction: fraction)
        if isReadable(on: initial) { return initial }

        // 字句の色とのコントラストが足りなければ、背景が暗い配色では暗く、明るい配色では明るくする。
        // 色みを残しつつ、元の背景からも区別できる候補を探す。
        let neutral: NSColor = PreviewTypography.contrastRatio(.black, background) <
            PreviewTypography.contrastRatio(.white, background) ? .black : .white
        let separation = min(PreviewTypography.contrastRatio(initial, background), 1.3)
        for step in 1...19 {
            let candidate = blend(neutral, over: initial, fraction: CGFloat(step) / 20)
            if PreviewTypography.contrastRatio(candidate, background) >= separation,
               isReadable(on: candidate) { return candidate }
        }

        // 白地など、背景と同じ方向に十分離せない配色では、読める範囲で元の色を薄くする。
        for step in (1...19).reversed() {
            let candidate = blend(initial, over: background, fraction: CGFloat(step) / 20)
            if isReadable(on: candidate) { return candidate }
        }
        return background
    }

    /// 背景とのコントラストが基準に届かない色を、色相を保ったまま白（暗い背景）か黒（明るい背景）へ寄せる。
    /// プレビュー用のテーマはコードの字句をコード背景に対して検査するため、編集画面の背景では足りない場合がある。
    @MainActor
    static func readable(_ color: NSColor, on background: NSColor) -> NSColor {
        guard PreviewTypography.contrastRatio(color, background) < minimumContrast else { return color }
        let target: NSColor = PreviewTypography.contrastRatio(.white, background) >=
            PreviewTypography.contrastRatio(.black, background) ? .white : .black
        for step in 1...20 {
            let candidate = blend(target, over: color, fraction: CGFloat(step) / 20)
            if PreviewTypography.contrastRatio(candidate, background) >= minimumContrast { return candidate }
        }
        return target
    }
}

/// 編集画面の隣に置くSwiftUIの要素（ミニマップ）を、編集画面の配色の明暗と背景に合わせる。
/// 本文の再描画のたびに作られるため、配色全体（`EditorThemePalette`）は求めず、背景だけを使う。
struct EditorThemeSurface: ViewModifier {
    let theme: PreviewTheme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, theme.editorColorScheme ?? colorScheme)
            .background(theme.editorBackground.map { Color(nsColor: $0) } ?? Color.clear)
    }
}

extension PreviewTheme {
    /// 編集画面で使う配色。編集画面には「システム」がないため、以前の版で保存した「システム」は
    /// 当時と同じ見た目の「紺色」として扱う。
    var editorColors: PreviewTheme { self == .system ? .navy : self }

    var editorBackground: NSColor? {
        editorColors.definition?.editorColors?.color(\.background) ?? editorColors.background
    }

    var editorColorScheme: ColorScheme? {
        guard let color = editorBackground?.usingColorSpace(.sRGB) else { return nil }
        let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        return luminance < 0.5 ? .dark : .light
    }
}
