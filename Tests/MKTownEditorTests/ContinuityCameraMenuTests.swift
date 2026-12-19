import AppKit
import XCTest
@testable import MKTownEditor

@MainActor
final class ContinuityCameraMenuTests: XCTestCase {
    func testEditMenuKeepsNativeCameraItemWhenSwiftUIRebuildsCommands() throws {
        let main = NSMenu()
        let edit = NSMenu()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        func rebuild() {
            edit.removeAllItems()
            edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            edit.addItem(withTitle: ContinuityCameraMenu.title, action: nil, keyEquivalent: "")
        }
        rebuild()
        let installer = ContinuityCameraMenu()
        installer.install(in: main)
        let original = try XCTUnwrap(edit.items.last)
        XCTAssertEqual(original.identifier, NSMenuItem.importFromDeviceIdentifier)
        XCTAssertTrue(original.toolTip?.contains("Bluetooth") == true)
        withExtendedLifetime(installer) {
            rebuild()
            XCTAssertEqual(edit.numberOfItems, 2)
            XCTAssertTrue(edit.items.last === original)
        }

        // In the Xcode application host, also check the real SwiftUI menu and AppKit submenu.
        if Bundle.main.bundleIdentifier == "com.mktown.editor" {
            let menu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first(where: {
                $0.items.contains { $0.action == #selector(NSText.paste(_:)) }
            }))
            menu.delegate?.menuNeedsUpdate?(menu)
            let items = menu.items.filter { $0.identifier == NSMenuItem.importFromDeviceIdentifier }
            XCTAssertEqual(items.count, 1)
            XCTAssertNotNil(items.first?.submenu)
            XCTAssertNotNil(menu.item(withTitle: String(localized: "連係カメラの利用条件…")))
            XCTAssertNotNil(menu.item(withTitle: String(localized: "クリップボードの画像からテキストを取り出す…")))
        }
    }

    func testCameraRequestPreservesInitialPositionAndDeclinesConcurrentImports() throws {
        let model = MarkdownEditorModel()
        let editor = EditorTextView()
        editor.string = "abc"
        editor.commandModel = model
        model.connect(editor)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try ImageImportFixture.scan(), forType: .pdf)
        XCTAssertTrue(editor.validRequestor(forSendType: nil, returnType: .pdf) as? EditorTextView === editor)
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        XCTAssertTrue(editor.readSelection(from: board))
        let capture = try XCTUnwrap(model.imageImport)
        XCTAssertEqual(capture.pages, [0, 1])
        XCTAssertFalse(capture.shouldRecognize)
        XCTAssertNil(editor.validRequestor(forSendType: nil, returnType: .png))
        XCTAssertFalse(editor.readSelection(from: board))
        try capture.target.insert("OCR", canApply: { _ in true })
        XCTAssertEqual(editor.string, "aOCRbc")
    }

    func testCameraRechecksEditabilityAndRejectsAChangedDocument() throws {
        let model = MarkdownEditorModel()
        let editor = EditorTextView()
        editor.commandModel = model
        model.connect(editor)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let jpeg = NSPasteboard.PasteboardType("public.jpeg")
        board.setData(try ImageImportFixture.orientedPhoto(), forType: jpeg)
        XCTAssertNotNil(editor.validRequestor(forSendType: nil, returnType: jpeg))
        editor.isEditable = false
        XCTAssertFalse(editor.readSelection(from: board))
        XCTAssertNil(editor.validRequestor(forSendType: nil, returnType: .tiff))
        XCTAssertNil(model.imageImport)
        editor.isEditable = true
        XCTAssertNotNil(editor.validRequestor(forSendType: nil, returnType: jpeg))
        editor.string = "changed during capture"
        XCTAssertTrue(editor.readSelection(from: board))
        let capture = try XCTUnwrap(model.imageImport)
        XCTAssertThrowsError(try capture.target.insert("OCR", canApply: { _ in true }))
        XCTAssertEqual(editor.string, "changed during capture")
    }

    func testContextTargetsOnlyVisibleLocalImagesAndPreservesWidth() throws {
        let model = MarkdownEditorModel()
        let editor = EditorTextView()
        let local = "📷 ![photo](assets/a.png){width=320px}"
        editor.string = local + " tail\n![ref][img]\n\n[img]: b.jpg\n\n![remote](https://example.com/test.jpg)\n" +
            "`![code](c.jpg)`\n<!-- ![hidden](h.jpg) -->"
        editor.commandModel = model
        editor.hoverDocumentContext = DocumentContext(fileURL: URL(fileURLWithPath: "/tmp/test.md"))
        model.connect(editor)
        let title = String(localized: "この画像からテキストを取り出す…")
        func item(at word: String) -> NSMenuItem? {
            let location = (editor.string as NSString).range(of: word).location
            return editor.makeMarkdownMenu(baseMenu: nil, at: location).item(withTitle: title)
        }
        let itemOnWidth = try XCTUnwrap(item(at: "width"))
        XCTAssertTrue(editor.validateMenuItem(itemOnWidth))
        XCTAssertNotNil(item(at: "photo"))
        XCTAssertNotNil(item(at: "ref"))
        for text in ["tail", "remote", "code", "hidden"] { XCTAssertNil(item(at: text), text) }
        let image = try XCTUnwrap(MarkdownImageLayout.image(at: 4, in: local, references: [:]))
        XCTAssertEqual(NSMaxRange(image.range), local.utf16.count)
        editor.isEditable = false
        XCTAssertFalse(editor.validateMenuItem(itemOnWidth))
    }
}
