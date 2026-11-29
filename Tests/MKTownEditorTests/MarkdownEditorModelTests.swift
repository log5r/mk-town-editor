import AppKit
import Combine
import XCTest
@testable import MKTownEditor

@MainActor
final class MarkdownEditorModelTests: XCTestCase {
    func testPendingAnalysisRecognizesCurrentFencedAndIndentedCodeLines() {
        for source in ["```swift", "    code", "\tcode", "1. ```swift", "> ~~~swift"] {
            XCTAssertTrue(MarkdownEditingContext.isInCode(at: source.utf16.count, source: source,
                analysis: nil, allowsAnalysis: false), source)
        }
        XCTAssertFalse(MarkdownEditingContext.isInCode(at: 4, source: "text", analysis: nil, allowsAnalysis: false))
    }

    func testAnalyzedCodeBlockOwnsTheEndOfATextWithoutFinalNewline() {
        for source in ["```swift\nlet a", "    code", "text\n\n```\nopen"] {
            XCTAssertTrue(MarkdownEditingContext.isInCode(at: source.utf16.count, source: source,
                analysis: MarkdownAnalysis(source), allowsAnalysis: true), source)
        }
        XCTAssertFalse(MarkdownEditingContext.isInCode(at: 13, source: "```\ncode\n```\n",
            analysis: MarkdownAnalysis("```\ncode\n```\n"), allowsAnalysis: true))
        XCTAssertNil(MarkdownSymbolCompletion.edit(in: "```\nlet a = ", selection: NSRange(location: 12, length: 0),
                                                   typed: "`"))
    }

    func testSharedAnalysisDrivesRepeatedTableValidationAndRejectsStaleDialect() {
        let view = EditorTextView()
        view.string = "| A |\n| --- |\n| B |"
        let model = MarkdownEditorModel()
        model.connect(view)
        model.usesSharedAnalysis = true
        model.sharedSnapshot = DocumentSnapshot(source: view.sourceText)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        for _ in 0..<100 {
            XCTAssertTrue(model.canEditTable(.insertRow))
            XCTAssertTrue(model.canPresentTableGrid)
            _ = model.selectedTableAlignment
        }
        model.markdownDialect = .basic
        XCTAssertFalse(model.canEditTable(.insertRow))
        XCTAssertFalse(model.moveTableCell(backwards: false))
        model.markdownDialect = .extended
        view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
        XCTAssertFalse(model.canEditTable(.insertRow))
    }

    func testPendingAnalysisKeystrokesUseBoundedContextAndRespectCodeFences() {
        let view = EditorTextView()
        let model = MarkdownEditorModel()
        model.connect(view)
        model.usesSharedAnalysis = true
        for (source, expected) in [("- item", true), ("```\n- item", false)] {
            view.string = source
            view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            XCTAssertEqual(model.continueListOrQuote(), expected)
        }
        XCTAssertFalse(MarkdownEditingContext.isInCode(at: 3, source: "a\nb", analysis: nil, allowsAnalysis: false))
        XCTAssertTrue(MarkdownEditingContext.isInCode(at: 9_000, source: String(repeating: "x\n", count: 5_000),
            analysis: nil, allowsAnalysis: false))
    }

    func testViewUpdateDefersAndCoalescesPublicationWithoutDelayingSessionState() async {
        let model = MarkdownEditorModel()
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "abcdef"
        let published = expectation(description: "One deferred publication")
        published.assertForOverFulfill = true
        var updates = 0
        let observation = model.objectWillChange.sink {
            updates += 1
            published.fulfill()
        }
        model.beginViewUpdate()
        model.connect(view)
        model.beginViewUpdate()
        model.selectionDidChange(NSRange(location: 3, length: 0))
        model.endViewUpdate()
        XCTAssertTrue(model.hasActiveEditor)
        XCTAssertEqual(model.selectedRange.location, 3)
        XCTAssertTrue(model.textView === view)
        XCTAssertEqual(updates, 0)
        model.endViewUpdate()
        XCTAssertEqual(updates, 0)
        await fulfillment(of: [published], timeout: 2)
        XCTAssertEqual(updates, 1)
        withExtendedLifetime(observation) {}
    }

    func testDeferredPublicationPreservesReplacementEditorAndLatestNavigation() async {
        let model = MarkdownEditorModel()
        let old = NSTextView()
        old.string = "abcdef"
        let replacement = NSTextView()
        replacement.string = "xy"
        var updates = 0
        let published = expectation(description: "Latest state published")
        let observation = model.objectWillChange.sink {
            updates += 1
            published.fulfill()
        }
        model.beginViewUpdate()
        model.connect(old)
        old.setSelectedRange(NSRange(location: 5, length: 0))
        model.disconnect(old)
        model.connect(replacement)
        model.disconnect(old)
        model.endViewUpdate()
        XCTAssertEqual(model.selectedRange.location, 2)
        model.navigate(to: 1)
        XCTAssertEqual(updates, 0)
        await fulfillment(of: [published], timeout: 2)
        XCTAssertTrue(model.textView === replacement)
        XCTAssertTrue(model.hasActiveEditor)
        XCTAssertEqual(model.selectedRanges, [NSRange(location: 1, length: 0)])
        XCTAssertEqual(updates, 1)
        withExtendedLifetime(observation) {}
    }

    func testUnchangedSelectionAndConnectionDoNotPublish() {
        let model = MarkdownEditorModel()
        let view = NSTextView()
        model.connect(view)
        var updates = 0
        let observation = model.objectWillChange.sink { updates += 1 }
        model.selectionDidChange(model.selectedRanges)
        model.connect(view)
        XCTAssertEqual(updates, 0)
        withExtendedLifetime(observation) {}
    }

    func testNavigationFromPreviewWaitsForTheLastActivePane() {
        let model = MarkdownEditorModel()
        let source = "first\nsecond\nthird"
        let primary = NSTextView()
        let secondary = NSTextView()
        primary.string = source
        secondary.string = source
        model.connect(primary)
        model.connect(secondary, pane: .secondary)
        primary.setSelectedRange(NSRange(location: 1, length: 0))
        model.editorDidGainFocus(secondary)
        model.disconnect(secondary, pane: .secondary)
        model.disconnect(primary)

        let destination = NSRange(location: 13, length: 5)
        model.selectAndReveal(destination)
        model.connect(primary)
        XCTAssertEqual(primary.selectedRange(), NSRange(location: 1, length: 0))
        model.connect(secondary, pane: .secondary)
        XCTAssertTrue(model.textView === secondary)
        XCTAssertEqual(secondary.selectedRange(), destination)
        XCTAssertEqual(model.selectedRange, destination)
    }

    func testScrollCallbackAndViewportPublicationAreDeferred() async {
        let model = MarkdownEditorModel()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
        view.string = String(repeating: "line\n", count: 100)
        scroll.documentView = view
        model.connect(view)
        let coordinator = MarkdownTextEditor.Coordinator(text: .constant(view.string), model: model)
        coordinator.textView = view
        coordinator.scrollView = scroll
        let callback = expectation(description: "Deferred preview navigation")
        let published = expectation(description: "Deferred viewport")
        var callbacks = 0
        var updates = 0
        coordinator.onVisibleSourceChange = { _ in
            callbacks += 1
            callback.fulfill()
        }
        var modelUpdates = 0
        let observation = model.viewportState.objectWillChange.sink {
            updates += 1
            published.fulfill()
        }
        let modelObservation = model.objectWillChange.sink { modelUpdates += 1 }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        let notification = Notification(name: NSView.boundsDidChangeNotification,
                                        object: scroll.contentView)
        coordinator.clipViewBoundsDidChange(notification)
        coordinator.clipViewBoundsDidChange(notification)
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(callbacks, 0)
        await fulfillment(of: [callback, published], timeout: 2)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(modelUpdates, 0, "Scrolling must not invalidate views observing the editor model")
        XCTAssertGreaterThan(model.viewportState.viewport.topFraction, 0)
        withExtendedLifetime((observation, modelObservation)) {}
    }

    func testDismantledEditorCannotDeliverPendingScrollCallback() async {
        let model = MarkdownEditorModel()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
        view.string = "text"
        scroll.documentView = view
        model.connect(view)
        let coordinator = MarkdownTextEditor.Coordinator(text: .constant(view.string), model: model)
        coordinator.textView = view
        coordinator.scrollView = scroll
        let callback = expectation(description: "No retired editor callback")
        callback.isInverted = true
        coordinator.onVisibleSourceChange = { _ in callback.fulfill() }
        coordinator.clipViewBoundsDidChange(Notification(name: NSView.boundsDidChangeNotification,
                                                         object: scroll.contentView))
        var updates = 0
        let observation = model.objectWillChange.sink { updates += 1 }
        MarkdownTextEditor.dismantleNSView(scroll, coordinator: coordinator)
        XCTAssertEqual(updates, 0)
        XCTAssertFalse(model.hasActiveEditor)
        await fulfillment(of: [callback], timeout: 0.1)
        XCTAssertEqual(updates, 1)
        withExtendedLifetime(observation) {}
    }

    func testSectionActionsUseCurrentSnapshotAndUndoEachSubtreeEdit() throws {
        let source = "# A🙂\r\n## Child\r\nbody\r\n\r\n# B\r\nend"
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = source
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        defer { window.orderOut(nil) }
        let model = MarkdownEditorModel()
        model.connect(view)
        let snapshot = DocumentSnapshot(source: source)

        model.moveSection(at: 0, direction: .down, snapshot: snapshot, dialect: .extended)
        XCTAssertEqual(view.string, "# B\r\nend\r\n\r\n# A🙂\r\n## Child\r\nbody")
        XCTAssertEqual(view.selectedRange().location, (view.string as NSString).range(of: "# A🙂").location)
        view.undoManager?.undo()
        XCTAssertEqual(view.string, source)

        model.changeSectionLevel(at: 0, by: 1, snapshot: snapshot, dialect: .extended)
        XCTAssertEqual(view.string, "## A🙂\r\n### Child\r\nbody\r\n\r\n# B\r\nend")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, source)
    }

    func testSectionActionsRejectMissingOrStaleSnapshotsWithoutEditing() {
        let source = "# A\nbody\n# B\nend"
        let view = ChangeCountingTextView()
        view.string = source
        let model = MarkdownEditorModel()
        model.connect(view)
        let stale = DocumentSnapshot(source: "# Old\n# B")
        for snapshot in [nil, stale] {
            model.moveSection(at: 0, direction: .down, snapshot: snapshot, dialect: .extended)
            model.changeSectionLevel(at: 0, by: 1, snapshot: snapshot, dialect: .extended)
        }
        // The first command changes the text; its captured menu snapshot must
        // become unusable immediately, even before SwiftUI rebuilds the menu.
        let current = DocumentSnapshot(source: source)
        model.moveSection(at: 0, direction: .down, snapshot: current, dialect: .extended)
        let moved = view.string
        XCTAssertNotEqual(moved, source)
        XCTAssertEqual(view.changeRequests, 1)
        model.changeSectionLevel(at: 0, by: 1, snapshot: current, dialect: .extended)
        model.moveSection(at: 0, direction: .up, snapshot: current, dialect: .extended)
        XCTAssertEqual(view.string, moved)
        XCTAssertEqual(view.changeRequests, 1)
    }

    func testSectionActionsRejectPreviousBasicDialectOutlineInsideFrontMatter() throws {
        let source = "---\n# Hidden\nkey: value\n---\n# Visible\nbody\n# Next\nend"
        let previous = DocumentSnapshot(source: source, dialect: .basic)
        let current = DocumentSnapshot(source: source, dialect: .extended)
        let hidden = (source as NSString).range(of: "# Hidden").location
        XCTAssertTrue(previous.outlineEntries.contains { $0.sourceRange.location == hidden })
        XCTAssertFalse(current.outlineEntries.contains { $0.sourceRange.location == hidden })
        for move in [true, false] {
            let view = ChangeCountingTextView()
            view.string = source
            let model = MarkdownEditorModel()
            model.connect(view)
            if move {
                model.moveSection(at: hidden, direction: .down, snapshot: previous, dialect: .extended)
            } else {
                model.changeSectionLevel(at: hidden, by: 1, snapshot: previous, dialect: .extended)
            }
            XCTAssertEqual(view.string, source)
            XCTAssertEqual(view.changeRequests, 0)
        }
    }

    func testSectionActionsRejectPreviousExtendedDialectAndAcceptCurrentBasicSnapshot() {
        let source = "# First\nbody\n# Next\nend"
        let previous = DocumentSnapshot(source: source, dialect: .extended)
        let current = DocumentSnapshot(source: source, dialect: .basic)
        for move in [true, false] {
            let view = ChangeCountingTextView()
            view.string = source
            let model = MarkdownEditorModel()
            model.connect(view)
            if move {
                model.moveSection(at: 0, direction: .down, snapshot: previous, dialect: .basic)
            } else {
                model.changeSectionLevel(at: 0, by: 1, snapshot: previous, dialect: .basic)
            }
            XCTAssertEqual(view.string, source)
            XCTAssertEqual(view.changeRequests, 0)
            if move {
                model.moveSection(at: 0, direction: .down, snapshot: current, dialect: .basic)
                XCTAssertEqual(view.string, "# Next\nend\n# First\nbody")
            } else {
                model.changeSectionLevel(at: 0, by: 1, snapshot: current, dialect: .basic)
                XCTAssertEqual(view.string, "## First\nbody\n# Next\nend")
            }
            XCTAssertEqual(view.changeRequests, 1)
        }
    }

    func testSectionActionsRespectReadOnlyAndMarkedTextGuards() {
        let source = "# A\n# B"
        let snapshot = DocumentSnapshot(source: source)
        for view in [NSTextView(), MarkedTextView()] {
            view.string = source
            if !(view is MarkedTextView) { view.isEditable = false }
            let model = MarkdownEditorModel()
            model.connect(view)
            model.moveSection(at: 0, direction: .down, snapshot: snapshot, dialect: .extended)
            model.changeSectionLevel(at: 0, by: 1, snapshot: snapshot, dialect: .extended)
            XCTAssertEqual(view.string, source)
        }
    }

    func testReadOnlyEditorAllowsSelectionCopyAndFindWhileRejectingEditingCommands() {
        let source = "alpha beta alpha"
        let view = EditorTextView()
        let model = MarkdownEditorModel()
        view.string = source
        view.isRichText = false
        view.updateEditorEditability(false)
        view.isSelectable = true
        model.connect(view)
        view.commandModel = model
        let selection = NSRange(location: 0, length: 5)
        view.setSelectedRange(selection)

        let copyBoard = NSPasteboard.withUniqueName()
        defer { copyBoard.releaseGlobally() }
        XCTAssertTrue(view.writeSelection(to: copyBoard, types: view.writablePasteboardTypes))
        XCTAssertEqual(copyBoard.string(forType: .string), "alpha")
        XCTAssertTrue(EditorCommand.find.canExecute(in: model))
        XCTAssertFalse(EditorCommand.bold.canExecute(in: model))
        EditorCommand.bold.perform(on: model)
        model.apply(.bold)
        XCTAssertFalse(model.applyRegexEdit(MarkdownEdit(range: selection, replacement: "replacement",
                                                        selection: selection), expectedSource: source))
        XCTAssertFalse(model.applyCollaborativeText("peer edit", expectedSource: source))
        XCTAssertEqual(view.string, source)

        model.navigate(to: 6)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
    }

    func testReadOnlyEditorRejectsTypingCompositionAndPasteUntilEditingIsAllowed() {
        let source = "参照用"
        let view = EditorTextView()
        view.string = source
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        let inputRange = NSRange(location: NSNotFound, length: 0)
        let pasteBoard = NSPasteboard.withUniqueName()
        defer { pasteBoard.releaseGlobally() }
        pasteBoard.clearContents()
        pasteBoard.setData(Data([0x89]), forType: .png)
        pasteBoard.setString("a\r\nb", forType: .string)
        view.imagePasteboard = pasteBoard
        var pastedImage = false
        view.onImagePaste = { _ in pastedImage = true }

        view.updateEditorEditability(false)
        view.insertText("入力", replacementRange: inputRange)
        view.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                           replacementRange: inputRange)
        XCTAssertFalse(view.hasMarkedText())
        view.insertNewline(nil)
        view.insertTab(nil)
        view.deleteBackward(nil)
        view.paste(nil)
        view.pastePreservingNewlines()
        XCTAssertFalse(view.readSelection(from: pasteBoard, type: .string))
        XCTAssertFalse(pastedImage)
        XCTAssertEqual(view.string, source)

        view.updateEditorEditability(true)
        view.insertText("再開", replacementRange: inputRange)
        XCTAssertEqual(view.string, "参照用再開")
        view.paste(nil)
        XCTAssertTrue(pastedImage)
    }

    func testImageDropCannotCompleteAfterEditorBecomesReadOnly() {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "参照用"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = URL(fileURLWithPath: "/tmp/dragged-image.png")
        XCTAssertTrue(board.writeObjects([image as NSURL]))
        let drag = EditorImageDrag(pasteboard: board)
        var droppedImages: [URL] = []
        view.onImageDrop = { url, _ in droppedImages.append(url) }

        XCTAssertEqual(view.draggingEntered(drag), .copy)
        view.updateEditorEditability(false)
        XCTAssertEqual(view.draggingUpdated(drag), [])
        XCTAssertFalse(view.performDragOperation(drag))
        XCTAssertTrue(droppedImages.isEmpty)
        XCTAssertEqual(view.draggingEntered(drag), [])
        XCTAssertEqual(view.string, "参照用")
    }

    func testSelectionExpandsThroughLinkParagraphAndSectionThenShrinks() {
        let source = "# Guide\n\nSee [site](https://example.com).\n\n# Next"
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = source
        let model = MarkdownEditorModel()
        model.connect(view)
        let caret = (source as NSString).range(of: "site").location + 1
        view.setSelectedRange(NSRange(location: caret, length: 0))

        model.expandSelection()
        XCTAssertEqual((source as NSString).substring(with: view.selectedRange()),
            "[site](https://example.com)")
        model.expandSelection()
        XCTAssertTrue((source as NSString).substring(with: view.selectedRange()).hasPrefix("See "))
        model.expandSelection()
        XCTAssertTrue((source as NSString).substring(with: view.selectedRange()).hasPrefix("# Guide"))
        model.shrinkSelection()
        XCTAssertTrue((source as NSString).substring(with: view.selectedRange()).hasPrefix("See "))
        model.shrinkSelection()
        XCTAssertEqual((source as NSString).substring(with: view.selectedRange()),
            "[site](https://example.com)")
        model.shrinkSelection()
        XCTAssertEqual(view.selectedRange(), NSRange(location: caret, length: 0))
    }

    func testSelectionExpansionIncludesNestedListItemButNotNextSibling() {
        let source = "- 親\n  - 子\n- 次"
        let location = (source as NSString).range(of: "親").location
        let next = try! XCTUnwrap(MarkdownSelectionExpansion.next(in: source,
            selection: NSRange(location: location, length: 0)))
        XCTAssertEqual((source as NSString).substring(with: next), "- 親\n  - 子\n")
    }

    func testSelectionExpansionIgnoresLinkSyntaxInsideCodeSpan() {
        let source = "`[literal](target)` and [real](target)"
        let location = (source as NSString).range(of: "literal").location
        let next = try! XCTUnwrap(MarkdownSelectionExpansion.next(in: source,
            selection: NSRange(location: location, length: 0)))
        XCTAssertNotEqual((source as NSString).substring(with: next), "[literal](target)")
    }

    func testHeadingAndCodeFoldsHideOnlyFollowingContent() {
        let source = "# 親\n本文\n## 子\n内容\n# 次\n```swift\nlet x = 1\n```\n後"
        let parent = try! XCTUnwrap(MarkdownFoldPlan.at(0, in: source))
        XCTAssertEqual((source as NSString).substring(with: parent.hiddenRange),
            "本文\n## 子\n内容\n")
        let codeLocation = (source as NSString).range(of: "let x").location
        let code = try! XCTUnwrap(MarkdownFoldPlan.at(codeLocation, in: source))
        XCTAssertEqual((source as NSString).substring(with: code.hiddenRange),
            "let x = 1\n```\n")
        XCTAssertEqual(code.headerLocation, (source as NSString).range(of: "```swift").location)
    }

    func testFoldChangesGlyphsWithoutChangingSourceAndNavigationExpands() {
        let source = "# 見出し\n隠す本文\n# 次"
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = source
        view.layoutManager?.delegate = view
        let model = MarkdownEditorModel()
        model.connect(view)
        let manager = try! XCTUnwrap(view.layoutManager)
        let container = try! XCTUnwrap(view.textContainer)
        manager.ensureLayout(for: container)
        let expandedHeight = manager.usedRect(for: container).height
        view.setSelectedRange(NSRange(location: 0, length: 0))
        model.toggleFold()
        XCTAssertEqual(view.foldedPlans.count, 1)
        XCTAssertEqual(view.string, source)
        let hidden = (source as NSString).range(of: "隠す本文").location
        manager.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: (source as NSString).length))
        let glyph = manager.glyphIndexForCharacter(at: hidden)
        XCTAssertTrue(manager.propertyForGlyph(at: glyph).contains(.null))
        manager.ensureLayout(for: container)
        XCTAssertLessThan(manager.usedRect(for: container).height, expandedHeight)
        model.navigate(to: hidden)
        XCTAssertTrue(view.foldedPlans.isEmpty)
        XCTAssertEqual(view.selectedRange().location, hidden)
    }

    func testSnippetReplacesTriggerAndTabsThroughEditedPlaceholders() {
        let snippet = EditorSnippet(trigger: "sig", template: "${2:名前}、${1:🙂}より$0")
        let plan = try! XCTUnwrap(MarkdownSnippetPlan.make(snippet, in: "sig",
            selection: NSRange(location: 3, length: 0)))
        let expanded = plan.edit.applying(to: "sig")
        XCTAssertEqual(expanded, "名前、🙂より")
        XCTAssertEqual((expanded as NSString).substring(with: plan.edit.selection), "🙂")
        XCTAssertEqual(plan.placeholders.map { (expanded as NSString).substring(with: $0) },
            ["🙂", "名前"])
        let embedded = try! XCTUnwrap(MarkdownSnippetPlan.make(snippet, in: "prefixsig",
            selection: NSRange(location: 9, length: 0)))
        XCTAssertEqual(embedded.edit.range, NSRange(location: 9, length: 0))

        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "sig"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.commandModel = model
        view.setSelectedRange(NSRange(location: 3, length: 0))
        XCTAssertTrue(model.insertSnippet(snippet))
        let chosen = view.selectedRange()
        view.textStorage?.replaceCharacters(in: chosen, with: "山田太郎")
        view.setSelectedRange(NSRange(location: chosen.location + 4, length: 0))
        view.insertTab(nil)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "名前")
        view.insertTab(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: (view.string as NSString).length, length: 0))
        XCTAssertEqual(view.string, "名前、山田太郎より")
    }

    func testTabExpandsConfiguredSnippetTrigger() {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "sig"
        let model = MarkdownEditorModel()
        model.connect(view)
        model.snippets = [EditorSnippet(trigger: "sig", template: "${1:名前}$0")]
        view.commandModel = model
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertTab(nil)
        XCTAssertEqual(view.string, "名前")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 2))
    }

    func testRestoredSelectionIsClampedToCurrentDocument() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "short"
        let model = MarkdownEditorModel()
        model.restorePosition(selection: NSRange(location: 40, length: 10),
                              scrollX: 20, scrollY: 120)
        model.connect(view)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 5, length: 0))
        XCTAssertEqual(model.scrollOrigin.y, 120)
        XCTAssertEqual(model.scrollOrigin.x, 20)
        model.restorePosition(selection: NSRange(location: 1, length: 3), scrollY: 0)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 3))
    }

    func testRejectedEditDoesNotChangeTextOrSelection() {
        let view = RejectingTextView()
        view.string = "hello"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 1, length: 2))

        model.apply(.bold)

        XCTAssertEqual(view.string, "hello")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 2))
    }

    func testMarkedTextDoesNotChangeDuringComposition() {
        let view = MarkedTextView()
        view.string = "日本語"
        let model = MarkdownEditorModel()
        model.connect(view)

        model.apply(.bold)

        XCTAssertEqual(view.string, "日本語")
    }

    func testConsecutiveCommandsUndoIndividually() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "hello"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        // A test host app keeps the automatic event group open until the test returns,
        // so each command gets an explicit group like one toolbar click.
        let undo = ExplicitEventUndoProvider()
        window.delegate = undo
        window.contentView = view
        window.makeFirstResponder(view)
        defer { window.orderOut(nil) }
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 0, length: 5))
        XCTAssertIdentical(view.undoManager, undo.manager)

        undo.event { model.apply(.bold) }
        XCTAssertEqual(view.string, "**hello**")
        undo.event { model.apply(.italic) }
        XCTAssertEqual(view.string, "**_hello_**")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "**hello**")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "hello")
    }

    func testConfiguredLineSortPreviewsSelectionAndCanBeUndoneOnce() throws {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        let source = "前\n項目,番号\n甲,10\n乙,2\n後"
        view.string = source
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        let undo = ExplicitEventUndoProvider()
        window.delegate = undo
        window.contentView = view
        window.makeFirstResponder(view)
        defer { window.orderOut(nil) }
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange((source as NSString).range(of: "項目,番号\n甲,10\n乙,2\n"))

        EditorCommand.sortLinesWithOptions.perform(on: model)
        let draft = try XCTUnwrap(model.lineSortDraft)
        XCTAssertEqual(draft.sample, ["項目,番号", "甲,10", "乙,2"])
        XCTAssertEqual(view.string, source)
        let options = EditorLineSortOptions(key: .column(separator: ",", number: 2),
                                            numeric: true, keepsFirstLine: true)
        let edit = try MarkdownFormatter.lineOperationEdit(.sort(options), in: draft.source,
                                                           selection: draft.selection)
        undo.event { XCTAssertTrue(model.commitLineSort(edit, draft: draft)) }
        XCTAssertEqual(view.string, "前\n項目,番号\n乙,2\n甲,10\n後")

        view.undoManager?.undo()
        XCTAssertEqual(view.string, source)
        XCTAssertFalse(undo.manager.canUndo)
    }

    func testConfiguredLineSortRejectsStaleDraft() throws {
        let model = MarkdownEditorModel()
        let view = NSTextView()
        view.string = "b\na"
        model.connect(view)
        model.presentLineSortOptions()
        let draft = try XCTUnwrap(model.lineSortDraft)

        let edit = try MarkdownFormatter.lineOperationEdit(.sortAscending, in: draft.source,
                                                           selection: draft.selection)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertFalse(model.commitLineSort(edit, draft: draft))
        view.setSelectedRange(draft.selection)
        view.string = "c\na"
        XCTAssertFalse(model.commitLineSort(edit, draft: draft))
        XCTAssertEqual(view.string, "c\na")
    }

    func testFootnoteInsertionMovesCaretToDefinitionAndUndoesTogether() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "Text"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 4, length: 0))

        XCTAssertTrue(model.insertFootnote())
        XCTAssertEqual(view.string, "Text[^fn1]\n\n[^fn1]: ")
        XCTAssertEqual(view.selectedRange().location, (view.string as NSString).length)
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "Text")
    }

    func testToggleRemovesFormattingAndUndoRestoresMarkersAndSelection() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "**word**"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 2, length: 4))

        model.apply(.bold)
        XCTAssertEqual(view.string, "word")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 4))
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "**word**")
    }

    func testTaskCompletionCommandIsUndoable() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "- [ ] first\n- [x] second"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))

        model.toggleTaskCompletion()
        XCTAssertEqual(view.string, "- [x] first\n- [x] second")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "- [ ] first\n- [x] second")
    }

    func testPreviewTaskActionPreservesSourceSelectionAndFocus() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.string = "- [ ] first\n- [ ] second"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 22, length: 0))

        model.toggleTask(at: 0)

        XCTAssertEqual(view.string, "- [x] first\n- [ ] second")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 22, length: 0))
    }

    func testCodeBlockCommandIsUndoable() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "print(1)"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 0, length: 8))

        model.apply(.codeBlock(language: .swift))
        XCTAssertEqual(view.string, "```swift\nprint(1)\n```")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "print(1)")
    }

    func testLinkDialogEditsExistingLinkAndUndoRestoresIt() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "before [old](url \"title\") after"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "old").location, length: 0))

        model.presentLinkEditor()
        XCTAssertEqual(model.linkDraft?.label, "old")
        XCTAssertEqual(model.linkDraft?.destination, "url")
        XCTAssertEqual(model.linkDraft?.title, "title")
        XCTAssertTrue(model.commitLink(label: "new", destination: "path (one)", title: "next"))
        XCTAssertNil(model.linkDraft)
        XCTAssertEqual(view.string, "before [new](path%20\\(one\\) \"next\") after")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "before [old](url \"title\") after")
    }

    func testLinkDialogRejectsStaleSourceWithoutChangingText() {
        let view = NSTextView()
        view.string = "[old](url)"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        model.presentLinkEditor()
        view.string = "[changed](url)"

        XCTAssertFalse(model.commitLink(label: "new", destination: "next", title: ""))
        XCTAssertEqual(view.string, "[changed](url)")
    }

    func testDisconnectAndReconnectRestoreSelectionWithoutKeepingOldView() {
        let oldView = NSTextView()
        oldView.string = "前🙂後"
        let model = MarkdownEditorModel()
        model.connect(oldView)
        oldView.setSelectedRange(NSRange(location: 1, length: 2))
        model.selectionDidChange(oldView.selectedRange())
        model.disconnect(oldView)
        XCTAssertNil(model.textView)

        let newView = NSTextView()
        newView.string = oldView.string
        model.connect(newView)
        model.disconnect(oldView)

        XCTAssertTrue(model.textView === newView)
        XCTAssertEqual(newView.selectedRange(), NSRange(location: 1, length: 2))
    }

    func testViewModeTransitionIgnoresSelectionResetDuringRemoval() {
        let model = MarkdownEditorModel()
        let source = "alpha beta alpha"
        let oldView = NSTextView()
        oldView.string = source
        model.connect(oldView)
        let selection = NSRange(location: 6, length: 4)
        oldView.setSelectedRange(selection)
        model.selectionDidChange(selection)

        model.prepareForViewTransition()
        oldView.setSelectedRange(NSRange(location: 0, length: 0))
        model.selectionDidChange(oldView.selectedRange())
        model.disconnect(oldView)

        let replacement = NSTextView()
        replacement.string = source
        model.connect(replacement)
        XCTAssertEqual(model.selectedRange, selection)
        XCTAssertEqual(replacement.selectedRange(), selection)
    }

    func testReconnectClampsSelectionAfterExternalTextChange() {
        let view = NSTextView()
        view.string = "long text"
        let model = MarkdownEditorModel()
        model.connect(view)
        view.setSelectedRange(NSRange(location: 5, length: 4))
        model.disconnect(view)

        let replacement = NSTextView()
        replacement.string = "短"
        model.connect(replacement)

        XCTAssertEqual(replacement.selectedRange(), NSRange(location: 1, length: 0))
    }

    func testNavigationInPreviewModeIsRestoredWhenEditorReconnects() {
        let model = MarkdownEditorModel()
        let text = (0..<80).map { "line \($0)" }.joined(separator: "\n")
        model.navigate(to: (text as NSString).length)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 1_200))
        view.string = text
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scrollView.documentView = view
        model.connect(view, scrollView: scrollView)

        XCTAssertEqual(view.selectedRange(), NSRange(location: (text as NSString).length, length: 0))
        XCTAssertEqual(model.selectedRange, view.selectedRange())
        XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, 0)
    }

    func testNavigationInEditorMovesCaretWithoutChangingSourceOrUndo() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        view.string = "first\nsecond"
        let model = MarkdownEditorModel()
        model.connect(view)

        model.navigate(to: 6)

        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertEqual(view.string, "first\nsecond")
        XCTAssertFalse(view.undoManager?.canUndo ?? false)
    }

    func testFocusRestoresOnlyForCurrentEditorView() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let model = MarkdownEditorModel()
        model.connect(view)
        model.disconnect(view)
        XCTAssertTrue(model.shouldRestoreFocus)

        let replacement = NSTextView(frame: view.frame)
        window.contentView = replacement
        model.connect(replacement)
        model.restoreFocusIfNeeded(view)
        XCTAssertFalse(window.firstResponder === view)
        model.restoreFocusIfNeeded(replacement)
        XCTAssertTrue(window.firstResponder === replacement)
    }

    func testReconnectRestoresScrollPosition() {
        let model = MarkdownEditorModel()
        let oldView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 1_000))
        let oldScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        oldScrollView.documentView = oldView
        model.connect(oldView, scrollView: oldScrollView)
        oldScrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        model.disconnect(oldView, scrollView: oldScrollView)

        let newView = NSTextView(frame: oldView.frame)
        let newScrollView = NSScrollView(frame: oldScrollView.frame)
        newScrollView.documentView = newView
        model.connect(newView, scrollView: newScrollView)

        XCTAssertEqual(newScrollView.contentView.bounds.origin.y, 200)
    }

    func testFocusStateSurvivesViewRemovalBeforeDisconnect() {
        let model = MarkdownEditorModel()
        let view = NSTextView()
        model.connect(view)
        model.editorDidGainFocus(view)

        model.disconnect(view)

        XCTAssertTrue(model.shouldRestoreFocus)
    }

    func testPlainTextHeadingCommandDoesNotCreateAnEdit() {
        let view = ChangeCountingTextView()
        view.string = "本文"
        let model = MarkdownEditorModel()
        model.connect(view)

        model.apply(.heading(level: 0))

        XCTAssertEqual(view.string, "本文")
        XCTAssertEqual(view.changeRequests, 0)
    }
}

@MainActor
private final class EditorImageDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation: NSPoint = .zero
    let draggedImageLocation: NSPoint = .zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

/// Supplies an undo manager whose groups close at explicit event boundaries.
@MainActor
final class ExplicitEventUndoProvider: NSObject, NSWindowDelegate {
    let manager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        manager
    }

    func event(_ body: () -> Void) {
        manager.beginUndoGrouping()
        body()
        manager.endUndoGrouping()
    }
}

private final class RejectingTextView: NSTextView {
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        false
    }
}

private final class MarkedTextView: NSTextView {
    override func hasMarkedText() -> Bool {
        true
    }
}

private final class ChangeCountingTextView: NSTextView {
    var changeRequests = 0

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        changeRequests += 1
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }
}
