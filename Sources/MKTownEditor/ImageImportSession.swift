import AppKit
import Observation

/// The document and source pane that initiated a capture. A sheet can outlive either one.
@MainActor
struct ImageImportTarget {
    private(set) weak var editor: EditorTextView?
    private let documentID: ObjectIdentifier?
    private let source: String
    private let range: NSRange
    private(set) var fileURL: URL?

    init?(_ editor: EditorTextView, insertionLocation: Int? = nil) {
        guard let model = editor.commandModel, model.textView === editor, model.canExecuteCommand else { return nil }
        self.editor = editor
        documentID = editor.importDocumentID
        fileURL = editor.hoverDocumentContext.fileURL
        source = editor.editorSource
        range = insertionLocation.map { NSRange(location: $0, length: 0) } ?? editor.selectedRange()
        guard Range(range, in: source) != nil else { return nil }
    }

    func isCurrent(canApply: (String) -> Bool) -> Bool {
        guard let editor, let model = editor.commandModel, model.textView === editor, model.canExecuteCommand,
              editor.importDocumentID == documentID, editor.hoverDocumentContext.fileURL == fileURL,
              MarkdownTextFormat.identicalText(editor.editorSource, source) else { return false }
        return canApply(source)
    }

    mutating func didSave(to url: URL) {
        if fileURL == nil { fileURL = url }
    }

    func insert(_ text: String, canApply: (String) -> Bool) throws {
        guard !text.isEmpty, isCurrent(canApply: canApply), let model = editor?.commandModel else {
            throw ImageInsertionError.documentChanged
        }
        let replacement = MarkdownTextFormat.normalizedText(text)
        let edit = MarkdownEdit(range: range, replacement: replacement,
                                selection: NSRange(location: range.location + replacement.utf16.count, length: 0))
        guard model.applyRegexEdit(edit, expectedSource: source) else { throw ImageInsertionError.documentChanged }
    }
}

extension EditorTextView {
    fileprivate var importDocumentID: ObjectIdentifier? {
        let coordinator = delegate as? MarkdownTextEditor.Coordinator
        return coordinator?.document.map { ObjectIdentifier($0.wrappedValue.saveWhitespaceConfiguration) }
    }

    @discardableResult
    func beginImageImport(from pasteboard: NSPasteboard, isCamera: Bool, target: ImageImportTarget? = nil) -> Bool {
        guard let model = commandModel, model.imageImport == nil,
              let target = target ?? ImageImportTarget(self), target.editor === self else { return false }
        guard let source = ImageImportSource(pasteboard: pasteboard) else {
            if !isCamera { model.showNotice(String(localized: "クリップボードに読み込める画像がありません。")) }
            return false
        }
        model.imageImport = ImageImportSession(source: source, target: target, extractText: !isCamera)
        return true
    }

    @discardableResult
    func beginImageImport(destination: String, insertionLocation: Int) -> Task<Void, Never>? {
        guard let model = commandModel, model.imageImport == nil,
              let target = ImageImportTarget(self, insertionLocation: insertionLocation),
              let url = hoverDocumentContext.resolveLocalResource(destination), url.isFileURL else { return nil }
        return Task { [weak model] in
            let source = await Task.detached(priority: .userInitiated) { () -> ImageImportSource? in
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let data = try? Data(contentsOf: url) else { return nil }
                return ImageImportSource(data: data)
            }.value
            guard let model, model.imageImport == nil else { return }
            guard let source else {
                model.showNotice(String(localized: "文書の画像を読み込めませんでした。"))
                return
            }
            model.imageImport = ImageImportSession(source: source, target: target, extractText: true)
        }
    }
}

/// Only the encoded source and the user's edits survive a save panel or a new choice of insertion point.
@MainActor @Observable
final class ImageImportSession: Identifiable {
    let id = UUID()
    let source: ImageImportSource
    var target: ImageImportTarget
    var pages: IndexSet
    var previewPage = 0
    // An empty edited result is still editable. Only nil means there is no result to review.
    var transcript: String?
    var selection = NSRange(location: 0, length: 0)
    var shouldRecognize: Bool
    var insertAfterSave = false
    var progress: Int?

    init(source: ImageImportSource, target: ImageImportTarget, extractText: Bool) {
        self.source = source
        self.target = target
        pages = IndexSet(integersIn: 0..<source.pageCount)
        shouldRecognize = extractText && source.pageCount == 1
    }

    var selectedText: String? {
        guard let transcript, selection.length > 0, let range = Range(selection, in: transcript) else { return nil }
        return String(transcript[range])
    }

    func recognize() async throws {
        var results: [String] = []
        defer { progress = nil }
        for (offset, index) in pages.enumerated() {
            progress = offset + 1
            let image = try await source.image(at: index, maxPixelSize: 3200)
            let text = try await ImageTextRecognizer.recognize(image)
            if !text.isEmpty { results.append(text) }
        }
        try Task.checkCancellation()
        transcript = results.isEmpty ? nil : results.joined(separator: "\n\n")
        selection = NSRange(location: 0, length: 0)
    }

    func insertImages(canApply: (String) -> Bool) async throws {
        guard !pages.isEmpty, target.isCurrent(canApply: canApply),
              let context = target.editor?.hoverDocumentContext else { throw ImageInsertionError.documentChanged }
        guard context.directoryURL != nil else { throw ImageResourceError.unsavedDocument }

        var imported: [ImportedImage] = []
        defer { progress = nil }
        do {
            for (offset, index) in pages.enumerated() {
                progress = offset + 1
                let image = try await source.image(at: index, maxPixelSize: 4096)
                let file = try await Task.detached(priority: .userInitiated) {
                    try ImageResourceManager().savePastedImage(image, for: context)
                }.value
                imported.append(file)
                try Task.checkCancellation()
            }
            guard target.editor?.hoverDocumentContext == context else { throw ImageInsertionError.documentChanged }
            let markdown = imported.map {
                MarkdownLinkSyntax.makeImage(alt: String(localized: "画像"), destination: $0.relativePath)
            }.joined(separator: "\n")
            try target.insert(markdown, canApply: canApply)
        } catch {
            for file in imported { ImageResourceManager().rollback(file) }
            throw error
        }
    }
}
