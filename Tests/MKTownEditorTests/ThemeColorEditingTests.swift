import AppKit
import XCTest
@testable import MKTownEditor

@MainActor
final class ThemeColorEditingTests: XCTestCase {
    private typealias Theme = DeclarativeExtension.Theme

    func testDuplicatingBuiltInColorsPreservesRenderedEditorPalette() throws {
        for theme in PreviewTheme.allCases {
            let original = EditorThemePalette(theme: theme)
            let snapshot = theme.editableDefinition(appearance: .light)
            let copy = EditorThemePalette(theme: .extensionTheme(snapshot))
            for field in Theme.ColorField.Editor.allCases {
                let keyPath = field.paletteKeyPath
                XCTAssertEqual(Theme.hexadecimal(original[keyPath: keyPath]), Theme.hexadecimal(copy[keyPath: keyPath]),
                               "\(theme.title): \(field)")
            }
            for field in Theme.ColorField.Highlight.allCases {
                let keyPath = field.paletteKeyPath
                XCTAssertEqual(Theme.hexadecimal(original[keyPath: keyPath]), Theme.hexadecimal(copy[keyPath: keyPath]),
                               "\(theme.title): \(field)")
            }
            for token in CodeSyntaxToken.allCases {
                let role = MarkdownSyntaxSpan.Role.codeToken(token)
                XCTAssertEqual(Theme.hexadecimal(original.color(for: role)), Theme.hexadecimal(copy.color(for: role)),
                               "\(theme.title): \(token)")
            }
        }
    }

    func testSystemSnapshotUsesRequestedAppearanceAndPaperKeepsItsColors() throws {
        let light = PreviewTheme.system.editableDefinition(appearance: .light)
        let dark = PreviewTheme.system.editableDefinition(appearance: .dark)
        XCTAssertEqual(light.background, PreviewThemePreset.githubLight.theme.background)
        XCTAssertEqual(dark.background, PreviewThemePreset.githubDark.theme.background)
        XCTAssertEqual(light.syntax?[CodeSyntaxToken.keyword.rawValue], CodeSyntaxPalette.light[.keyword])
        XCTAssertEqual(dark.syntax?[CodeSyntaxToken.keyword.rawValue], CodeSyntaxPalette.dark[.keyword])
        XCTAssertNotEqual(light.body, dark.body)

        let paper = PreviewTheme.paper.editableDefinition(appearance: .dark)
        XCTAssertEqual(paper.background, Theme.hexadecimal(try XCTUnwrap(PreviewTheme.paper.background)))
        XCTAssertEqual(paper.codeBackground, Theme.hexadecimal(try XCTUnwrap(PreviewTheme.paper.codeBackground)))
        XCTAssertEqual(paper.syntax?[CodeSyntaxToken.keyword.rawValue], CodeSyntaxPalette.paper[.keyword])
    }

    func testEditedEditorColorsAreAppliedAndKeepPreviewColorsIndependent() throws {
        var theme = PreviewTheme.paper.editableDefinition(appearance: .light)
        theme.setColor(.black, for: .editor(.background))
        theme.setColor(.black, for: .editor(.body))
        theme.setColor(.red, for: .editor(.insertionPoint))
        theme.setColor(.black, for: .editor(.selection))
        theme.setColor(.white, for: .editor(.selectedText))
        theme.setColor(.green, for: .editor(.lineNumber))
        theme.setColor(.magenta, for: .editor(.marker))
        theme.setColor(.blue, for: .highlight(.currentLine))
        theme.setColor(.purple, for: .editorSyntax(.keyword))
        let selected = PreviewTheme.extensionTheme(theme)
        let palette = EditorThemePalette(theme: selected)
        XCTAssertEqual(palette.background, theme.color(for: .editor(.background)))
        XCTAssertEqual(palette.text, theme.color(for: .editor(.body)))
        XCTAssertEqual(palette.insertionPoint, theme.color(for: .editor(.insertionPoint)))
        XCTAssertEqual(palette.selectedTextAttributes[.foregroundColor] as? NSColor, theme.color(for: .editor(.selectedText)))
        XCTAssertEqual(palette.selectedTextAttributes[.backgroundColor] as? NSColor, theme.color(for: .editor(.selection)))
        XCTAssertEqual(palette.lineNumber, theme.color(for: .editor(.lineNumber)))
        XCTAssertEqual(palette.marker, theme.color(for: .editor(.marker)))
        XCTAssertEqual(palette.currentLineHighlight, theme.color(for: .highlight(.currentLine)))
        XCTAssertEqual(palette.color(for: .codeToken(.keyword)), theme.color(for: .editorSyntax(.keyword)))
        XCTAssertEqual(palette.appearanceName, .darkAqua)
        XCTAssertEqual(selected.colorScheme, .light)
        XCTAssertEqual(theme.contrastRatio(for: .editor(.body)), 1)
        XCTAssertEqual(theme.contrastRatio(for: .editor(.selectedText)), 21)
    }

    func testLegacyBracketOutlineStillReceivesContrastCorrection() {
        var theme = PreviewThemePreset.githubDark.theme
        theme.editorHighlights = .init(matchingBracketBackground: "#000000", matchingBracketOutline: "#000000")
        let legacy = EditorThemePalette(theme: .extensionTheme(theme))
        XCTAssertGreaterThanOrEqual(PreviewTypography.contrastRatio(legacy.matchingBracketOutline,
                                                                   legacy.matchingBracketBackground), 4.5)

        theme.allowsLowContrast = true
        let edited = EditorThemePalette(theme: .extensionTheme(theme))
        XCTAssertEqual(edited.matchingBracketOutline, edited.matchingBracketBackground)
    }

    func testEditedPreviewColorsAreAppliedAndRoundTripAsAnExtension() throws {
        var theme = PreviewTheme.preset(.githubLight).editableDefinition(appearance: .light)
        theme.setColor(.white, for: .preview(.body))
        theme.setColor(.white, for: .preview(.codeBackground))
        theme.setColor(.white, for: .previewSyntax(.keyword))
        let selected = PreviewTheme.extensionTheme(theme)

        let paragraph = PreviewTypography.themed(NSAttributedString(string: "text"), kind: .paragraph, theme: selected)
        XCTAssertEqual(paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       theme.color(for: .preview(.body)))
        XCTAssertEqual(CodeSyntaxPalette.color(for: .keyword, theme: selected), theme.color(for: .previewSyntax(.keyword)))
        XCTAssertEqual(theme.contrastRatio(for: .preview(.body)), 1)
        XCTAssertEqual(theme.contrastRatio(for: .previewSyntax(.keyword)), 1)

        let package = DeclarativeExtension(id: "example.theme", name: theme.name, theme: theme)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(package).write(to: file)
        let loaded = try DeclarativeExtension.load(from: file)
        XCTAssertEqual(loaded, package)

        // 読みやすさの警告を許す場合も、色の形式と字句の種類は検査する。
        theme.editorColors?.syntax?["function"] = "#000000"
        XCTAssertThrowsError(try theme.validate()) {
            XCTAssertEqual($0 as? DeclarativeExtension.ExtensionError, .invalidTheme)
        }
        theme.editorColors?.syntax?.removeValue(forKey: "function")
        theme.editorColors?.selection = "#fff"
        XCTAssertThrowsError(try theme.validate()) {
            XCTAssertEqual($0 as? DeclarativeExtension.ExtensionError, .invalidTheme)
        }
    }
}
