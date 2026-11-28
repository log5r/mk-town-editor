import AppKit
import Foundation

/// A JSON-only extension. Its data is copied into app settings; no code is loaded.
struct DeclarativeExtension: Codable, Equatable, Identifiable {
    struct Theme: Codable, Equatable, Hashable, Sendable {
        struct EditorHighlights: Codable, Hashable, Sendable {
            var currentLine: String?
            var matchingBracketBackground: String?
            var matchingBracketOutline: String?
            var selectedWord: String?

            func color(_ keyPath: KeyPath<Self, String?>) -> NSColor? {
                self[keyPath: keyPath].flatMap(Theme.parse)
            }

            func validate() throws {
                let values = [currentLine, matchingBracketBackground, matchingBracketOutline, selectedWord]
                guard values.compactMap({ $0 }).allSatisfy({ Theme.parse($0) != nil }) else {
                    throw ExtensionError.invalidTheme
                }
            }
        }

        struct EditorColors: Codable, Hashable, Sendable {
            var background: String?
            var body: String?
            var heading: String?
            var code: String?
            var link: String?
            var selection: String?
            var selectedText: String?
            var insertionPoint: String?
            var lineNumber: String?
            var marker: String?
            var quoteMarker: String?
            var listMarker: String?
            var taskMarker: String?
            var tableMarker: String?
            var syntax: [String: String]?

            func color(_ keyPath: KeyPath<Self, String?>) -> NSColor? {
                self[keyPath: keyPath].flatMap(Theme.parse)
            }

            func syntaxColor(for token: CodeSyntaxToken) -> NSColor? {
                syntax?[token.rawValue].flatMap(Theme.parse)
            }

            func validate() throws {
                let values = [background, body, heading, code, link, selection, selectedText,
                              insertionPoint, lineNumber, marker, quoteMarker, listMarker, taskMarker, tableMarker]
                guard values.compactMap({ $0 }).allSatisfy({ Theme.parse($0) != nil }),
                      (syntax ?? [:]).allSatisfy({ CodeSyntaxToken(rawValue: $0.key) != nil && Theme.parse($0.value) != nil })
                else { throw ExtensionError.invalidTheme }
            }
        }

        var name: String
        var background: String
        var body: String
        var heading: String
        var code: String
        var link: String
        var codeBackground: String
        /// コードブロックの字句ごとの色（`CodeSyntaxToken` の名前 → 16進数）。省略した字句は `code` の色で表示する。
        var syntax: [String: String]? = nil
        /// 省略した色はエディタの背景色・文字色・リンク色などから決める。
        var editorHighlights: EditorHighlights? = nil
        /// エディタでだけ使う色。省略すると共通の色から求める。
        var editorColors: EditorColors? = nil
        /// 配色を編集したときは、基準に届かない色も警告を表示したうえで保存できる。
        var allowsLowContrast: Bool? = nil

        /// 本文とコードの文字に求めるコントラスト比（WCAG AA）。
        static let minimumContrast = 4.5

        func syntaxColor(for token: CodeSyntaxToken) -> NSColor? {
            syntax?[token.rawValue].flatMap(Self.parse)
        }

        func color(_ keyPath: KeyPath<Self, String>) -> NSColor? {
            Self.parse(self[keyPath: keyPath])
        }

        static func parse(_ value: String) -> NSColor? {
            let characters = Array(value)
            guard characters.count == 7, characters.first == "#",
                  let red = UInt8(String(characters[1...2]), radix: 16),
                  let green = UInt8(String(characters[3...4]), radix: 16),
                  let blue = UInt8(String(characters[5...6]), radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                           blue: CGFloat(blue) / 255, alpha: 1)
        }

        @MainActor func validate() throws {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  name.count <= 80 else { throw ExtensionError.invalidTheme }
            func checkContrast(_ foreground: NSColor, _ background: NSColor) throws {
                guard allowsLowContrast == true || PreviewTypography.contrastRatio(foreground, background) >= Self.minimumContrast else {
                    throw ExtensionError.lowContrast
                }
            }
            let background = try Self.parse(background).unwrap(or: ExtensionError.invalidTheme)
            for value in [body, heading, code, link] {
                let color = try Self.parse(value).unwrap(or: ExtensionError.invalidTheme)
                try checkContrast(color, background)
            }
            let codeBackground = try Self.parse(codeBackground).unwrap(or: ExtensionError.invalidTheme)
            let codeColor = try Self.parse(code).unwrap(or: ExtensionError.invalidTheme)
            try checkContrast(codeColor, codeBackground)
            for (name, value) in syntax ?? [:] {
                guard CodeSyntaxToken(rawValue: name) != nil,
                      let color = Self.parse(value) else { throw ExtensionError.invalidTheme }
                try checkContrast(color, codeBackground)
            }
            try editorHighlights?.validate()
            try editorColors?.validate()
        }
    }

    struct Snippet: Codable, Equatable, Identifiable {
        var id: UUID
        var trigger: String
        var template: String

        init(id: UUID = UUID(), trigger: String, template: String) {
            self.id = id
            self.trigger = trigger
            self.template = template
        }

        enum CodingKeys: CodingKey { case id, trigger, template }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            trigger = try values.decode(String.self, forKey: .trigger)
            template = try values.decode(String.self, forKey: .template)
        }
    }

    var schemaVersion: Int
    var id: String
    var name: String
    var theme: Theme?
    var snippets: [Snippet]

    init(schemaVersion: Int = 1, id: String, name: String, theme: Theme? = nil, snippets: [Snippet] = []) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.theme = theme
        self.snippets = snippets
    }

    enum CodingKeys: CodingKey { case schemaVersion, id, name, theme, snippets }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        theme = try values.decodeIfPresent(Theme.self, forKey: .theme)
        snippets = try values.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
    }

    enum ExtensionError: LocalizedError {
        case tooLarge, invalidManifest, invalidTheme, lowContrast, invalidSnippet

        var errorDescription: String? {
            switch self {
            case .tooLarge: String(localized: "拡張ファイルは100KB以下にしてください。")
            case .invalidManifest: String(localized: "拡張ファイルの形式を確認してください。")
            case .invalidTheme: String(localized: "テーマの色指定を確認してください。")
            case .lowContrast: String(localized: "テーマの文字色と背景色のコントラストを4.5:1以上にしてください。")
            case .invalidSnippet: String(localized: "スニペットの短縮語と本文を確認してください。")
            }
        }
    }

    @MainActor static func load(from url: URL) throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (values.fileSize ?? 0) <= 100_000 else { throw ExtensionError.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= 100_000 else { throw ExtensionError.tooLarge }
        let package = try JSONDecoder().decode(Self.self, from: data)
        try package.validate()
        return package
    }

    @MainActor func validate() throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard schemaVersion == 1, !id.isEmpty, id.count <= 100,
              id.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 80, theme != nil || !snippets.isEmpty else {
            throw ExtensionError.invalidManifest
        }
        try theme?.validate()
        guard snippets.count <= 100,
              Set(snippets.map(\.trigger)).count == snippets.count,
              snippets.allSatisfy({ !$0.trigger.isEmpty && $0.trigger.count <= 40 &&
                  !$0.trigger.contains(where: \.isWhitespace) &&
                  !$0.template.isEmpty && $0.template.count <= 4_000 &&
                  !$0.template.contains("\0") }) else { throw ExtensionError.invalidSnippet }
    }
}

private extension Optional {
    func unwrap(or error: Error) throws -> Wrapped {
        guard let self else { throw error }
        return self
    }
}
