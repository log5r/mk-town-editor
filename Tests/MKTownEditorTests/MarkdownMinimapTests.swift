import AppKit
import Foundation
import XCTest
@testable import MKTownEditor

final class MarkdownMinimapTests: XCTestCase {
    func testLineSamplingAndNavigationHandleCRLFUnicodeAndFinalLine() throws {
        let source = "前\r\n🙂🙂\r\n\n最後"
        let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: source, maximumBars: 10))
        XCTAssertEqual(plan.lineCount, 4)
        XCTAssertEqual(plan.bars.count, 4)
        XCTAssertEqual(plan.location(at: 0), 0)
        XCTAssertEqual(plan.location(at: 0.5), (source as NSString).range(of: "\n最後").location)
        XCTAssertEqual(plan.location(at: 0.75), (source as NSString).range(of: "最後").location)
        XCTAssertEqual(plan.location(at: 1), (source as NSString).range(of: "最後").location)
        XCTAssertEqual(plan.location(at: -1), 0)
    }

    func testViewportUsesTheSameLogicalLinesAsNavigation() throws {
        let source = "first\r\n    " + String(repeating: "🙂", count: 80) + "\r\nthird\nlast"
        let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: source))
        let wrappedLine = plan.location(at: 0.25)
        let thirdLine = plan.location(at: 0.5)

        XCTAssertEqual(plan.visibleFractions(for: (wrappedLine + 40)...(wrappedLine + 100)), 0.25...0.5)
        XCTAssertEqual(plan.visibleFractions(for: (wrappedLine + 100)...thirdLine), 0.25...0.75)
        XCTAssertEqual(plan.visibleFractions(for: plan.sourceLength...plan.sourceLength), 0.75...1)
    }

    func testViewportAtTrailingEmptyLineIncludesThatLine() throws {
        let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: "one\r\ntwo\n"))
        XCTAssertEqual(plan.location(at: 1), plan.sourceLength)
        XCTAssertEqual(plan.visibleFractions(for: plan.sourceLength...plan.sourceLength), (2.0 / 3)...1)
    }

    func testAccessibilityAdjustmentMovesAtLeastOneLogicalLineInShortDocuments() throws {
        let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: "一\r\n🙂 two\n"))
        let second = plan.location(at: 0.5)
        XCTAssertEqual(plan.adjustedLocation(from: 0, increment: true), second)
        XCTAssertEqual(plan.adjustedLocation(from: second + 2, increment: true), plan.sourceLength)
        XCTAssertEqual(plan.adjustedLocation(from: plan.sourceLength, increment: false), second)
        XCTAssertEqual(plan.adjustedLocation(from: second + 2, increment: false), 0)
        XCTAssertEqual(plan.adjustedLocation(from: 0, increment: false), 0)
        XCTAssertEqual(plan.adjustedLocation(from: plan.sourceLength, increment: true), plan.sourceLength)
    }

    @MainActor
    func testNormalizationInvalidatesOldMinimapNavigationOffsets() async throws {
        let store = MarkdownMinimapStore()
        store.update(source: "か\u{3099}\nnext")
        for _ in 0..<200 where !store.isCurrent { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.plan?.location(at: 1), 3)

        store.update(source: "が\nnext")
        XCTAssertFalse(store.isCurrent)
        for _ in 0..<200 where !store.isCurrent { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.plan?.location(at: 1), 2)
    }

    func testManyLinesRemainWithinBarLimit() throws {
        let source = Array(repeating: "short\nlonger line\n", count: 1000).joined()
        let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: source))
        XCTAssertEqual(plan.lineCount, 2001)
        XCTAssertEqual(plan.bars.count, 600)
        XCTAssertTrue(plan.bars.allSatisfy { (0...1).contains($0) })
        XCTAssertEqual(plan.sourceLength, (source as NSString).length)
    }

    func testLargeDocumentPlanningCostWithoutSecondTextLayout() throws {
        for (label, lines) in [("100 KB", 2_500), ("1 MB", 25_000), ("10 MB", 250_000)] {
            let source = String(repeating: "0123456789012345678901234567890123456789\n", count: lines)
            let started = ProcessInfo.processInfo.systemUptime
            let plan = try XCTUnwrap(MarkdownMinimapPlan.make(source: source))
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            XCTAssertEqual(plan.lineCount, lines + 1)
            XCTAssertEqual(plan.bars.count, 600)
            print("MarkdownMinimapPlan \(label): \(String(format: "%.3f", elapsed)) s")
        }
    }
}

@MainActor
final class MarkdownMinimapViewportTests: XCTestCase {
    func testViewportReflectsScrollPositionAndVisibleHeight() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1000))
        let model = MarkdownEditorModel()
        model.scrollDidChange(NSPoint(x: 0, y: 200), in: scrollView)
        XCTAssertEqual(model.viewport.topFraction, 0.2, accuracy: 0.02)
        XCTAssertEqual(model.viewport.visibleFraction, 0.2, accuracy: 0.02)
    }

    func testViewportPublishesChangedSourceLocationsAtTheSameScrollPosition() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1000))
        let model = MarkdownEditorModel()
        let origin = NSPoint(x: 0, y: 200)

        model.scrollDidChange(origin, in: scrollView, sourceLocations: 15...30)
        model.scrollDidChange(origin, in: scrollView, sourceLocations: 12...25)
        model.scrollDidChange(NSPoint(x: 0, y: 250), in: scrollView)

        XCTAssertEqual(model.viewport.sourceLocations, 12...25)
        XCTAssertEqual(model.viewport.topFraction, 0.25, accuracy: 0.02)
        XCTAssertEqual(model.scrollOrigin.y, 250)
    }

    func testScrollingToTrailingEmptyLineKeepsSelectionAndUsesItsOwnFragment() throws {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 600))
        editor.string = String(repeating: "line\n", count: 12)
        scrollView.documentView = editor
        let manager = try XCTUnwrap(editor.layoutManager)
        manager.ensureLayout(for: try XCTUnwrap(editor.textContainer))
        let fragment = manager.extraLineFragmentRect
        XCTAssertFalse(fragment.isEmpty)
        let model = MarkdownEditorModel()
        model.connect(editor)
        let selection = NSRange(location: 0, length: 2)
        editor.setSelectedRange(selection)

        model.scrollToTop(sourceLocation: editor.string.utf16.count)

        XCTAssertEqual(scrollView.contentView.bounds.minY, editor.textContainerOrigin.y + fragment.minY,
                       accuracy: 1)
        XCTAssertEqual(editor.selectedRange(), selection)
    }
}
