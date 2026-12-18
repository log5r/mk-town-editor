import AppKit
import SwiftUI
import XCTest
@testable import MKTownEditor

@MainActor
final class EditorScrollClippingTests: XCTestCase {
    func testPreviewFollowsSourceWithoutReplacingRootView() async throws {
        let source = (1...100).map { "## Heading \($0)" }.joined(separator: "\n\n")
        let navigation = PreviewNavigation()
        let host = NSHostingView(rootView: MarkdownPreview(markdown: source,
            documentContext: DocumentContext(fileURL: nil), snapshot: DocumentSnapshot(source: source),
            usesSharedAnalysis: true, navigation: navigation, onVisibleBlockChange: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func findScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { findScroll(in: $0) }.first
        }
        let scroll = try XCTUnwrap(findScroll(in: host))
        for location in [source.utf16.count, 0] {
            navigation.move(to: location, source: source)
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                if (scroll.contentView.bounds.minY > 100) == (location > 0) { break }
            }
            XCTAssertEqual(scroll.contentView.bounds.minY > 100, location > 0)
        }
    }

    func testPlainPreviewUpdatesLineBreakPreferenceWithUnchangedSourceAndSnapshot() throws {
        let source = "first\nsecond"
        let snapshot = DocumentSnapshot(source: source)
        func preview(_ enabled: Bool) -> MarkdownPreview {
            MarkdownPreview(markdown: source,
                documentContext: DocumentContext(fileURL: nil, preservesSoftLineBreaks: enabled),
                snapshot: snapshot, usesSharedAnalysis: true)
        }
        let host = NSHostingView(rootView: preview(false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        for enabled in [false, true, false] {
            host.rootView = preview(enabled)
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(findTextScrollView(in: host))
            let text = try XCTUnwrap(scroll.documentView as? NSTextView)
            XCTAssertEqual(text.string, enabled ? "first\nsecond" : "first second")
        }
        XCTAssertEqual(snapshot.source, source)
    }

    func testEmbeddedPreviewUpdatesLineBreaksWithoutReloadingSource() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/embed-line-breaks-\(UUID().uuidString)")
        let document = root.appendingPathComponent("main.md")
        let embedded = root.appendingPathComponent("note.md")
        let reference = try XCTUnwrap(WorkspaceDocumentEmbed.reference(in: "![[note]]"))
        var loads = 0
        func preview(_ enabled: Bool) -> WorkspaceEmbeddedDocumentView {
            WorkspaceEmbeddedDocumentView(reference: reference, documentURL: document,
                documents: [document, embedded], diskRevision: 0, loadOpenBuffers: { _ in
                    loads += 1
                    return [embedded: Data("first\nsecond\nthird".utf8)]
                }, onOpen: nil, preservesSoftLineBreaks: enabled)
        }
        let host = NSHostingView(rootView: preview(false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        for _ in 0..<100 where loads == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let joinedHeight = host.fittingSize.height
        host.rootView = preview(true)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, joinedHeight + 10)
        host.rootView = preview(false)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize.height, joinedHeight, accuracy: 0.5)
        XCTAssertEqual(loads, 1, "Changing a display preference must reuse the loaded analysis")
    }

    func testSourceEditorClipsRulerAndBackgroundAtPaneBoundary() throws {
        let model = MarkdownEditorModel()
        let host = NSHostingView(rootView: MarkdownTextEditor(
            text: .constant("# Heading\n\nBody"), model: model))
        try checkClipping(in: host) { scroll in
            XCTAssertTrue(scroll.rulersVisible)
            XCTAssertTrue(scroll.verticalRulerView is MarkdownLineNumberRulerView)
            XCTAssertTrue(scroll.documentView is EditorTextView)
        }
    }

    func testSourceEditorFitsWrappedListTextInsideThePane() throws {
        let item = String(repeating: "asfd", count: 86)
        let source = "# Title\n\n- \(item)\n- "
        let model = MarkdownEditorModel()
        func editorView(wrapsLines: Bool = true, showsLineNumbers: Bool = true) -> MarkdownTextEditor {
            MarkdownTextEditor(text: .constant(source), model: model,
                               layoutOptions: EditorLayoutOptions(wrapsLines: wrapsLines,
                                                                  showsLineNumbers: showsLineNumbers))
        }
        let host = NSHostingView(rootView: editorView())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(findTextScrollView(in: host))
        let editor = try XCTUnwrap(scroll.documentView as? EditorTextView)
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        let itemRange = (source as NSString).range(of: item)

        func assertWrappedTextFits(_ message: String) {
            host.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
            let glyphs = manager.glyphRange(forCharacterRange: itemRange, actualCharacterRange: nil)
            var fragments = 0
            var rightmostEdge: CGFloat = 0
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                let inClip = editor.convert(used.offsetBy(dx: editor.textContainerOrigin.x,
                                                          dy: editor.textContainerOrigin.y), to: scroll.contentView)
                rightmostEdge = max(rightmostEdge, inClip.maxX)
                fragments += 1
            }
            XCTAssertGreaterThan(fragments, 1, message)
            let rightMargin = scroll.contentView.bounds.maxX - rightmostEdge
            XCTAssertGreaterThanOrEqual(rightMargin, editor.textContainerInset.width - 0.5, message)
        }

        // A legacy scrollbar can narrow the clip view in addition to the ruler's inset.
        scroll.autohidesScrollers = false
        for style in [NSScroller.Style.overlay, .legacy] {
            scroll.scrollerStyle = style
            for width in [470.0, 320.0, 600.0] {
                window.setContentSize(NSSize(width: width, height: 500))
                assertWrappedTextFits("Pane width \(width), scroller style \(style)")
            }

            host.rootView = editorView(showsLineNumbers: false)
            assertWrappedTextFits("Hidden ruler, scroller style \(style)")
            XCTAssertFalse(scroll.rulersVisible)
            host.rootView = editorView()
            assertWrappedTextFits("Restored ruler, scroller style \(style)")
            XCTAssertTrue(scroll.rulersVisible)

            let leadingEdge = scroll.contentView.bounds.minX
            host.rootView = editorView(wrapsLines: false)
            host.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: 200, y: scroll.contentView.bounds.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
            XCTAssertGreaterThan(scroll.contentView.bounds.minX, leadingEdge)
            host.rootView = editorView()
            assertWrappedTextFits("Restored wrapping, scroller style \(style)")
            XCTAssertEqual(scroll.contentView.bounds.minX, leadingEdge, accuracy: 0.5)
        }
    }

    func testPlainTextPreviewClipsBackgroundAtPaneBoundary() throws {
        // Plain paragraphs use the AppKit preview, unlike structured headings.
        let host = NSHostingView(rootView: MarkdownPreview(markdown: "Plain paragraph",
            documentContext: DocumentContext(fileURL: nil)))
        try checkClipping(in: host) { scroll in
            let text = try XCTUnwrap(scroll.documentView as? NSTextView)
            XCTAssertTrue(text.isSelectable)
            XCTAssertFalse(text.isEditable)
        }
    }

    func testStructuredPreviewRetainsEmbeddedStateAfterUpstreamInsertion() async throws {
        // Exercise the actual row subtree: recreating it reruns the embed's task.
        for sharedAnalysis in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let document = root.appendingPathComponent("main.md")
            let embedded = root.appendingPathComponent("note.md")
            var loads = 0
            func preview(_ source: String) -> MarkdownPreview {
                MarkdownPreview(markdown: source, documentContext: DocumentContext(fileURL: document),
                    snapshot: sharedAnalysis ? DocumentSnapshot(source: source) : nil,
                    usesSharedAnalysis: sharedAnalysis, workspaceDocumentURLs: [document, embedded],
                    workspaceDiskRevision: 0, loadWorkspaceOpenBuffers: { _ in
                        loads += 1
                        return [embedded: Data("Embedded body".utf8)]
                    })
            }
            let host = NSHostingView(rootView: preview("![[note]]"))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            for _ in 0..<100 where loads == 0 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(loads, 1)
            try await Task.sleep(for: .milliseconds(100))
            host.rootView = preview("Inserted paragraph\n\n![[note]]")
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(loads, 1, "An unchanged embed must retain state despite a changed parser block ID")
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    func testEmbedsInSeparateWindowsRefreshOnlyChangedDependencies() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/embed-windows-\(UUID().uuidString)")
        let hostA = root.appendingPathComponent("host-a.md"), hostB = root.appendingPathComponent("host-b.md")
        let parent = root.appendingPathComponent("parent.md"), child = root.appendingPathComponent("child.md")
        let other = root.appendingPathComponent("other.md"), unrelated = root.appendingPathComponent("unrelated.md")
        let documents = [hostA, hostB, parent, child, other, unrelated]
        let index = WorkspaceDocumentIndex(documents: documents)
        let store = WorkspaceStore(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        var encodes: [URL: Int] = [:]
        var text = [parent: "Parent\n![[child]]", child: "Child", other: "Other", unrelated: "Unrelated"]
        let otherID = UUID()
        for url in documents {
            store.registerOpenBuffer(id: url == other ? otherID : UUID(), url: url, document: {
                encodes[url, default: 0] += 1
                return MarkdownDocument(text: text[url] ?? "Host")
            }, updateText: { _ in })
        }
        var requestsA: [Set<URL>] = [], requestsB: [Set<URL>] = []
        func preview(_ isA: Bool) -> MarkdownPreview {
            MarkdownPreview(markdown: isA ? "![[parent]]" : "![[other]]",
                documentContext: DocumentContext(fileURL: isA ? hostA : hostB),
                workspaceDocumentURLs: documents, workspaceContentRevisions: store.contentRevisions,
                workspaceDiskRevision: 0, workspaceIndex: index, loadWorkspaceOpenBuffers: { requested in
                    if isA { requestsA.append(requested) } else { requestsB.append(requested) }
                    return try store.openBufferSnapshots(including: requested)
                })
        }
        let first = NSHostingView(rootView: preview(true)), second = NSHostingView(rootView: preview(false))
        let windows = [first, second].map { host in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host; host.layoutSubtreeIfNeeded()
            return window
        }
        defer { for window in windows { window.orderOut(nil); window.contentView = nil } }
        func updateHosts() {
            first.rootView = preview(true); second.rootView = preview(false)
            first.layoutSubtreeIfNeeded(); second.layoutSubtreeIfNeeded()
        }
        for _ in 0..<100 where encodes[child] == nil || encodes[other] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(encodes[parent], 1)
        XCTAssertEqual(encodes[child], 1)
        XCTAssertEqual(encodes[other], 1)
        XCTAssertNil(encodes[hostA]); XCTAssertNil(encodes[hostB]); XCTAssertNil(encodes[unrelated])
        let initialA = requestsA.count, initialB = requestsB.count
        for _ in 0..<20 { store.openBufferDidChange(for: unrelated); updateHosts() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(requestsA.count, initialA); XCTAssertEqual(requestsB.count, initialB)
        XCTAssertNil(encodes[unrelated])

        text[child] = "Edited child"
        store.openBufferDidChange(for: child); updateHosts()
        for _ in 0..<100 where encodes[child] == 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(encodes[child], 2)
        XCTAssertEqual(requestsB.count, initialB, "Other window must not refresh for an unrelated nested dependency")

        text[parent] = "Parent\n![[other]]"
        store.openBufferDidChange(for: parent); updateHosts()
        for _ in 0..<100 where encodes[other] == 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        let changedA = requestsA.count
        store.openBufferDidChange(for: child); updateHosts()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(requestsA.count, changedA, "Removed dependencies must stop triggering refreshes")

        let previousOther = encodes[other]!
        text[other] = "Updated shared dependency"
        store.openBufferDidChange(for: other); updateHosts()
        for _ in 0..<100 where encodes[other] != previousOther + 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(encodes[other], previousOther + 2, "Both dependent windows must refresh")
        let beforeCloseA = requestsA.count, beforeCloseB = requestsB.count
        store.unregisterOpenBuffer(id: otherID, url: other); updateHosts()
        for _ in 0..<100 where requestsA.count == beforeCloseA || requestsB.count == beforeCloseB {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(requestsA.count, beforeCloseA)
        XCTAssertGreaterThan(requestsB.count, beforeCloseB)
        XCTAssertNil(encodes[unrelated])
    }

    private struct WorkspaceObserverProbe: View {
        @ObservedObject var store: WorkspaceStore
        let evaluated: () -> Void
        var body: some View {
            evaluated()
            return Text(store.rootURL?.lastPathComponent ?? "workspace")
        }
    }

    func testTypingDoesNotReevaluateWorkspaceObserversButEmbedsStillRefresh() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/embed-observation-\(UUID().uuidString)")
        let host = root.appendingPathComponent("host.md"), child = root.appendingPathComponent("child.md")
        let unrelated = root.appendingPathComponent("unrelated.md")
        let documents = [host, child, unrelated]
        let store = WorkspaceStore(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        var text = "Child"
        var encodes = 0
        store.registerOpenBuffer(id: UUID(), url: child, document: {
            encodes += 1; return MarkdownDocument(text: text)
        }, updateText: { _ in })
        store.registerOpenBuffer(id: UUID(), url: unrelated, document: { MarkdownDocument(text: "U") }, updateText: { _ in })

        var probeBodies = 0
        let probe = NSHostingView(rootView: WorkspaceObserverProbe(store: store) { probeBodies += 1 })
        // The preview is built once and never rebuilt: the embed must observe revisions itself.
        let preview = NSHostingView(rootView: MarkdownPreview(markdown: "![[child]]",
            documentContext: DocumentContext(fileURL: host), workspaceDocumentURLs: documents,
            workspaceContentRevisions: store.contentRevisions, workspaceDiskRevision: 0,
            workspaceIndex: WorkspaceDocumentIndex(documents: documents),
            loadWorkspaceOpenBuffers: { try store.openBufferSnapshots(including: $0) }))
        let windows = [probe, preview].map { view in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view; view.layoutSubtreeIfNeeded()
            return window
        }
        defer { for window in windows { window.orderOut(nil); window.contentView = nil } }
        for _ in 0..<100 where encodes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(encodes, 1)

        var storeChanges = 0
        let observation = store.objectWillChange.sink { storeChanges += 1 }
        defer { observation.cancel() }
        let bodiesBefore = probeBodies
        for _ in 0..<20 {
            store.openBufferDidChange(for: unrelated)
            probe.layoutSubtreeIfNeeded(); preview.layoutSubtreeIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(storeChanges, 0, "keystrokes must not publish workspace-wide changes")
        XCTAssertEqual(probeBodies, bodiesBefore, "views observing the workspace must not re-evaluate on typing")
        XCTAssertEqual(encodes, 1)

        text = "Edited child"
        store.openBufferDidChange(for: child)
        for _ in 0..<100 where encodes == 1 {
            preview.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(encodes, 2, "the embed refreshes from the observed revision without a rebuilt root view")
        XCTAssertEqual(probeBodies, bodiesBefore)
    }

    private func checkClipping<V: View>(
        in host: NSHostingView<V>, inspect: (NSScrollView) throws -> Void
    ) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }
        for size in [NSSize(width: 600, height: 400), NSSize(width: 320, height: 240)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(findTextScrollView(in: host))
            XCTAssertTrue(scroll.clipsToBounds,
                          "Unclipped AppKit drawing leaks the ruler/background into the titlebar.")
            try inspect(scroll)
        }
    }

    private func findTextScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
        return view.subviews.lazy.compactMap { self.findTextScrollView(in: $0) }.first
    }
}
