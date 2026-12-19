import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Retain the encoded capture, not a bitmap for every page of a scan.
struct ImageImportSource: Sendable {
    private let data: Data
    private let isPDF: Bool
    let pageCount: Int

    @MainActor
    static func supports(_ type: NSPasteboard.PasteboardType) -> Bool {
        type == .pdf || NSImage.imageTypes.contains(type.rawValue)
    }

    @MainActor
    init?(pasteboard: NSPasteboard) {
        // Prefer the complete scan to a raster preview. Never follow URLs on the pasteboard.
        let types = pasteboard.types ?? []
        let candidates = types.contains(.pdf) ? [.pdf] + types.filter { $0 != .pdf } : types
        for type in candidates where Self.supports(type) {
            if let data = pasteboard.data(forType: type), let source = Self(data: data) {
                self = source
                return
            }
        }
        return nil
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        self.data = data
        isPDF = type == UTType.pdf.identifier
        // Animation frames and alternate HEIF representations are not scan pages.
        pageCount = isPDF ? count : 1
    }

    #if compiler(>=6.2)
    @concurrent
    #endif
    func image(at index: Int, maxPixelSize: Int) async throws -> CGImage {
        try Task.checkCancellation()
        guard (0..<pageCount).contains(index), (1...10_000).contains(maxPixelSize) else {
            throw ImageResourceError.invalidImage
        }
        let image: CGImage
        if isPDF {
            image = try renderPDFPage(at: index, maxPixelSize: maxPixelSize)
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                  ] as CFDictionary) else { throw ImageResourceError.invalidImage }
            image = bitmap
        }
        try Task.checkCancellation()
        return image
    }

    // ImageIO's 72 dpi PDF thumbnails lose fine print. Draw the requested page at OCR resolution.
    private func renderPDFPage(at index: Int, maxPixelSize: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: data as CFData),
              let pdf = CGPDFDocument(provider), let page = pdf.page(at: index + 1) else {
            throw ImageResourceError.invalidImage
        }
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { throw ImageResourceError.invalidImage }
        let rotated = page.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        let scale = CGFloat(maxPixelSize) / max(size.width, size.height)
        guard scale.isFinite else { throw ImageResourceError.invalidImage }
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ImageResourceError.invalidImage
        }
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // getDrawingTransform only scales down, so scale the canvas explicitly.
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw ImageResourceError.invalidImage }
        return image
    }
}
