import AppKit
import SwiftUI

/// One live document window. The view owns the registration so neither the menu nor
/// an outstanding script keeps a closed document alive.
@MainActor
final class ScriptEditor {
    private static let windows = NSMapTable<NSWindow, ScriptEditor>.weakToWeakObjects()

    static var ordered: [ScriptEditor] {
        // Include tabs behind the selected one and minimized documents.
        var seen = Set<UUID>()
        return (NSApp.orderedWindows + NSApp.windows).compactMap { window in
            guard let editor = windows.object(forKey: window), seen.insert(editor.id).inserted else { return nil }
            return editor
        }
    }

    let id = UUID()
    let model: MarkdownEditorModel
    fileprivate var boundURL: URL?
    var fileURL: URL? { (window?.windowController?.document as? NSDocument)?.fileURL ?? boundURL }
    fileprivate(set) weak var window: NSWindow? {
        didSet {
            if let oldValue, Self.windows.object(forKey: oldValue) === self {
                Self.windows.removeObject(forKey: oldValue)
            }
            if let window { Self.windows.setObject(self, forKey: window) }
            isDetached = window == nil
        }
    }
    private var isDetached = false

    var source: Binding<String>?
    var canEdit: () -> Bool = { true }
    var revealSource: () -> Void = {}
    weak var undoManager: UndoManager?
    private let previewUndo = PreviewTaskUndoTarget()

    init(model: MarkdownEditorModel, fileURL: URL? = nil) {
        self.model = model
        boundURL = fileURL
    }

    var text: String { source?.wrappedValue ?? model.textView?.editorSource ?? "" }
    // Range(_:in:) alone can accept a zero-length range inside a surrogate pair.
    private func valid(_ range: NSRange, in source: String) -> Bool {
        guard let indices = Range(range, in: source) else { return false }
        return indices.lowerBound.samePosition(in: source) != nil &&
            indices.upperBound.samePosition(in: source) != nil
    }

    var selection: NSRange { model.textView?.editorSelectedRanges.first ?? model.selectedRange }

    var isEditable: Bool {
        guard !isDetached, canEdit(), window?.attachedSheet == nil else { return false }
        if let view = model.textView {
            return view.isEditable && !view.hasMarkedText() &&
                MarkdownTextFormat.identicalText(text, view.editorSource)
        }
        return source != nil
    }

    @discardableResult
    func select(_ range: NSRange) -> Bool {
        guard model.textView?.hasMarkedText() != true, valid(range, in: text) else { return false }
        revealSource()
        model.selectAndReveal(range, focusesEditor: false)
        return true
    }

    @discardableResult
    func replace(_ range: NSRange, with replacement: String) -> Bool {
        let original = text
        guard isEditable, valid(range, in: original) else { return false }
        let normalized = MarkdownTextFormat.normalizedText(replacement)
        let caret = NSRange(location: range.location + normalized.utf16.count, length: 0)
        let edit = MarkdownEdit(range: range, replacement: normalized, selection: caret)
        let action = String(localized: "スクリプトによる編集")
        if let view = model.textView {
            guard model.applyRegexEdit(edit, expectedSource: original) else { return false }
            view.undoManager?.setActionName(action)
        } else if let source {
            previewUndo.replaceText(edit.applying(to: original), in: source, undoManager: undoManager,
                                    canEdit: canEdit, actionName: action)
            model.selectAndReveal(caret, focusesEditor: false)
        }
        return true
    }
}

/// The bindings are refreshed even when a tab is reassigned to a different folder or saved as.
struct ScriptEditorRegistration: NSViewRepresentable {
    let model: MarkdownEditorModel
    @Binding var source: String
    let saveRevision: () -> Int
    let fileURL: URL?
    let canEdit: () -> Bool
    let revealSource: () -> Void

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(model: model)
    }

    func updateNSView(_ view: RegistrationView, context: Context) {
        let editor = view.editor
        editor.boundURL = fileURL
        editor.source = $source
        view.saveRevision = saveRevision
        editor.undoManager = context.environment.undoManager
        editor.canEdit = canEdit
        editor.revealSource = revealSource
    }

    final class RegistrationView: NSView {
        let editor: ScriptEditor
        var saveRevision: () -> Int = { 0 }
        var receive: (UserScript.Event, ScriptEditor) -> Void = { ScriptController.shared.receive($0, for: $1) }
        private var lastRevision = 0
        private var observation: NSKeyValueObservation?
        private var opened = false

        init(model: MarkdownEditorModel) {
            editor = ScriptEditor(model: model)
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            observation = nil
            editor.window = window
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                name: NSWindow.willCloseNotification, object: window)
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, editor.window === window else { return }
                guard let document = window.windowController?.document as? NSDocument else { return }
                if !opened {
                    opened = true
                    receive(.open, editor)
                }
                lastRevision = saveRevision()
                // Serialization alone may fail to reach disk. Wait for AppKit to update the
                // file date, and ignore external reloads that didn't serialize this document.
                observation = document.observe(\.fileModificationDate) { [weak self] _, _ in
                    Task { @MainActor in
                        guard let self, self.editor.window != nil, self.lastRevision != self.saveRevision() else { return }
                        self.lastRevision = self.saveRevision()
                        self.receive(.save, self.editor)
                    }
                }
            }
        }

        @objc private func windowClosing() {
            observation = nil
            editor.window = nil
        }
    }
}

@MainActor
struct ScriptInvocation {
    private weak var editor: ScriptEditor?
    private let original: String
    private let range: NSRange
    private let fileURL: URL?
    private let output: UserScript.Output
    let input: String

    init?(editor: ScriptEditor?, input: UserScript.Input, output: UserScript.Output) {
        self.editor = editor
        self.output = output
        let source = editor?.text ?? ""
        original = output == .discard || output == .newDocument ? "" : source
        fileURL = editor?.fileURL
        range = editor?.selection ?? NSRange(location: 0, length: 0)
        guard input == .none || editor != nil,
              output == .newDocument || output == .discard || editor?.isEditable == true else { return nil }
        if input == .selection || output == .insert || output == .replace {
            guard let model = editor?.model,
                  (model.textView?.editorSelectedRanges ?? model.selectedRanges).count == 1,
                  model.textView?.hasMarkedText() != true, Range(range, in: source) != nil else { return nil }
        }
        switch input {
        case .selection: self.input = (source as NSString).substring(with: range)
        case .document: self.input = source
        case .none: self.input = ""
        }
    }

    /// A different window may now be active. Never redirect output to that window.
    func apply(_ result: UserScriptResult, newDocument: (String) -> Void) -> Bool {
        guard result.succeeded, !Task.isCancelled else { return false }
        switch output {
        case .discard: return true
        case .newDocument:
            newDocument(result.stdout)
            return true
        case .replace, .insert, .append:
            guard let editor, editor.fileURL == fileURL, editor.selection == range,
                  MarkdownTextFormat.identicalText(editor.text, original) else { return false }
            let target: NSRange
            if output == .append {
                target = NSRange(location: original.utf16.count, length: 0)
            } else {
                guard (editor.model.textView?.editorSelectedRanges ?? editor.model.selectedRanges).count == 1
                    else { return false }
                target = output == .insert ? NSRange(location: range.location, length: 0) : range
            }
            return editor.replace(target, with: result.stdout)
        }
    }
}
