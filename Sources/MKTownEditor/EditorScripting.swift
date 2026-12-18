import AppKit
import Darwin

extension NSApplication {
    /// SwiftUI owns the NSDocuments. Publish the corresponding editors so scripting sees
    /// the active pane, including the in-memory text of untitled documents.
    @objc var editorDocuments: [EditorScriptingDocument] {
        ScriptEditor.ordered.map(EditorScriptingDocument.init)
    }
}

/// Cocoa scripting creates references by ID so a script can retain a document while
/// another window comes to the front. The dictionary is in Support/MKTownEditor.sdef.
@MainActor
@objc(MKTownScriptDocument)
final class EditorScriptingDocument: NSObject {
    private let editor: ScriptEditor
    @objc nonisolated let uniqueID: String

    init(_ editor: ScriptEditor) {
        self.editor = editor
        uniqueID = editor.id.uuidString
    }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let application = NSScriptClassDescription(for: NSApplication.self) else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: application, containerSpecifier: nil,
                                   key: "editorDocuments", uniqueID: uniqueID)
    }

    private var document: NSDocument? { editor.window?.windowController?.document as? NSDocument }
    private var fileURL: URL? { editor.fileURL }
    @objc var name: String { fileURL?.lastPathComponent ?? editor.window?.title ?? "" }
    @objc var path: String {
        get { fileURL?.path ?? "" }
        set {
            guard let command = NSScriptCommand.current() else { return }
            command.suspendExecution()
            Task { @MainActor in
                defer { command.resumeExecution(withResult: nil) }
                do {
                    try await saveAs(newValue)
                } catch {
                    command.scriptErrorNumber = NSInternalScriptError
                    command.scriptErrorString = error.localizedDescription
                }
            }
        }
    }

    /// Save As keeps the original file and lets AppKit update the document's URL and change count.
    func saveAs(_ path: String) async throws {
        guard editor.isEditable, let document, !document.isLocked else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let url = try Self.destination(path)
        guard url.pathExtension.lowercased() == "md" else { throw AutomationDocumentWriter.WriterError.invalidName }
        guard NSDocumentController.shared.document(for: url) == nil else {
            throw AutomationDocumentWriter.WriterError.destinationExists
        }
        // NSDocument can overwrite a destination. Reserve a new file first, keeping it
        // open so the inode cannot be reused while the save is pending.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if errno == EEXIST { throw AutomationDocumentWriter.WriterError.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        do {
            try await document.save(to: url, ofType: MarkdownDocument.markdownType.identifier, for: .saveAsOperation)
        } catch {
            var reserved = stat(), current = stat()
            if fstat(fd, &reserved) == 0, lstat(url.path, &current) == 0,
               reserved.st_dev == current.st_dev, reserved.st_ino == current.st_ino, current.st_size == 0 {
                unlink(url.path)
            }
            throw error
        }
    }

    @objc var text: String {
        get { editor.text }
        set { replace(NSRange(location: 0, length: text.utf16.count), with: newValue) }
    }

    @objc var selection: String {
        get {
            let source = text
            guard let range = Range(editor.selection, in: source) else { invalidRange(); return "" }
            return String(source[range])
        }
        set { replace(editor.selection, with: newValue) }
    }

    @objc var selectionRange: [Any] {
        get { [editor.selection.location, editor.selection.length] }
        set {
            guard let values = newValue as? [Int], values.count == 2,
                  values[0] >= 0, values[1] >= 0, values[0] <= text.utf16.count,
                  values[1] <= text.utf16.count - values[0] else { return invalidRange() }
            let range = NSRange(location: values[0], length: values[1])
            guard editor.select(range) else { return invalidRange() }
        }
    }

    @objc var lineNumber: Int {
        get { MarkdownLineIndex(text).line(containingUTF16Offset: editor.selection.location) }
        set {
            let target = MarkdownLineIndex(text).destination(for: newValue)
            guard !target.wasClamped,
                  editor.select(NSRange(location: target.utf16Location, length: 0)) else { return invalidRange() }
        }
    }

    @objc var lineText: String {
        get { (text as NSString).substring(with: currentLine) }
        set { replace(currentLine, with: newValue) }
    }

    private var currentLine: NSRange {
        let source = text as NSString
        let index = MarkdownLineIndex(text)
        let line = index.line(containingUTF16Offset: editor.selection.location)
        let start = index.starts[line - 1]
        var end = line < index.lineCount ? index.starts[line] : source.length
        while end > start, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    @objc func findText(_ command: NSScriptCommand) -> NSNumber? {
        guard let pattern = pattern(for: command) else { return nil }
        let match = (text as NSString).range(of: pattern, options: .literal)
        if match.location == NSNotFound { return false }
        guard editor.select(match) else { invalidRange(); return nil }
        return true
    }

    @objc func replaceText(_ command: NSScriptCommand) -> NSNumber? {
        guard let pattern = pattern(for: command),
              let replacement = command.evaluatedArguments?["replacement"] as? String else { return nil }
        let updated = NSMutableString(string: text)
        let count = updated.replaceOccurrences(of: pattern, with: replacement, options: .literal,
                                               range: NSRange(location: 0, length: updated.length))
        if count > 0, !replace(NSRange(location: 0, length: text.utf16.count),
                               with: updated as String, command: command) { return nil }
        return NSNumber(value: count)
    }

    private func pattern(for command: NSScriptCommand) -> String? {
        guard let value = command.evaluatedArguments?["match"] as? String, !value.isEmpty else {
            command.scriptErrorNumber = NSArgumentsWrongScriptError
            command.scriptErrorString = String(localized: "検索パターンを入力してください。")
            return nil
        }
        return value
    }

    @objc func goToLine(_ command: NSScriptCommand) {
        guard let number = command.evaluatedArguments?["number"] as? Int else { return invalidRange() }
        lineNumber = number
    }

    @objc func exportDocument(_ command: NSScriptCommand) {
        do {
            guard let path = command.evaluatedArguments?["destination"] as? String else {
                throw AutomationDocumentWriter.WriterError.invalidName
            }
            try export(to: path)
        } catch {
            command.scriptErrorNumber = NSInternalScriptError
            command.scriptErrorString = error.localizedDescription
        }
    }

    private static func destination(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.hasSuffix("/") else {
            throw AutomationDocumentWriter.WriterError.invalidName
        }
        return URL(fileURLWithPath: path, isDirectory: false)
    }

    func export(to path: String) throws {
        let destination = try Self.destination(path)
        let output: String
        switch destination.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd":
            output = text
        case "txt":
            output = MarkdownPlainTextExporter.render(text, options: .init())
        case "html":
            output = MarkdownHTMLExporter.render(text, documentURL: fileURL, outputURL: destination)
        default:
            throw AutomationDocumentWriter.WriterError.invalidName
        }
        try AutomationDocumentWriter.save(output, at: destination)
    }

    @discardableResult
    private func replace(_ range: NSRange, with value: String,
                         command: NSScriptCommand? = .current()) -> Bool {
        guard editor.replace(range, with: value) else {
            command?.scriptErrorNumber = NSOperationNotSupportedForKeyScriptError
            command?.scriptErrorString = String(localized: "元の書類を編集できませんでした。")
            return false
        }
        return true
    }

    private func invalidRange() {
        NSScriptCommand.current()?.scriptErrorNumber = NSArgumentsWrongScriptError
        NSScriptCommand.current()?.scriptErrorString = String(localized: "選択範囲が現在の本文と一致しません。")
    }
}
