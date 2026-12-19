import AppKit
import VisionKit
import XCTest
@testable import MKTownEditor

@MainActor
final class ImageTextRecognizerTests: XCTestCase {
    func testRecognizesHorizontalJapaneseAndEnglish() async throws {
        let result = try await recognizeFixture { draw in
            draw("日本語の文章と Markdown", 80, 450)
        }
        XCTAssertTrue(result.contains("日本語"), result)
        XCTAssertTrue(result.contains("Markdown"), result)
    }

    func testReadsVerticalJapaneseTopDownAndRightToLeft() async throws {
        let result = try await recognizeFixture { draw in
            for (x, column) in [(640, "東京の図書館"), (500, "京都の美術館")] {
                for (index, character) in column.enumerated() {
                    draw(String(character), x, 620 - 80 * index)
                }
            }
        }
        let text = result.filter { !$0.isWhitespace }
        XCTAssertNotNil(text.firstMatch(of: /東京.*図書館.*京都.*美術館/), result)
    }

    func testBlankPageHasNoText() async throws {
        let result = try await recognizeFixture { _ in }
        XCTAssertEqual(result, "")
    }

    func testCancelledRecognitionDoesNotReturnText() async throws {
        let image = try fixture { draw in draw("日本語の文章", 80, 450) }
        let task = Task { try await ImageTextRecognizer.recognize(image) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled recognition returned a result")
        } catch is CancellationError {}
    }

    private typealias Layout = ((String, Int, Int) -> Void) -> Void

    private func recognizeFixture(_ layout: Layout) async throws -> String {
        // The dedicated Live Text job must run every assertion, even if the OS reports no support.
        if ProcessInfo.processInfo.environment["MKTOWN_REQUIRE_LIVE_TEXT"] != "1" {
            try XCTSkipUnless(ImageAnalyzer.isSupported, "Live Text is unavailable on this Mac")
            let supported = ImageAnalyzer.supportedTextRecognitionLanguages
            try XCTSkipUnless(supported.contains("ja-JP") && supported.contains("en-US"), "Missing Live Text languages")
            // Some macOS 27 VMs advertise Live Text but return no text even for plain English.
            // Test VisionKit directly, independently of the app and the fixture under test.
            if #available(macOS 27, *) {
                let control = try fixture { draw in draw("Clear example text", 100, 450) }
                let available = try await Self.canReadControl(control)
                try XCTSkipUnless(available, "VisionKit returned no text for the independent control image")
            }
        }
        return try await ImageTextRecognizer.recognize(fixture(layout))
    }

    private nonisolated static func canReadControl(_ image: CGImage) async throws -> Bool {
        let analysis = try await ImageAnalyzer().analyze(image, orientation: .up, configuration: .init(.text))
        return !analysis.transcript.isEmpty
    }

    // Rasterize fixed layouts at 1x, independent of screen scale, text size or appearance.
    private func fixture(_ layout: Layout) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let font = try XCTUnwrap(NSFont(name: "HiraginoSans-W5", size: 80))
        layout { text, x, y in
            let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        return try XCTUnwrap(context.makeImage())
    }
}
