import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

/// MKTOWN_PERF=1 swift test -c release -Xswiftc -enable-testing --filter WorkspaceSidebarPerformanceTests
@MainActor
final class WorkspaceSidebarPerformanceTests: XCTestCase {
    private struct Sidebar: View {
        @State private var selection: URL?

        var body: some View {
            WorkspaceFileSidebar(currentDocumentURL: nil, selection: $selection,
                                 actions: .init(openNode: { _ in }, fileAction: { _ in }))
                .frame(width: 280, height: 500)
        }
    }

    private enum Input: String { case keyboard, click }

    func testArrowKeysAfterIndexing() async throws { try await measure(.keyboard) }
    func testDisclosureClicksAfterIndexing() async throws { try await measure(.click) }

    private func measure(_ input: Input) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MKTOWN_PERF"] == "1",
                          "MKTOWN_PERF=1 のときだけ計測する")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures = [("large", 427), ("small", 4)]
        for (name, count) in fixtures {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<count {
                try Data().write(to: folder.appendingPathComponent("note-\(index).md"))
            }
        }
        let suite = "workspace-disclosure-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.setRoot(root)
        defer { store.close() }
        try await waitUntil { store.visibleNodes.map { $0.children?.count } == fixtures.map(\.1) }

        let controller = NSHostingController(rootView: Sidebar().environmentObject(store))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        let content = controller.view
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return self.table(in: content)?.numberOfRows == fixtures.count
        }
        let table = try XCTUnwrap(table(in: content))
        window.makeFirstResponder(table)

        for (row, fixture) in fixtures.enumerated() {
            let (name, count) = fixture
            let folder = root.appendingPathComponent(name, isDirectory: true)
            for iteration in 0...6 {
                for expand in [true, false] {
                    if input == .keyboard { table.selectRowIndexes([row], byExtendingSelection: false) }
                    // Let selection and any preceding disclosure animation settle outside the sample.
                    try await Task.sleep(for: .milliseconds(300))
                    let send = try prepare(input, row: row, expand: expand, in: table, window: window)
                    let expectedRows = fixtures.count + (expand ? count : 0)
                    let start = ContinuousClock.now
                    send()
                    try await waitUntil {
                        content.layoutSubtreeIfNeeded()
                        return table.numberOfRows == expectedRows && store.treeExpansion.isExpanded(folder) == expand
                    }
                    content.displayIfNeeded()
                    let elapsed = start.duration(to: .now).components
                    let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                    if iteration > 0 {
                        print("PERF sidebar \(input.rawValue) \(count) files \(expand ? "expand" : "collapse") \(iteration): \(String(format: "%.2f", ms)) ms")
                    }
                }
            }
        }
    }

    private func prepare(_ input: Input, row: Int, expand: Bool, in table: NSOutlineView,
                         window: NSWindow) throws -> () -> Void {
        switch input {
        case .keyboard:
            let key = expand ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey
            let characters = String(try XCTUnwrap(UnicodeScalar(key)))
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: expand ? 124 : 123))
            return { table.keyDown(with: event) }
        case .click:
            let rowView = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true))
            let rect = table.frameOfOutlineCell(atRow: row)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            func disclosure(in view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.convert(button.bounds, to: table).contains(center) {
                    return button
                }
                return view.subviews.lazy.compactMap { disclosure(in: $0) }.first
            }
            let button = try XCTUnwrap(disclosure(in: rowView), "No disclosure button at the outline cell")
            return { button.performClick(nil) }
        }
    }

    private func table(in view: NSView) -> NSOutlineView? {
        if let table = view as? NSOutlineView { return table }
        for subview in view.subviews {
            if let table = table(in: subview) { return table }
        }
        return nil
    }

    private enum MeasurementError: Error { case sidebarUpdateTimedOut }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            if .now >= deadline {
                XCTFail("Timed out waiting for sidebar update", file: file, line: line)
                throw MeasurementError.sidebarUpdateTimedOut
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
