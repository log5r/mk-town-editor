import XCTest
import UniformTypeIdentifiers
@testable import MKTownEditorMobile

final class MobileDocumentTests: XCTestCase {
    func testBOMlessUTF16IsRejectedBeforeEditing() {
        for data in [Data([0x41, 0, 0x42, 0]), Data([0, 0x41, 0, 0x42]),
                     Data([0x41, 0]), Data([0, 0x41])] {
            XCTAssertThrowsError(try MarkdownDocument(data: data)) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileReadInapplicableStringEncoding)
            }
            XCTAssertThrowsError(try MarkdownDocument.decode(data))
        }
    }

    func testUTF8EditPreservesPresenceOrAbsenceOfBOM() throws {
        for prefix in [Data(), Data([0xEF, 0xBB, 0xBF])] {
            var document = try MarkdownDocument(data: prefix + Data("AB".utf8))
            XCTAssertEqual(document.text, "AB")
            document.text += "C"
            XCTAssertEqual(try document.encodedData(), prefix + Data("ABC".utf8))
        }
    }

    func testExplicitUTF8BOMAllowsEmbeddedNUL() throws {
        let data = Data([0xEF, 0xBB, 0xBF, 0x41, 0, 0x42, 0])
        let document = try MarkdownDocument(data: data)
        XCTAssertEqual(document.text, "A\0B\0")
        XCTAssertEqual(try document.encodedData(), data)
    }

    func testInsertingNULMarksUTF8SoTheSavedDocumentReopens() throws {
        var document = try MarkdownDocument(data: Data("A\r\nB\n".utf8))
        document.text += "\0"
        let saved = try document.encodedData()
        XCTAssertEqual(saved, Data([0xEF, 0xBB, 0xBF]) + Data("A\r\nB\n\0".utf8))
        XCTAssertEqual(try MarkdownDocument(data: saved).text, document.text)
    }

    func testUTF8BOMAndMixedNewlinesSurviveMobileSave() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("# 日本語🙂\r\nA\nB\r".utf8)
        let document = try MarkdownDocument(data: data)
        XCTAssertEqual(document.text, "# 日本語🙂\nA\nB\n")
        XCTAssertEqual(try document.encodedData(), data)
    }

    func testEditedDocumentCanBeReopenedWithoutLosingUnicode() throws {
        var document = try MarkdownDocument(data: Data("First\r\n".utf8))
        document.text += "日本語🙂e\u{301}\n"
        XCTAssertEqual(try MarkdownDocument(data: document.encodedData()).text, document.text)
        XCTAssertEqual(try String(data: document.encodedData(), encoding: .utf8), "First\r\n日本語🙂e\u{301}\r\n")
    }

    func testLiteralBOMAfterSignatureSurvivesNewlineNormalization() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("\u{FEFF}A\r\n".utf8)
        let document = try MarkdownDocument(data: data)
        XCTAssertEqual(document.text, "\u{FEFF}A\n")
        XCTAssertEqual(try document.encodedData(), data)
    }

    func testInvalidEncodingIsRejectedRatherThanOverwritten() {
        XCTAssertThrowsError(try MarkdownDocument(data: Data([0xFF, 0xFE])))
    }

    func testDocumentBrowserConfiguration() throws {
        let bundle = Bundle.main
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool, true)
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "UISupportsDocumentBrowser") as? Bool, true)
        XCTAssertNil(bundle.object(forInfoDictionaryKey: "UIRequiresFullScreen"))
        XCTAssertTrue(MarkdownDocument.markdownType.conforms(to: .plainText))
    }
}
