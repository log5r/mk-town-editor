import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import MKTownEditor

@MainActor
final class ImageImportSourceTests: XCTestCase {
    func testScanPrefersPDFOverPreviewAndCanRenderSecondPageAlone() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try ImageImportFixture.orientedPhoto(), forType: .init(UTType.jpeg.identifier))
        board.setData(try ImageImportFixture.scan(), forType: .pdf)
        let source = try XCTUnwrap(ImageImportSource(pasteboard: board))
        XCTAssertEqual(source.pageCount, 2)
        board.clearContents()

        let second = try await source.image(at: 1, maxPixelSize: 320)
        XCTAssertEqual(second.width, 320)
        XCTAssertEqual(second.height, 160)
        let bitmap = NSBitmapImageRep(cgImage: second)
        let ink = try XCTUnwrap(bitmap.colorAt(x: 80, y: 80)?.usingColorSpace(.deviceRGB))
        let background = try XCTUnwrap(bitmap.colorAt(x: 240, y: 80)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(ink.redComponent, 0.9)
        XCTAssertLessThan(ink.greenComponent, 0.1)
        XCTAssertGreaterThan(background.greenComponent, 0.9)
    }

    func testCameraPhotoUsesEXIFOrientationAndRequestedBound() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try ImageImportFixture.orientedPhoto(), forType: .init(UTType.jpeg.identifier))
        let source = try XCTUnwrap(ImageImportSource(pasteboard: board))
        XCTAssertEqual(source.pageCount, 1)
        let upright = try await source.image(at: 0, maxPixelSize: 32)
        XCTAssertEqual(upright.width, 16)
        XCTAssertEqual(upright.height, 32)
    }

    func testRotatedScanUsesVisibleCropAndKeepsReadingDirection() async throws {
        let pdf = try XCTUnwrap(PDFDocument(data: ImageImportFixture.scan()))
        let page = try XCTUnwrap(pdf.page(at: 1))
        page.setBounds(CGRect(x: 10, y: 0, width: 60, height: 40), for: .cropBox)
        page.rotation = 90
        let source = try XCTUnwrap(ImageImportSource(data: XCTUnwrap(pdf.dataRepresentation())))
        let image = try await source.image(at: 1, maxPixelSize: 30)
        XCTAssertEqual(image.width, 20)
        XCTAssertEqual(image.height, 30)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let top = try XCTUnwrap(bitmap.colorAt(x: 10, y: 5)?.usingColorSpace(.deviceRGB))
        let bottom = try XCTUnwrap(bitmap.colorAt(x: 10, y: 25)?.usingColorSpace(.deviceRGB))
        XCTAssertLessThan(top.greenComponent, 0.1)
        XCTAssertGreaterThan(bottom.greenComponent, 0.9)
    }

    func testIgnoresTextURLsAndInvalidData() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("https://example.com/private.jpg", forType: .URL)
        board.setString("text", forType: .string)
        XCTAssertFalse(ImageImportSource.supports(.URL))
        XCTAssertFalse(ImageImportSource.supports(.fileURL))
        XCTAssertNil(ImageImportSource(pasteboard: board))
        board.setData(Data("invalid".utf8), forType: .png)
        XCTAssertNil(ImageImportSource(pasteboard: board))
    }

    func testCancelledRenderAndOutOfBoundsPageAreRejected() async throws {
        let source = try XCTUnwrap(ImageImportSource(data: ImageImportFixture.scan()))
        let task = Task { try await source.image(at: 0, maxPixelSize: 320) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}

        do {
            _ = try await source.image(at: source.pageCount, maxPixelSize: 320)
            XCTFail("Expected invalid page")
        } catch ImageResourceError.invalidImage {}
    }
}

enum ImageImportFixture {
    static func scan() throws -> Data {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 80, height: 40)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor.black)
        pdf.fill(box)
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        pdf.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        pdf.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }

    static func orientedPhoto() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 32,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
                                    kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.0,
                                                                    kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return data as Data
    }
}
