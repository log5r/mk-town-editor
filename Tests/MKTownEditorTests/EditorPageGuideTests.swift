import AppKit
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorPageGuideTests: XCTestCase {
    func testEightyColumnsCanContainEightyASCIIOrFortyWideCharacters() {
        let ascii = String(repeating: "0", count: 80) as NSString
        let wide = String(repeating: "日", count: 39) + "Ａ"

        XCTAssertEqual(EditorPageGuide.boundary(after: 80, from: 0, in: ascii, tabWidth: 4),
                       .init(range: NSRange(location: 79, length: 1), fraction: 1))
        XCTAssertEqual(EditorPageGuide.boundary(after: 80, from: 0, in: wide as NSString, tabWidth: 4),
                       .init(range: NSRange(location: 39, length: 1), fraction: 1))
        XCTAssertNil(EditorPageGuide.boundary(after: 81, from: 0, in: wide as NSString, tabWidth: 4))
    }

    func testBoundaryUsesTabStopsAndKeepsCombinedCharactersTogether() {
        let source = "e\u{301}\t𠮷\r\nＡＢ" as NSString

        XCTAssertEqual(EditorPageGuide.boundary(after: 1, from: 0, in: source, tabWidth: 4),
                       .init(range: NSRange(location: 0, length: 2), fraction: 1))
        XCTAssertEqual(EditorPageGuide.boundary(after: 3, from: 0, in: source, tabWidth: 4),
                       .init(range: NSRange(location: 2, length: 1), fraction: 2.0 / 3))
        XCTAssertEqual(EditorPageGuide.boundary(after: 5, from: 0, in: source, tabWidth: 4),
                       .init(range: NSRange(location: 3, length: 2), fraction: 0.5))
        XCTAssertNil(EditorPageGuide.boundary(after: 7, from: 0, in: source, tabWidth: 4))
        XCTAssertEqual(EditorPageGuide.boundary(after: 4, from: 7, in: source, tabWidth: 4),
                       .init(range: NSRange(location: 8, length: 1), fraction: 1))
    }

    func testOnlyVisibleLineWithDifferentGlyphAdvanceGetsTick() throws {
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 1000, height: 250))
        editor.isRichText = false
        let ascii = String(repeating: "0", count: 80)
        let wide = String(repeating: "日", count: 40)
        let source = ascii + "\n" + wide + "\n短い行"
        editor.string = source
        EditorTextStyle(font: .builtIn(.menlo), fontSize: 16).apply(to: editor)
        editor.pageGuideColumn = 80
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        manager.ensureLayout(for: container)
        let lastWideCharacter = NSRange(location: ascii.utf16.count + 1 + wide.utf16.count - 1, length: 1)
        let glyph = manager.glyphRange(forCharacterRange: lastWideCharacter, actualCharacterRange: nil)
        let fragment = manager.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: nil)
        let expectedX = editor.textContainerOrigin.x + manager.boundingRect(forGlyphRange: glyph, in: container).maxX
        let expectedY = editor.textContainerOrigin.y + fragment.maxY

        let ticks = editor.pageGuideTicks(in: editor.bounds)
        XCTAssertEqual(ticks.count, 1)
        let tick = try XCTUnwrap(ticks.first)
        XCTAssertEqual(tick.x, expectedX, accuracy: 0.5)
        XCTAssertEqual(tick.y, expectedY, accuracy: 0.5)
        XCTAssertTrue(editor.pageGuideTicks(in: NSRect(x: 0, y: 0, width: 1000, height: expectedY - fragment.height)).isEmpty)
        XCTAssertEqual(editor.string, source)
    }
}
