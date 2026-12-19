import AppKit
import ImageIO
import XCTest
@testable import MKTownEditor

@MainActor
final class ImageImportSessionTests: XCTestCase {
    private func makeEditor(_ model: MarkdownEditorModel, source: String = "abc", url: URL? = nil) -> EditorTextView {
        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        editor.string = source
        editor.commandModel = model
        editor.hoverDocumentContext = DocumentContext(fileURL: url, attachmentDirectory: .images)
        model.connect(editor)
        return editor
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testClipboardTextOnlyReplacesSelectionInUnsavedDocument() throws {
        let model = MarkdownEditorModel()
        let editor = makeEditor(model)
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try ImageImportFixture.orientedPhoto(), forType: .init("public.jpeg"))
        XCTAssertTrue(editor.beginImageImport(from: board, isCamera: false))
        let session = try XCTUnwrap(model.imageImport)
        XCTAssertTrue(session.shouldRecognize)
        session.transcript = "📖訂正\r\n済み"
        session.selection = NSRange(location: 2, length: 6)
        try session.target.insert(XCTUnwrap(session.selectedText), canApply: { $0 == "abc" })
        XCTAssertEqual(editor.string, "a訂正\n済みc")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 6, length: 0))
    }

    func testDocumentImageKeepsLinkAndDoesNotCreateAttachmentsOrFetchRemoteImages() async throws {
        let root = try directory()
        let link = "![写真](a%20b.jpg)"
        try ImageImportFixture.orientedPhoto().write(to: root.appendingPathComponent("a b.jpg"))
        let model = MarkdownEditorModel()
        let editor = makeEditor(model, source: link + "end", url: root.appendingPathComponent("note.md"))
        XCTAssertNil(editor.beginImageImport(destination: "https://example.com/pic.jpg", insertionLocation: 0))
        await editor.beginImageImport(destination: "a%20b.jpg", insertionLocation: link.utf16.count)?.value
        let session = try XCTUnwrap(model.imageImport)
        XCTAssertTrue(session.shouldRecognize)
        try session.target.insert("本文", canApply: { _ in true })
        XCTAssertEqual(editor.string, link + "本文end")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["a b.jpg"])
    }

    func testStaleTargetRejectsAnotherPaneDocumentReadOnlyAndNormalizationChange() throws {
        let model = MarkdownEditorModel()
        let editor = makeEditor(model, source: "é")
        let target = try XCTUnwrap(ImageImportTarget(editor))
        let second = EditorTextView()
        second.string = editor.string
        model.connect(second, pane: .secondary)
        model.editorDidGainFocus(second)
        XCTAssertThrowsError(try target.insert("x", canApply: { _ in true }))
        XCTAssertEqual(second.string, "é")
        model.editorDidGainFocus(editor)
        editor.hoverDocumentContext = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/other.md"))
        XCTAssertThrowsError(try target.insert("x", canApply: { _ in true }))
        editor.hoverDocumentContext = DocumentContext(fileURL: nil)
        editor.isEditable = false
        XCTAssertThrowsError(try target.insert("x", canApply: { _ in true }))
        editor.isEditable = true
        XCTAssertThrowsError(try target.insert("x", canApply: { _ in false }))
        editor.string = "e\u{301}"
        XCTAssertThrowsError(try target.insert("x", canApply: { _ in true }))
        XCTAssertEqual(editor.string.utf16.count, 2)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        let newTarget = try XCTUnwrap(ImageImportTarget(editor))
        try newTarget.insert("x", canApply: { _ in true })
        XCTAssertEqual(editor.string, "éx")
    }

    func testCameraResumesAfterSaveAndStripsLocationMetadata() async throws {
        let root = try directory()
        let model = MarkdownEditorModel()
        let editor = makeEditor(model)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let photo = try ImageImportFixture.orientedPhoto()
        board.setData(photo, forType: .init("public.jpeg"))
        XCTAssertTrue(editor.beginImageImport(from: board, isCamera: true))
        let session = try XCTUnwrap(model.imageImport)
        XCTAssertFalse(session.shouldRecognize)
        board.clearContents()
        do {
            try await session.insertImages(canApply: { _ in true })
            XCTFail("Missing destination")
        } catch ImageResourceError.unsavedDocument {}
        XCTAssertEqual(editor.string, "abc")
        let url = root.appendingPathComponent("note.md")
        editor.hoverDocumentContext = DocumentContext(fileURL: url, attachmentDirectory: .images)
        session.target.didSave(to: url)
        try await session.insertImages(canApply: { _ in true })
        let image = try XCTUnwrap(MarkdownLinkSyntax.inlineLinks(in: editor.string).first)
        XCTAssertTrue(image.destination.hasPrefix("images/screenshot-"))
        let file = root.appendingPathComponent(image.destination)
        let original = try XCTUnwrap(CGImageSourceCreateWithData(photo as CFData, nil))
        let before = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any]
        XCTAssertNotNil(before?[kCGImagePropertyGPSDictionary])
        let saved = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let after = CGImageSourceCopyPropertiesAtIndex(saved, 0, nil) as? [CFString: Any]
        XCTAssertNil(after?[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(after?[kCGImagePropertyPixelWidth] as? Int, 32)
        XCTAssertEqual(after?[kCGImagePropertyPixelHeight] as? Int, 64)
    }

    func testScanPagesAreInsertedInOrderWithOneUndo() async throws {
        let root = try directory()
        let model = MarkdownEditorModel()
        let editor = makeEditor(model, url: root.appendingPathComponent("note.md"))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = editor
        editor.allowsUndo = true
        window.makeFirstResponder(editor)
        let source = try XCTUnwrap(ImageImportSource(data: ImageImportFixture.scan()))
        let session = ImageImportSession(source: source, target: try XCTUnwrap(ImageImportTarget(editor)), extractText: true)
        XCTAssertFalse(session.shouldRecognize)
        session.pages = [1, 0]
        try await session.insertImages(canApply: { _ in true })
        let links = MarkdownLinkSyntax.inlineLinks(in: editor.string)
        XCTAssertEqual(links.count, 2)
        for (index, link) in links.enumerated() {
            XCTAssertTrue(link.isImage)
            let url = root.appendingPathComponent(link.destination)
            let page = try XCTUnwrap(ImageImportSource(data: Data(contentsOf: url)))
            let pixels = try await page.image(at: 0, maxPixelSize: 16)
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: pixels).colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(color.redComponent, CGFloat(index), accuracy: 0.1)
        }
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "abc")
    }

    func testCancellationFailureAndLateLockLeaveOnlyPreexistingFile() async throws {
        let root = try directory()
        let model = MarkdownEditorModel()
        let editor = makeEditor(model, url: root.appendingPathComponent("note.md"))
        let assets = root.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
        try Data().write(to: assets.appendingPathComponent("existing.png"))
        let source = try XCTUnwrap(ImageImportSource(data: ImageImportFixture.orientedPhoto()))
        let session = ImageImportSession(source: source, target: try XCTUnwrap(ImageImportTarget(editor)), extractText: false)
        let task = Task { try await session.insertImages(canApply: { _ in true }) }
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        session.pages = [0, 1] // The second page fails after the first one has been saved.
        do {
            try await session.insertImages(canApply: { _ in true })
            XCTFail("Expected a page error")
        } catch ImageResourceError.invalidImage {}
        session.pages = [0]
        var checks = 0
        do {
            try await session.insertImages { _ in
                checks += 1
                return checks == 1
            }
            XCTFail("Expected an editability check before commit")
        } catch ImageInsertionError.documentChanged {}
        XCTAssertEqual(editor.string, "abc")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: assets.path), ["existing.png"])
    }

    func testRollbackKeepsAnExternalReplacementMadeBeforeCommit() async throws {
        let root = try directory()
        let model = MarkdownEditorModel()
        let editor = makeEditor(model, url: root.appendingPathComponent("note.md"))
        let source = try XCTUnwrap(ImageImportSource(data: ImageImportFixture.orientedPhoto()))
        let session = ImageImportSession(source: source, target: try XCTUnwrap(ImageImportTarget(editor)), extractText: false)
        let assets = root.appendingPathComponent("images")
        let external = Data("changed by another app".utf8)
        var replacement: URL?
        do {
            try await session.insertImages { _ in
                guard let file = try? FileManager.default.contentsOfDirectory(at: assets,
                    includingPropertiesForKeys: nil).first else { return true }
                replacement = file
                do { try external.write(to: file, options: .atomic) }
                catch { XCTFail(error.localizedDescription) }
                return false
            }
            XCTFail("Expected the edit to be rejected")
        } catch ImageInsertionError.documentChanged {}
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(replacement)), external)
        XCTAssertEqual(editor.string, "abc")
    }
}
