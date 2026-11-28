import AppKit
import SwiftUI

extension DeclarativeExtension.Theme {
    enum ColorField: CaseIterable, Identifiable, Hashable {
        typealias Theme = DeclarativeExtension.Theme

        enum Group: CaseIterable, Identifiable {
            case preview, editor, previewSyntax, editorSyntax

            var id: Self { self }
            var isEditor: Bool { self == .editor || self == .editorSyntax }

            var title: String {
                switch self {
                case .preview: String(localized: "プレビューの色")
                case .editor: String(localized: "エディタの色")
                case .previewSyntax: String(localized: "プレビューのコードの字句")
                case .editorSyntax: String(localized: "エディタのコードの字句")
                }
            }
        }

        enum Preview: CaseIterable {
            case background, body, heading, link, code, codeBackground

            var keyPath: WritableKeyPath<Theme, String> {
                switch self {
                case .background: \.background
                case .body: \.body
                case .heading: \.heading
                case .link: \.link
                case .code: \.code
                case .codeBackground: \.codeBackground
                }
            }

            var title: String {
                switch self {
                case .background: String(localized: "背景色")
                case .body: String(localized: "本文の色")
                case .heading: String(localized: "見出しの色")
                case .link: String(localized: "リンクの色")
                case .code: String(localized: "コードの文字色")
                case .codeBackground: String(localized: "コードの背景色")
                }
            }
        }

        enum Editor: CaseIterable {
            case background, body, heading, link, code, selection, selectedText, insertionPoint, lineNumber
            case marker, quoteMarker, listMarker, taskMarker, tableMarker

            var keyPath: WritableKeyPath<EditorColors, String?> {
                switch self {
                case .background: \.background
                case .body: \.body
                case .heading: \.heading
                case .link: \.link
                case .code: \.code
                case .selection: \.selection
                case .selectedText: \.selectedText
                case .insertionPoint: \.insertionPoint
                case .lineNumber: \.lineNumber
                case .marker: \.marker
                case .quoteMarker: \.quoteMarker
                case .listMarker: \.listMarker
                case .taskMarker: \.taskMarker
                case .tableMarker: \.tableMarker
                }
            }

            var paletteKeyPath: KeyPath<EditorThemePalette, NSColor> {
                switch self {
                case .background: \.background
                case .body: \.text
                case .heading: \.heading
                case .link: \.link
                case .code: \.code
                case .selection: \.selection
                case .selectedText: \.selectedText
                case .insertionPoint: \.insertionPoint
                case .lineNumber: \.lineNumber
                case .marker: \.marker
                case .quoteMarker: \.quoteMarker
                case .listMarker: \.listMarker
                case .taskMarker: \.taskMarker
                case .tableMarker: \.tableMarker
                }
            }

            var title: String {
                switch self {
                case .background: Preview.background.title
                case .body: Preview.body.title
                case .heading: Preview.heading.title
                case .link: Preview.link.title
                case .code: Preview.code.title
                case .selection: String(localized: "選択範囲の背景色")
                case .selectedText: String(localized: "選択範囲の文字色")
                case .insertionPoint: String(localized: "カーソルの色")
                case .lineNumber: String(localized: "行番号の色")
                case .marker: String(localized: "Markdownの記号の色")
                case .quoteMarker: String(localized: "引用記号の色")
                case .listMarker: String(localized: "リスト記号の色")
                case .taskMarker: String(localized: "タスク記号の色")
                case .tableMarker: String(localized: "表の記号の色")
                }
            }
        }

        enum Highlight: CaseIterable {
            case currentLine, matchingBracketBackground, matchingBracketOutline, selectedWord

            var keyPath: WritableKeyPath<EditorHighlights, String?> {
                switch self {
                case .currentLine: \.currentLine
                case .matchingBracketBackground: \.matchingBracketBackground
                case .matchingBracketOutline: \.matchingBracketOutline
                case .selectedWord: \.selectedWord
                }
            }

            var paletteKeyPath: KeyPath<EditorThemePalette, NSColor> {
                switch self {
                case .currentLine: \.currentLineHighlight
                case .matchingBracketBackground: \.matchingBracketBackground
                case .matchingBracketOutline: \.matchingBracketOutline
                case .selectedWord: \.selectedWordHighlight
                }
            }

            var title: String {
                switch self {
                case .currentLine: String(localized: "現在行の背景色")
                case .matchingBracketBackground: String(localized: "対応する括弧の背景色")
                case .matchingBracketOutline: String(localized: "対応する括弧の枠の色")
                case .selectedWord: String(localized: "一致する単語の背景色")
                }
            }
        }

        case preview(Preview)
        case editor(Editor)
        case highlight(Highlight)
        case previewSyntax(CodeSyntaxToken)
        case editorSyntax(CodeSyntaxToken)

        static let allCases: [Self] = Preview.allCases.map(Self.preview) + Editor.allCases.map(Self.editor)
            + Highlight.allCases.map(Self.highlight) + CodeSyntaxToken.allCases.map(Self.previewSyntax)
            + CodeSyntaxToken.allCases.map(Self.editorSyntax)

        var id: Self { self }

        var group: Group {
            switch self {
            case .preview: .preview
            case .editor, .highlight: .editor
            case .previewSyntax: .previewSyntax
            case .editorSyntax: .editorSyntax
            }
        }

        var title: String {
            switch self {
            case .preview(let field): field.title
            case .editor(let field): field.title
            case .highlight(let field): field.title
            case .previewSyntax(let token), .editorSyntax(let token):
                switch token {
                case .keyword: String(localized: "キーワード")
                case .type: String(localized: "型")
                case .string: String(localized: "文字列")
                case .comment: String(localized: "コメント")
                case .number: String(localized: "数値")
                case .attribute: String(localized: "属性")
                case .variable: String(localized: "変数")
                case .inserted: String(localized: "追加行")
                case .deleted: String(localized: "削除行")
                }
            }
        }
    }

    static func hexadecimal(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        return "#" + components.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    @MainActor func color(for field: ColorField) -> NSColor {
        switch field {
        case .preview(let color): self.color(color.keyPath) ?? .black
        case .editor(let color): editorColors?.color(color.keyPath)
            ?? EditorThemePalette(theme: .extensionTheme(self))[keyPath: color.paletteKeyPath]
        case .highlight(let color): editorHighlights?.color(color.keyPath)
            ?? EditorThemePalette(theme: .extensionTheme(self))[keyPath: color.paletteKeyPath]
        case .previewSyntax(let token): syntaxColor(for: token) ?? color(for: .preview(.code))
        case .editorSyntax(let token): editorColors?.syntaxColor(for: token)
            ?? EditorThemePalette(theme: .extensionTheme(self)).color(for: .codeToken(token))
        }
    }

    /// 変換できない色は、現在の指定を保つ。
    mutating func setColor(_ color: NSColor, for field: ColorField) {
        guard let hex = Self.hexadecimal(color) else { return }
        switch field {
        case .preview(let field): self[keyPath: field.keyPath] = hex
        case .editor(let field):
            var fields = editorColors ?? EditorColors()
            fields[keyPath: field.keyPath] = hex
            editorColors = fields
        case .highlight(let field):
            var fields = editorHighlights ?? EditorHighlights()
            fields[keyPath: field.keyPath] = hex
            editorHighlights = fields
        case .previewSyntax(let token):
            var tokens = syntax ?? [:]
            tokens[token.rawValue] = hex
            syntax = tokens
        case .editorSyntax(let token):
            var fields = editorColors ?? EditorColors()
            var tokens = fields.syntax ?? [:]
            tokens[token.rawValue] = hex
            fields.syntax = tokens
            editorColors = fields
        }
    }

    /// 複数の文字が載る背景では、最も低いコントラスト比を返す。
    @MainActor func contrastRatio(for field: ColorField) -> Double? {
        let previewForegrounds: [ColorField] = [.preview(.body), .preview(.heading), .preview(.link), .preview(.code)]
        let previewCodeForegrounds = [.preview(.code)] + CodeSyntaxToken.allCases.map(ColorField.previewSyntax)
        let editorForegrounds: [ColorField] = [.editor(.body), .editor(.heading), .editor(.link), .editor(.code),
            .editor(.marker), .editor(.quoteMarker), .editor(.listMarker), .editor(.taskMarker), .editor(.tableMarker)]
            + CodeSyntaxToken.allCases.map(ColorField.editorSyntax)
        let counterparts: [ColorField]
        switch field {
        case .preview(.background): counterparts = previewForegrounds
        case .preview(.codeBackground): counterparts = previewCodeForegrounds
        case .preview(.code): counterparts = [.preview(.background), .preview(.codeBackground)]
        case .preview: counterparts = [.preview(.background)]
        case .previewSyntax: counterparts = [.preview(.codeBackground)]
        case .editor(.background): counterparts = editorForegrounds + [.editor(.lineNumber)]
        case .editor(.selection): counterparts = [.editor(.selectedText)]
        case .editor(.selectedText): counterparts = [.editor(.selection)]
        case .editor(.insertionPoint), .highlight(.matchingBracketOutline): return nil
        case .editor, .editorSyntax: counterparts = [.editor(.background)]
        case .highlight: counterparts = editorForegrounds
        }
        let reference = color(for: field)
        return counterparts.map { PreviewTypography.contrastRatio(reference, color(for: $0)) }.min()
    }
}

extension PreviewTheme {
    /// 現在の描画色をJSONで保存できる形にする。システム配色は指定した外観の色を取り出す。
    @MainActor func editableDefinition(appearance: ColorScheme) -> DeclarativeExtension.Theme {
        typealias Theme = DeclarativeExtension.Theme
        var result = definition ?? Self.previewSnapshot(of: self, appearance: appearance)
        result.name = title

        let palette = EditorThemePalette(theme: self)
        for field in Theme.ColorField.Editor.allCases {
            result.setColor(palette[keyPath: field.paletteKeyPath], for: .editor(field))
        }
        for field in Theme.ColorField.Highlight.allCases {
            result.setColor(palette[keyPath: field.paletteKeyPath], for: .highlight(field))
        }
        for token in CodeSyntaxToken.allCases {
            result.setColor(palette.color(for: .codeToken(token)), for: .editorSyntax(token))
        }
        result.allowsLowContrast = true
        return result
    }

    @MainActor private static func previewSnapshot(of theme: PreviewTheme, appearance: ColorScheme) -> DeclarativeExtension.Theme {
        typealias Theme = DeclarativeExtension.Theme
        var result = PreviewThemePreset.githubLight.theme
        let drawingAppearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        drawingAppearance?.performAsCurrentDrawingAppearance {
            result.setColor(theme.previewBackground ?? .textBackgroundColor, for: .preview(.background))
            result.setColor(theme.bodyColor ?? .textColor, for: .preview(.body))
            result.setColor(theme.headingColor ?? .textColor, for: .preview(.heading))
            result.setColor(theme.linkColor ?? .linkColor, for: .preview(.link))
            result.setColor(theme.codeColor ?? .textColor, for: .preview(.code))
            result.setColor(theme.codeBackground ?? systemPreviewCodeBackground, for: .preview(.codeBackground))
            for token in CodeSyntaxToken.allCases {
                let color = CodeSyntaxPalette.color(for: token, theme: theme) ?? theme.codeColor ?? .textColor
                result.setColor(color, for: .previewSyntax(token))
            }
        }
        return result
    }
}
