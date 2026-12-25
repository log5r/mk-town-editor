import AppKit
import Combine
import SwiftUI

struct ScriptCommands: Commands {
    @ObservedObject var controller: ScriptController
    @FocusedValue(\.markdownEditorModel) private var model
    @Environment(\.newDocument) private var newDocument

    var body: some Commands {
        CommandMenu("スクリプト") {
            Button("スクリプトフォルダを開く") { controller.openFolder() }
            Button("スクリプトを再読み込み") { controller.reload() }
            Divider()
            ScriptItems(items: controller.items) { script in
                let editor = ScriptEditor.ordered.first { $0.model === model }
                controller.run(script, editor: editor) { text in newDocument(MarkdownDocument(text: text)) }
            }
            .disabled(controller.isRunning)
            if !controller.items.isEmpty { Divider() }
            Button("スクリプトを中止") { controller.cancel() }
                .disabled(!controller.isRunning)
            Button("実行ログを表示") { controller.showLog() }
            Button("自動実行の許可をすべて取り消す") { controller.disableAutomaticExecution() }
                .disabled(!controller.hasAutomaticScripts)
        }
    }
}

private struct ScriptItems: View {
    let items: [UserScript.Item]
    let run: (UserScript) -> Void

    var body: some View {
        ForEach(items) { item in
            switch item {
            case let .script(script):
                Button(script.title) { run(script) }
                    .keyboardShortcut(script.shortcut)
            case let .folder(title, _, nested):
                Menu(title) { ScriptItems(items: nested, run: run) }
            }
        }
    }
}

@MainActor
final class ScriptController: ObservableObject {
    static let shared = ScriptController(directory: URL.applicationSupportDirectory
        .appending(path: "MKTownEditor/Scripts", directoryHint: .isDirectory), defaults: .standard)
    private let directory: URL
    private let defaults: UserDefaults
    private var discovery: Task<Void, Never>?
    private var activation: AnyCancellable?
    private var shortcutChanges: AnyCancellable?
    private var overrides: [String: ShortcutChord] = [:]
    @Published private(set) var items: [UserScript.Item] = []
    @Published private(set) var isRunning = false
    @Published private(set) var hasAutomaticScripts: Bool
    private(set) var task: Task<Void, Never>?
    private var logPanel: NSPanel?
    private(set) var logText = String(localized: "実行ログはありません。")

    init(directory: URL, defaults: UserDefaults) {
        self.directory = directory
        self.defaults = defaults
        hasAutomaticScripts = !UserScript.automaticallyApprovedPaths(in: defaults).isEmpty
        // Event handlers for restored documents must be known before their windows appear.
        if hasAutomaticScripts {
            overrides = AppSharedObjects.settingsStore.app.shortcutOverrides ?? [:]
            items = (try? UserScript.discover(in: directory, overrides: overrides)) ?? []
        } else {
            reload()
        }
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reload() }
        shortcutChanges = AppSharedObjects.settingsStore.objectWillChange.sink { [weak self] in
            Task { @MainActor in
                guard let self, self.overrides != (AppSharedObjects.settingsStore.app.shortcutOverrides ?? [:])
                else { return }
                self.reload()
            }
        }
    }

    func reload() {
        overrides = AppSharedObjects.settingsStore.app.shortcutOverrides ?? [:]
        discovery?.cancel()
        discovery = Task { [weak self, directory, overrides] in
            do {
                let items = try await DocumentWork.perform {
                    try UserScript.discover(in: directory, overrides: overrides)
                }
                if !Task.isCancelled { self?.items = items }
            } catch {
                guard !Task.isCancelled else { return }
                self?.items = []
                if FileManager.default.fileExists(atPath: directory.path) {
                    self?.log(error.localizedDescription)
                }
            }
        }
    }

    func openFolder() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(directory)
        } catch {
            NSApp.presentError(error)
        }
    }

    func run(_ script: UserScript, editor: ScriptEditor?, newDocument: @escaping (String) -> Void) {
        guard !isRunning else { return }
        do {
            let source = try script.load()
            guard let invocation = ScriptInvocation(editor: editor, input: source.input, output: source.output)
            else {
                log(String(localized: "書類と選択範囲を確認してください。書き込むには編集を許可してください。"), show: true)
                return
            }
            let approved = source.event == nil ? source.isApproved(in: defaults)
                : source.isAutomaticallyApproved(in: defaults)
            if !approved {
                // A save notification can arrive inside the alert's modal run loop.
                isRunning = true
                guard confirm(script, source: source) else {
                    isRunning = false
                    runNextEvent()
                    return
                }
            }
            execute(script, source: source, invocation: invocation, newDocument: newDocument)
        } catch {
            log(error.localizedDescription, show: true)
        }
    }

    private func confirm(_ script: UserScript, source: UserScript.Source) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "「\(script.url.lastPathComponent)」を実行しますか？")
        alert.informativeText = String(localized: "スクリプトはファイルの変更や外部への送信ができます。内容と実行元を確認し、信頼できる場合のみ実行してください。") + "\n" + script.url.path
        alert.accessoryView = Self.textView(source.text)
        if let event = source.event {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = event == .open
                ? String(localized: "今後、書類を開くたびに自動実行する")
                : String(localized: "今後、書類を保存するたびに自動実行する（自動保存を含む）")
            alert.suppressionButton?.state = .off
        }
        alert.addButton(withTitle: String(localized: "キャンセル")).keyEquivalent = "\r"
        alert.addButton(withTitle: String(localized: "実行"))
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        source.approve(in: defaults)
        if alert.suppressionButton?.state == .on {
            source.approveAutomaticExecution(in: defaults)
        }
        hasAutomaticScripts = !UserScript.automaticallyApprovedPaths(in: defaults).isEmpty
        return true
    }

    private func execute(_ script: UserScript, source: UserScript.Source, invocation: ScriptInvocation,
                         newDocument: @escaping (String) -> Void) {
        isRunning = true
        log(String(localized: "「\(script.title)」を実行中…"))
        task = Task {
            defer {
                isRunning = false
                task = nil
                runNextEvent()
            }
            do {
                let result = try await UserScriptRunner.run(source: source.data,
                    filename: script.url.lastPathComponent, isAppleScript: script.isAppleScript,
                    input: invocation.input)
                let applied = invocation.apply(result, newDocument: newDocument)
                let message: String
                switch Task.isCancelled ? .cancelled : result.outcome {
                case .timedOut: message = String(localized: "制限時間の30秒を超えました。")
                case .cancelled: message = String(localized: "スクリプトを中止しました。")
                case .invalidOutput: message = String(localized: "標準出力をUTF-8で読み取れません。")
                case .outputTooLarge: message = String(localized: "スクリプトの出力が上限を超えました。")
                case .exited:
                    if !result.succeeded { message = String(localized: "スクリプトの実行に失敗しました。") }
                    else if !applied { message = String(localized: "書類または選択範囲が変わったため、出力を反映できませんでした。") }
                    else { message = String(localized: "スクリプトの実行が完了しました。") }
                }
                let status = String(localized: "終了コード（シグナル終了時はその番号） \(Int(result.status))")
                log([script.url.path, message, status, String(localized: "標準エラー出力"), result.stderr]
                    .joined(separator: "\n"), show: !applied && !Task.isCancelled)
            } catch is CancellationError {
                log(String(localized: "スクリプトを中止しました。"))
            } catch {
                log(script.url.path + "\n" + error.localizedDescription, show: true)
            }
        }
    }

    func cancel() {
        pending.removeAll()
        task?.cancel()
    }

    func disableAutomaticExecution() {
        pending.removeAll()
        UserScript.disableAutomaticExecution(in: defaults)
        hasAutomaticScripts = false
    }

    private struct PendingEvent {
        let script: UserScript
        let event: UserScript.Event
        let editorID: UUID
        let invocation: ScriptInvocation
    }

    private var pending: [PendingEvent] = []

    func receive(_ event: UserScript.Event, for editor: ScriptEditor) {
        guard hasAutomaticScripts, editor.fileURL != nil else { return }
        let paths = UserScript.automaticallyApprovedPaths(in: defaults)
        func enqueue(_ items: [UserScript.Item]) {
            for item in items {
                switch item {
                case let .folder(_, _, nested): enqueue(nested)
                case let .script(script):
                    guard paths.contains(script.url.path), let source = try? script.load(),
                          source.event == event, source.isAutomaticallyApproved(in: defaults),
                          let invocation = ScriptInvocation(editor: editor, input: source.input, output: .discard)
                    else { continue }
                    // If a previous run is slow, keep only the newest pending save of this document.
                    pending.removeAll { $0.script.url == script.url && $0.editorID == editor.id }
                    pending.append(PendingEvent(script: script, event: event, editorID: editor.id,
                                                invocation: invocation))
                }
            }
        }
        enqueue(items)
        runNextEvent()
    }

    private func runNextEvent() {
        guard !isRunning else { return }
        while !pending.isEmpty {
            let next = pending.removeFirst()
            guard let source = try? next.script.load(), source.event == next.event,
                  source.isAutomaticallyApproved(in: defaults) else { continue }
            execute(next.script, source: source, invocation: next.invocation, newDocument: { _ in })
            break
        }
    }

    private func log(_ text: String, show: Bool = false) {
        logText = text
        if let scroll = logPanel?.contentView as? NSScrollView, let view = scroll.documentView as? NSTextView {
            view.string = text
        }
        if show { showLog() }
    }

    func showLog() {
        if logPanel == nil {
            let view = Self.textView(logText)
            let panel = NSPanel(contentRect: view.frame, styleMask: [.titled, .closable, .resizable],
                                backing: .buffered, defer: false)
            panel.title = String(localized: "スクリプトの実行ログ")
            panel.contentView = view
            panel.isReleasedWhenClosed = false
            panel.center()
            logPanel = panel
        }
        logPanel?.makeKeyAndOrderFront(nil)
    }

    static func textView(_ text: String) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 280)
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            // ハングルの後の日本語に韓国語用の代替フォントが付かないようにする（#217）。
            view.textStorage?.delegate = FallbackFontAssigner.shared
            view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            view.textContainerInset = NSSize(width: 8, height: 8)
            view.string = text
        }
        return scroll
    }
}
