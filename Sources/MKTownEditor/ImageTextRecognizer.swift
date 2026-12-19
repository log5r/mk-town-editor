import CoreGraphics
import Foundation
import VisionKit

@MainActor
enum ImageTextRecognizer {
    private static let locales = ["ja-JP", "en-US"]

    static var isSupported: Bool {
        ImageAnalyzer.isSupported && locales.allSatisfy(ImageAnalyzer.supportedTextRecognitionLanguages.contains)
    }

    static func recognize(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        guard isSupported else { throw CocoaError(.featureUnsupported) }
        let text = try await transcript(of: image, locales: locales)
        try Task.checkCancellation()
        return text
    }

    // Keep VisionKit's non-Sendable ImageAnalysis off the main actor. Live Text
    // returns vertical Japanese in reading order, including right-to-left columns.
    private nonisolated static func transcript(of image: CGImage, locales: [String]) async throws -> String {
        var configuration = ImageAnalyzer.Configuration(.text)
        configuration.locales = locales
        let analysis = try await ImageAnalyzer().analyze(image, orientation: .up, configuration: configuration)
        return analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
