import AppKit
import Foundation
import MultipeerConnectivity
import SwiftUI
import XCTest
@testable import MKTownEditor

final class CollaborativeTextReplacementTests: XCTestCase {
    @MainActor
    func testLargeStateIsMergedOnlyAfterCompleteTransferAndOnReconnect() throws {
        var host = CollaborativeDocument(text: String(repeating: "a", count: 18_000))
        let replacement = String(repeating: "b", count: 18_000)
        let delta = host.edit(to: replacement)
        XCTAssertEqual(host.atomCount, 36_000)
        let encoder = JSONEncoder()
        XCTAssertLessThanOrEqual(try encoder.encode(CollaborationPacket.delta(delta)).count, 5_000_000)
        XCTAssertGreaterThan(try encoder.encode(CollaborationPacket.state(host)).count, 5_000_000)

        let guest = CollaborationSession()
        guest.beginGuestSession(roomID: host.roomID, title: "Room", code: "123456")
        let peer = MCPeerID(displayName: "host")
        var parts: [Data] = []
        try CollaborationPacket.state(host).transmit { parts.append($0) }
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 5_000_000 })
        for part in parts.dropLast() {
            guest.receive(part, from: peer)
            XCTAssertNil(guest.pendingTextID)
            XCTAssertFalse(guest.canSendChanges)
        }
        guest.receive(try XCTUnwrap(parts.last), from: peer)
        var applied = ""
        guest.applyPendingText { applied = $0; return true }
        XCTAssertEqual(applied, replacement)
        XCTAssertNotNil(guest.localChange(replacement + "!"))

        _ = host.edit(to: "?" + replacement)
        try CollaborationPacket.state(host).transmit { guest.receive($0, from: peer) }
        guest.applyPendingText { applied = $0; return true }
        XCTAssertEqual(applied, "?" + replacement + "!")
    }

    @MainActor
    func testInterruptedStateCannotBeCompletedByAnotherPeerOrTransfer() throws {
        let host = CollaborativeDocument(text: "shared")
        let guest = CollaborationSession()
        guest.beginGuestSession(roomID: host.roomID, title: "Room", code: "123456")
        let first = MCPeerID(displayName: "first")
        let second = MCPeerID(displayName: "second")
        let encoder = JSONEncoder()
        let data = try encoder.encode(CollaborationPacket.state(host))
        let id = UUID()
        let start = try encoder.encode(CollaborationPacket.statePart(
            id: id, index: 0, count: 2, bytes: data.prefix(10)))
        let end = try encoder.encode(CollaborationPacket.statePart(
            id: id, index: 1, count: 2, bytes: data.dropFirst(10)))
        guest.receive(start, from: first)
        guest.receive(end, from: second)
        XCTAssertNil(guest.pendingTextID)
        guest.receive(try encoder.encode(CollaborationPacket.statePart(
            id: UUID(), index: 1, count: 2, bytes: data.dropFirst(10))), from: first)
        XCTAssertNil(guest.pendingTextID)
        guest.receive(start, from: first)
        guest.receive(end, from: first)
        XCTAssertNotNil(guest.pendingTextID)
    }

    @MainActor
    func testFailedSyncPreservesSessionAndUnsyncedEdits() throws {
        let original = CollaborativeDocument(text: "shared")
        let session = CollaborationSession()
        session.beginGuestSession(roomID: original.roomID, title: "Room", code: "123456")
        try deliver(.state(original), to: session)
        session.applyPendingText { _ in true }
        XCTAssertNotNil(session.localChange("shared!"))
        session.transmit(.state(original)) { _ in throw CocoaError(.fileWriteUnknown) }
        XCTAssertNotNil(session.error)
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(session.canSendChanges)

        let oversized = CollaborativeDocument(text: String(repeating: "x", count: 20_000),
                                              roomID: original.roomID)
        try deliver(.state(oversized), to: session)
        XCTAssertTrue(session.isActive)
        XCTAssertNil(session.pendingTextID)
        let delta = try XCTUnwrap(session.localChange("shared!!"))
        XCTAssertEqual(delta.inserts.map(\.character), ["!"])
        XCTAssertTrue(delta.deletes.isEmpty)
    }

    @MainActor
    private func deliver(_ packet: CollaborationPacket, to session: CollaborationSession) throws {
        session.receive(try JSONEncoder().encode(packet), from: MCPeerID(displayName: "host"))
    }

    @MainActor
    func testEmptyInitialStateReplacesPrivateTextBeforeFirstGuestDelta() throws {
        var host = CollaborativeDocument(text: "")
        let guest = CollaborationSession()
        var document = MarkdownDocument(text: "private")
        let binding = Binding(get: { document }, set: { document = $0 })
        let view = EditorTextView()
        view.string = document.text
        let model = MarkdownEditorModel()
        let coordinator = MarkdownTextEditor.Coordinator(text: binding.text, model: model, document: binding)
        coordinator.textView = view
        view.delegate = coordinator
        model.connect(view)
        defer { withExtendedLifetime(coordinator) {} }

        guest.beginGuestSession(roomID: host.roomID, title: "Room", code: "123456")
        view.insertText("!", replacementRange: NSRange(location: 7, length: 0))
        XCTAssertEqual(document.text, "private!")
        XCTAssertNil(guest.localChange(document.text))
        try deliver(.state(host), to: guest)
        XCTAssertNotNil(guest.pendingTextID)
        XCTAssertNil(guest.localChange(document.text))
        guest.applyPendingText(to: binding.text, editor: model)
        XCTAssertEqual(document.text, "")
        XCTAssertEqual(view.editorSource, "")
        XCTAssertNil(guest.pendingTextID)
        XCTAssertNil(guest.localChange(document.text))

        view.insertText("+", replacementRange: NSRange(location: 0, length: 0))
        let delta = try XCTUnwrap(guest.localChange(document.text))
        XCTAssertEqual(delta.inserts.map(\.character), ["+"])
        XCTAssertTrue(delta.deletes.isEmpty)
        host.apply(delta)
        XCTAssertEqual(host.text, "+")
    }

    @MainActor
    func testSameTextInAnotherRoomRequiresFreshApplication() throws {
        let guest = CollaborationSession()
        let model = MarkdownEditorModel()
        var text = "shared"
        let binding = Binding(get: { text }, set: { text = $0 })
        let first = CollaborativeDocument(text: text)
        guest.beginGuestSession(roomID: first.roomID, title: "First", code: "123456")
        try deliver(.state(first), to: guest)
        let initialID = try XCTUnwrap(guest.pendingTextID)
        guest.applyPendingText(to: binding, editor: model)
        XCTAssertTrue(guest.canSendChanges)
        guest.stop()

        text = "private"
        let second = CollaborativeDocument(text: first.text)
        guest.beginGuestSession(roomID: second.roomID, title: "Second", code: "654321")
        try deliver(.state(first), to: guest)
        XCTAssertNil(guest.pendingTextID)
        try deliver(.state(second), to: guest)
        XCTAssertNotEqual(try XCTUnwrap(guest.pendingTextID), initialID)
        guest.applyPendingText(to: .constant(text), editor: model)
        XCTAssertNil(guest.localChange(text))
        guest.applyPendingText(to: binding, editor: model)
        XCTAssertEqual(text, "shared")
        XCTAssertTrue(guest.canSendChanges)
    }

    @MainActor
    func testInitialSyncWaitsForFullStateAndUnlockThenAppliesLatestText() throws {
        var host = CollaborativeDocument(text: "")
        let guest = CollaborationSession()
        guest.beginGuestSession(roomID: host.roomID, title: "Room", code: "123456")
        let initial = host
        try deliver(.delta(host.edit(to: "A")), to: guest)
        XCTAssertNil(guest.pendingTextID)
        try deliver(.state(initial), to: guest)
        let view = EditorTextView()
        view.string = "private"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.isEditable = false
        let binding = Binding(get: { view.editorSource }, set: { view.string = $0 })
        guest.applyPendingText(to: binding, editor: model)
        XCTAssertEqual(view.editorSource, "private")
        XCTAssertNil(guest.localChange("private!"))
        guest.addComment(author: "guest", text: "wait", utf16Range: NSRange(location: 0, length: 1))
        XCTAssertTrue(guest.comments.isEmpty)
        try deliver(.delta(host.edit(to: "AB")), to: guest)
        XCTAssertFalse(guest.canSendChanges)
        view.isEditable = true
        guest.applyPendingText(to: binding, editor: model)
        XCTAssertEqual(view.editorSource, "AB")
        XCTAssertTrue(guest.canSendChanges)
        try deliver(.state(host), to: guest)
        XCTAssertNil(guest.pendingTextID)
        XCTAssertTrue(guest.canSendChanges)
    }

    @MainActor
    func testMarkedTextDelaysInitialSyncEvenWhenSourceMatchesAndStopCancelsIt() throws {
        let host = CollaborativeDocument(text: "")
        let guest = CollaborationSession()
        guest.beginGuestSession(roomID: host.roomID, title: "Room", code: "123456")
        try deliver(.state(host), to: guest)
        let view = EditorTextView()
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: 0, length: 0))
        guest.applyPendingText(to: .constant(""), editor: model)
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertNotNil(guest.pendingTextID)
        XCTAssertNil(guest.localChange("あ"))
        guest.stop()
        view.unmarkText()
        guest.applyPendingText { _ in
            XCTFail("Stopped session must discard pending text")
            return true
        }
        XCTAssertFalse(guest.canSendChanges)
    }

    func testUnicodeEditUsesWholeGraphemeAndMovesLaterSelection() throws {
        let edit = try XCTUnwrap(CollaborativeTextReplacement.between("A👨‍👩‍👧B", "A🌟B"))
        XCTAssertEqual(edit.range, NSRange(location: 1, length: 8))
        XCTAssertEqual(edit.replacement, "🌟")
        XCTAssertEqual(edit.mapped(NSRange(location: 9, length: 1)),
                       NSRange(location: 3, length: 1))
    }

    func testInsertionLeavesEarlierCursorAndShiftsLaterCursor() throws {
        let edit = try XCTUnwrap(CollaborativeTextReplacement.between("ab", "aXb"))
        XCTAssertEqual(edit.range, NSRange(location: 1, length: 0))
        XCTAssertEqual(edit.mapped(NSRange(location: 1, length: 0)),
                       NSRange(location: 1, length: 0))
        XCTAssertEqual(edit.mapped(NSRange(location: 2, length: 0)),
                       NSRange(location: 3, length: 0))
    }

    func testRemoteNormalizationPreservesExactTextAndMovesLaterSelection() throws {
        let original = "Aが👩‍💻ぱB"
        let normalized = "Aか\u{3099}👩‍💻は\u{309A}B"
        let edit = try XCTUnwrap(CollaborativeTextReplacement.between(original, normalized))
        let range = NSRange(location: 1, length: original.utf16.count - 2)
        XCTAssertEqual(edit.range, range)
        let updated = (original as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        XCTAssertEqual(Array(updated.utf8), Array(normalized.utf8))
        XCTAssertEqual(edit.mapped(NSRange(location: original.utf16.count - 1, length: 1)),
                       NSRange(location: normalized.utf16.count - 1, length: 1))
    }

    @MainActor
    func testUnlockRetriesRemoteUpdateWithoutAnotherLocalTextEdit() async throws {
        let textView = EditorTextView()
        textView.string = "original"
        let model = MarkdownEditorModel()
        model.connect(textView)
        textView.isEditable = false
        var pending: String? = "remote"
        XCTAssertFalse(model.applyCollaborativeText("remote", expectedSource: "original"))
        let retried = expectation(description: "Pending update applied on editability transition")
        let observer = NotificationCenter.default.publisher(for: EditorTextView.collaborativeReadinessNotification)
            .sink { notification in
                guard notification.object as? EditorTextView === textView, let next = pending else { return }
                XCTAssertEqual(textView.editorSource, "original")
                if model.applyCollaborativeText(next, expectedSource: textView.editorSource) {
                    pending = nil
                    retried.fulfill()
                }
            }
        textView.isEditable = true
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertNil(pending)
        XCTAssertEqual(textView.editorSource, "remote")
        withExtendedLifetime(observer) {}
    }

    @MainActor
    func testEndingMarkedTextNotifiesReadinessWithoutChangingCharacters() async throws {
        let textView = EditorTextView()
        textView.string = "original"
        textView.setSelectedRange(NSRange(location: 0, length: 8))
        textView.setMarkedText("original", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: 0, length: 8))
        XCTAssertTrue(textView.hasMarkedText())
        let ready = expectation(description: "IME composition ended")
        let observer = NotificationCenter.default.publisher(for: EditorTextView.collaborativeReadinessNotification)
            .sink { notification in
                guard notification.object as? EditorTextView === textView else { return }
                XCTAssertFalse(textView.hasMarkedText())
                ready.fulfill()
            }
        textView.unmarkText()
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(textView.editorSource, "original")
        withExtendedLifetime(observer) {}
    }

    @MainActor
    func testRemoteEditUpdatesTextViewAndSelection() {
        let textView = NSTextView()
        textView.string = "A👨‍👩‍👧B"
        textView.isEditable = true
        let model = MarkdownEditorModel()
        model.connect(textView)
        textView.setSelectedRange(NSRange(location: 9, length: 1))
        XCTAssertTrue(model.applyCollaborativeText("A🌟B", expectedSource: "A👨‍👩‍👧B"))
        XCTAssertEqual(textView.string, "A🌟B")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 3, length: 1))
        XCTAssertFalse(model.applyCollaborativeText("wrong", expectedSource: "stale"))
    }
}
