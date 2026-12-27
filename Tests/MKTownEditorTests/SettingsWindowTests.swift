import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

/// Settings use tabs, apply changes immediately, record shortcuts from key presses, and can hide
/// line numbers (#52). Shortcuts are applied when their keys are released (#62).
@MainActor
final class SettingsWindowTests: XCTestCase {
    private func makeStore() -> EditorSettingsStore {
        let suite = "SettingsWindowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return EditorSettingsStore(defaults: defaults)
    }

    private func keyEvent(_ characters: String, unmodified: String, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: unmodified, isARepeat: false, keyCode: keyCode)!
    }

    func testRecordedKeysFollowTheDefaultShortcutConventions() {
        XCTAssertEqual(ShortcutChord(recordedKey: "b", shifted: "B", modifiers: .command),
                       ShortcutChord(key: "b"))
        XCTAssertEqual(ShortcutChord(recordedKey: "x", shifted: "X", modifiers: [.command, .shift]),
                       ShortcutChord(key: "x", shift: true))
        XCTAssertEqual(ShortcutChord(recordedKey: "8", shifted: "*", modifiers: [.command, .shift]),
                       ShortcutChord(key: "8", shift: true))
        // Shifted punctuation is stored as the character AppKit matches, like the ⌘> default.
        XCTAssertEqual(ShortcutChord(recordedKey: ".", shifted: ">", modifiers: [.command, .shift]),
                       ShortcutChord(key: ">"))
        XCTAssertEqual(ShortcutChord(recordedKey: "k", shifted: "K", modifiers: [.command, .option, .control]),
                       ShortcutChord(key: "k", option: true, control: true))
        XCTAssertNil(ShortcutChord(recordedKey: "", shifted: "", modifiers: .command))
    }

    private func makeRecorder() -> (NSWindow, ShortcutRecorderView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        window.contentView?.addSubview(recorder)
        return (window, recorder)
    }

    func testRecorderCapturesCommandKeysOnlyWhileFocused() throws {
        let (window, recorder) = makeRecorder()
        var recorded: [ShortcutChord] = []
        var cleared = 0
        recorder.onRecord = { recorded.append($0) }
        recorder.onClear = { cleared += 1 }

        let commandK = keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command)
        XCTAssertFalse(recorder.performKeyEquivalent(with: commandK))
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertTrue(recorder.isRecording)
        XCTAssertTrue(recorder.performKeyEquivalent(with: commandK))
        recorder.modifiersChanged([])
        XCTAssertEqual(recorded, [ShortcutChord(key: "k")])
        XCTAssertFalse(recorder.isRecording, "Recording ends once a key is applied")

        window.makeFirstResponder(recorder)
        recorder.keyDown(with: keyEvent("\u{1B}", unmodified: "\u{1B}", keyCode: 53, modifiers: []))
        XCTAssertEqual(recorded.count, 1, "Escape cancels")
        XCTAssertFalse(recorder.isRecording)
        window.makeFirstResponder(recorder)
        recorder.keyDown(with: keyEvent("\u{7F}", unmodified: "\u{7F}", keyCode: 51, modifiers: []))
        XCTAssertEqual(cleared, 1, "Delete removes the shortcut")
        XCTAssertFalse(recorder.isRecording)
    }

    /// A combination is applied when its keys are released, not when they are pressed (#62).
    func testRecorderAppliesTheCombinationWhenTheModifiersAreReleased() throws {
        let (window, recorder) = makeRecorder()
        var recorded: [ShortcutChord] = []
        recorder.onRecord = { recorded.append($0) }
        XCTAssertTrue(window.makeFirstResponder(recorder))

        recorder.modifiersChanged([.command, .option])
        XCTAssertTrue(recorder.performKeyEquivalent(
            with: keyEvent("˚", unmodified: "k", keyCode: 40, modifiers: [.command, .option])))
        XCTAssertEqual(recorded, [], "Holding the keys does not apply them yet")
        XCTAssertEqual(recorder.pendingChord, ShortcutChord(key: "k", option: true))
        XCTAssertEqual(recorder.displayText, "⌥⌘K")

        // Releasing only Option keeps recording; a key-up with ⌘ still held does not apply it.
        recorder.modifiersChanged(.command)
        recorder.keyUp(with: keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command))
        XCTAssertEqual(recorded, [])
        XCTAssertTrue(recorder.isRecording)

        recorder.modifiersChanged([])
        XCTAssertEqual(recorded, [ShortcutChord(key: "k", option: true)])
        XCTAssertFalse(recorder.isRecording)
        XCTAssertNil(recorder.pendingChord)
    }

    /// A key pressed by mistake is replaced by the next one while the modifiers are held (#62).
    func testRecorderKeepsOnlyTheLastKeyPressedWhileModifiersAreHeld() throws {
        let (window, recorder) = makeRecorder()
        var recorded: [ShortcutChord] = []
        recorder.onRecord = { recorded.append($0) }
        XCTAssertTrue(window.makeFirstResponder(recorder))

        recorder.modifiersChanged(.command)
        XCTAssertTrue(recorder.performKeyEquivalent(with: keyEvent("j", unmodified: "j", keyCode: 38, modifiers: .command)))
        XCTAssertTrue(recorder.performKeyEquivalent(with: keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command)))
        recorder.modifiersChanged([])
        XCTAssertEqual(recorded, [ShortcutChord(key: "k")])
    }

    /// While recording, the field shows the modifiers being held, as System Settings does (#62).
    func testRecorderShowsTheHeldModifiers() throws {
        let (window, recorder) = makeRecorder()
        recorder.label = "⌘B"
        XCTAssertEqual(recorder.displayText, "⌘B")
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertEqual(recorder.displayText, String(localized: "キーを入力…"))
        recorder.modifiersChanged([.command, .shift, .control, .capsLock])
        XCTAssertEqual(recorder.displayText, "⌃⇧⌘…")
        XCTAssertEqual(recorder.accessibilityValue() as? String, "⌃⇧⌘…")
        recorder.modifiersChanged([])
        XCTAssertEqual(recorder.displayText, String(localized: "キーを入力…"), "Nothing is applied without a key")
        XCTAssertTrue(recorder.isRecording)

        // Leaving the field drops a combination that was never released.
        recorder.modifiersChanged(.command)
        XCTAssertTrue(recorder.performKeyEquivalent(with: keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command)))
        var recorded: [ShortcutChord] = []
        recorder.onRecord = { recorded.append($0) }
        window.makeFirstResponder(nil)
        XCTAssertNil(recorder.pendingChord)
        XCTAssertEqual(recorder.displayText, "⌘B")
        XCTAssertEqual(recorded, [])
    }

    /// Leaving the window while holding a modifier never delivers its release, so the pending
    /// combination is dropped instead of being applied by a later unrelated key (#62).
    func testRecorderDropsTheCombinationWhenTheWindowResignsKey() throws {
        let (window, recorder) = makeRecorder()
        var recorded: [ShortcutChord] = []
        recorder.onRecord = { recorded.append($0) }
        XCTAssertTrue(window.makeFirstResponder(recorder))
        recorder.modifiersChanged(.command)
        XCTAssertTrue(recorder.performKeyEquivalent(with: keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command)))

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(recorder.pendingChord)
        XCTAssertEqual(recorder.displayText, String(localized: "キーを入力…"))
        recorder.modifiersChanged([])
        recorder.keyUp(with: keyEvent("a", unmodified: "a", keyCode: 0, modifiers: []))
        XCTAssertEqual(recorded, [])

        // Another window resigning key does not affect the recorder.
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        recorder.modifiersChanged(.command)
        XCTAssertTrue(recorder.performKeyEquivalent(with: keyEvent("k", unmodified: "k", keyCode: 40, modifiers: .command)))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        XCTAssertEqual(recorder.pendingChord, ShortcutChord(key: "k"))
    }

    /// A key without modifiers has no flags to release, so its key-up applies it.
    func testRecorderAppliesAKeyWithoutModifiersOnKeyUp() throws {
        let (window, recorder) = makeRecorder()
        var recorded: [ShortcutChord] = []
        recorder.onRecord = { recorded.append($0) }
        XCTAssertTrue(window.makeFirstResponder(recorder))
        recorder.keyDown(with: keyEvent("a", unmodified: "a", keyCode: 0, modifiers: []))
        XCTAssertEqual(recorded, [])
        recorder.keyUp(with: keyEvent("a", unmodified: "a", keyCode: 0, modifiers: []))
        XCTAssertEqual(recorded, [ShortcutChord(key: "a", command: false)])
    }

    func testClearedShortcutStaysRemovedUntilReset() throws {
        let store = makeStore()
        XCTAssertEqual(store.shortcut(for: .bold)?.label, "⌘B")
        store.clearShortcut(for: .bold)
        XCTAssertNil(store.shortcut(for: .bold))
        // The freed key can go to another command.
        XCTAssertNoThrow(try store.setShortcut(ShortcutChord(key: "b"), for: .italic))
        try store.setShortcut(ShortcutChord(key: "i"), for: .italic)
        try store.resetShortcut(for: .bold)
        XCTAssertEqual(store.shortcut(for: .bold)?.label, "⌘B")
    }

    func testLineNumbersCanBeHidden() {
        let store = makeStore()
        XCTAssertTrue(store.layoutOptions().showsLineNumbers)
        var settings = store.app
        settings.showsLineNumbers = false
        store.setAppSettings(settings)
        let options = store.layoutOptions()
        XCTAssertFalse(options.showsLineNumbers)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let text = NSTextView(frame: scroll.bounds)
        scroll.documentView = text
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        options.apply(to: text, in: scroll)
        XCTAssertFalse(scroll.rulersVisible)
        EditorLayoutOptions().apply(to: text, in: scroll)
        XCTAssertTrue(scroll.rulersVisible)
    }

    /// グループ形式のフォームで数値欄に項目名が重複すると、狭い欄内で折り返して行が高くなる。
    func testLayoutNumberTitlesFitOnOneLineInGroupedForm() throws {
        let preferences = EditorPreferencesView(settingsStore: makeStore())
        let titles: [LocalizedStringKey] = [
            "幅", "折り返し行の追加字下げ（桁）", "ページガイドの位置（桁）", "文末の余白（画面の高さに対する%）"
        ]
        var heights = [Int: CGFloat]()
        let form = Form {
            Section {
                ForEach(titles.indices, id: \.self) { index in
                    preferences.editorLayoutNumber(titles[index], value: .constant(10), in: 1...500)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[index] = $0 }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 520)
        let host = NSHostingView(rootView: form)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let singleLineHeight = try XCTUnwrap(heights[0])
        XCTAssertGreaterThan(singleLineHeight, 0)
        for index in titles.indices.dropFirst() {
            XCTAssertEqual(try XCTUnwrap(heights[index]), singleLineHeight, accuracy: 1, "項目 \(index)")
        }
    }

    func testSettingsAreSplitIntoTabsWithoutASaveButton() throws {
        let panes = EditorPreferencesView.Pane.allCases
        XCTAssertEqual(panes.count, 9)
        XCTAssertTrue(panes.contains(.statistics))
        XCTAssertTrue(panes.contains(.themes))
        XCTAssertEqual(Set(panes.map(\.title)).count, panes.count)
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MKTownEditor")
        for name in ["EditorPreferencesView.swift", "EditorShortcuts.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(text.contains("Button(\"設定を保存\")"), name)
            XCTAssertFalse(text.contains("TextField(\"キー（1文字）\""), name)
        }
    }

    func testCommandLineInstallCommandQuotesTheBundledExecutablePath() {
        let executable = URL(fileURLWithPath: "/Applications/Editor's Notes $(test).app/Contents/MacOS/mktown-open")
        XCTAssertEqual(EditorPreferencesView.commandLineInstallationCommand(for: executable), """
            mkdir -p "$HOME/.local/bin" && ln -s '/Applications/Editor'\\''s Notes $(test).app/Contents/MacOS/mktown-open' "$HOME/.local/bin/mktown-open" &&
            export PATH="$HOME/.local/bin:$PATH"
            """)
    }

    func testSharedThemeFilenamesFitInAFileSystemComponent() {
        let family = "👩‍👩‍👧‍👦"
        let file = SharedThemeFile(data: Data(), title: String(repeating: family, count: 80))
        XCTAssertEqual(file.filename, String(repeating: family, count: 8) + ".json")
        XCTAssertEqual(SharedThemeFile(data: Data(), title: "../A:B").filename, "-A-B.json")
        XCTAssertEqual(SharedThemeFile(data: Data(), title: "..").filename, "theme.json")
    }
}
