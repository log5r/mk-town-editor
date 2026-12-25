import SwiftUI

/// Dismiss the review sheet before presenting the document's save panel or returning focus to the editor.
struct ImageImportPresentation: View {
    let session: ImageImportSession
    let model: MarkdownEditorModel
    let fileURL: URL?
    let canApply: (String) -> Bool
    @State private var presented = true
    @State private var next: Next = .finish
    @State private var savedURL: URL?

    private enum Next { case finish, save, chooseLocation }

    var body: some View {
        VStack(spacing: 0) {
            if !presented && (next == .chooseLocation || savedURL != nil) {
                HStack {
                    Text("本文で挿入位置を選んでください。")
                    Spacer()
                    Button("キャンセル") { model.imageImport = nil }
                    Button("この位置で続ける") {
                        guard let editor = model.textView as? EditorTextView,
                              let target = ImageImportTarget(editor), target.isCurrent(canApply: canApply) else {
                            model.showNotice(String(localized: "編集できる本文で挿入位置を1か所選んでください。"))
                            return
                        }
                        session.target = target
                        resume()
                    }
                }
                .padding(10)
                Divider()
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .sheet(isPresented: $presented, onDismiss: didDismiss) {
            ImageImportSheet(session: session, canApply: canApply, save: {
                next = .save
                presented = false
            }, chooseLocation: {
                next = .chooseLocation
                presented = false
            })
        }
        .onChange(of: fileURL) { _, _ in resumeAfterSaveIfReady() }
        .onChange(of: savedURL) { _, _ in resumeAfterSaveIfReady() }
    }

    private func didDismiss() {
        switch next {
        case .finish:
            model.imageImport = nil
        case .chooseLocation:
            if let editor = model.textView { editor.window?.makeFirstResponder(editor) }
        case .save:
            guard let window = session.target.editor?.window,
                  let document = window.windowController?.document as? NSDocument
                    ?? NSDocumentController.shared.document(for: window),
                  session.target.isCurrent(canApply: canApply), document.fileURL == nil else {
                resume()
                return
            }
            Task {
                guard let url = await ImageImportSave().save(document) else {
                    resume()
                    return
                }
                savedURL = url
            }
        }
    }

    // AppKit can finish the save before SwiftUI updates the attachment folder for the new URL.
    private func resumeAfterSaveIfReady() {
        guard let savedURL, let fileURL else { return }
        self.savedURL = nil
        guard fileURL == savedURL else { next = .chooseLocation; return }
        session.target.didSave(to: savedURL)
        session.insertAfterSave = true
        resume()
    }

    private func resume() {
        savedURL = nil
        next = .finish
        presented = true
    }
}

@MainActor
private final class ImageImportSave: NSObject {
    private var completion: CheckedContinuation<URL?, Never>?

    func save(_ document: NSDocument) async -> URL? {
        defer { completion = nil }
        return await withCheckedContinuation { continuation in
            completion = continuation
            document.save(withDelegate: self, didSave: #selector(didSave(_:success:context:)), contextInfo: nil)
        }
    }

    @objc private func didSave(_ document: NSDocument, success: Bool, context: UnsafeMutableRawPointer?) {
        completion?.resume(returning: success ? document.fileURL : nil)
    }
}

private struct ImageImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: ImageImportSession
    let canApply: (String) -> Bool
    let save: () -> Void
    let chooseLocation: () -> Void

    @State private var preview: CGImage?
    @State private var enlarged = false
    @State private var work: Task<Void, Never>?
    @State private var message: String?
    @State private var needsLocation = false
    @State private var showingSavePrompt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("画像から挿入").font(.title2)
                Spacer()
                Text("文字認識はこのMacで行います。").foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if session.source.pageCount > 1 { pageList }
                imagePreview
                if session.transcript != nil {
                    VStack(alignment: .leading) {
                        Text("認識結果").font(.headline)
                        RecognizedTextEditor(session: session)
                            .border(.separator)
                    }
                }
            }
            if let page = session.progress {
                ProgressView("処理中（\(page) / \(session.pages.count)）")
                    .controlSize(.small)
            } else if needsLocation {
                HStack {
                    Text("本文または編集状態が変わりました。").foregroundStyle(.secondary)
                    Button("挿入位置を選び直す", action: chooseLocation)
                }
            } else if let message {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            } else if !ImageTextRecognizer.isSupported {
                Text("このMacでは日本語と英語の文字認識を利用できません。").foregroundStyle(.secondary)
            }
            HStack {
                Button("キャンセル", role: .cancel) {
                    work?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    if let transcript = session.transcript {
                        Button("画像を挿入", action: insertImages)
                        Button("すべてを挿入") { insert(transcript) }
                            .disabled(transcript.isEmpty)
                        Button("選択部分を挿入") {
                            if let selected = session.selectedText { insert(selected) }
                        }
                        .disabled(session.selectedText == nil)
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Button("テキストを取り出す", action: recognize)
                            .disabled(!ImageTextRecognizer.isSupported)
                        Button("画像を挿入", action: insertImages)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .disabled(work != nil || session.pages.isEmpty || needsLocation)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 820, minHeight: 460, idealHeight: 540)
        .onAppear {
            if session.insertAfterSave {
                session.insertAfterSave = false
                insertImages()
            } else if session.shouldRecognize {
                session.shouldRecognize = false
                if ImageTextRecognizer.isSupported { recognize() }
            }
        }
        .onDisappear { work?.cancel() }
        .alert("先に書類を保存", isPresented: $showingSavePrompt) {
            Button("キャンセル", role: .cancel) {}
            Button("保存…", action: save).keyboardShortcut(.defaultAction)
        } message: {
            Text("書類を保存すると、選んだ画像を添付フォルダに保存して挿入します。")
        }
    }

    private var pageList: some View {
        List(0..<session.source.pageCount, id: \.self) { index in
            HStack {
                Toggle("ページ \(index + 1)", isOn: Binding(get: { session.pages.contains(index) }, set: { checked in
                    if checked { session.pages.insert(index) } else { session.pages.remove(index) }
                    session.previewPage = index
                }))
                .labelsHidden()
                .disabled(work != nil || session.transcript != nil)
                Button("ページ \(index + 1)") { session.previewPage = index }
                    .buttonStyle(.plain)
            }
            .listRowBackground(index == session.previewPage ? Color.accentColor.opacity(0.18) : Color.clear)
        }
        .listStyle(.bordered)
        .frame(width: 130)
    }

    private var imagePreview: some View {
        VStack {
            HStack {
                Text("原画像").font(.headline)
                Spacer()
                Toggle("拡大", systemImage: "plus.magnifyingglass", isOn: $enlarged)
                    .toggleStyle(.button)
            }
            ZStack {
                Color.secondary.opacity(0.07)
                if let preview {
                    let image = Image(decorative: preview, scale: 1)
                    if enlarged {
                        ScrollView([.horizontal, .vertical]) { image }
                    } else {
                        image.resizable().scaledToFit()
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("ページ \(session.previewPage + 1)")
            .task(id: session.previewPage) {
                preview = nil
                do {
                    let image = try await session.source.image(at: session.previewPage, maxPixelSize: 2000)
                    if !Task.isCancelled { preview = image }
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
        }
    }

    private func recognize() {
        message = nil
        work = Task {
            defer { work = nil }
            do {
                session.previewPage = session.pages.first ?? 0
                try await session.recognize()
                if session.transcript == nil { message = String(localized: "文字が見つかりませんでした。") }
            } catch {
                if !Task.isCancelled { message = String(localized: "文字を認識できませんでした。") }
            }
        }
    }

    private func insert(_ text: String) {
        do {
            try session.target.insert(text, canApply: canApply)
            dismiss()
        } catch { needsLocation = true }
    }

    private func insertImages() {
        guard session.target.isCurrent(canApply: canApply) else { needsLocation = true; return }
        guard session.target.fileURL != nil else { showingSavePrompt = true; return }
        message = nil
        work = Task {
            defer { work = nil }
            do {
                try await session.insertImages(canApply: canApply)
                dismiss()
            } catch is ImageInsertionError {
                needsLocation = true
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

/// SwiftUI's TextEditor selection binding requires macOS 15. Keep native selection and IME on macOS 14.
struct RecognizedTextEditor: NSViewRepresentable {
    let session: ImageImportSession

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.allowsUndo = true
        // ハングルの後の日本語に韓国語用の代替フォントが付かないようにする（#217）。
        view.textStorage?.delegate = FallbackFontAssigner.shared
        view.font = .preferredFont(forTextStyle: .body)
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.setAccessibilityLabel(String(localized: "認識結果"))
        view.string = session.transcript ?? ""
        view.setSelectedRange(session.selection)
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let session: ImageImportSession
        init(session: ImageImportSession) { self.session = session }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            session.transcript = view.string
            session.selection = view.selectedRange()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            session.selection = view.selectedRange()
        }
    }
}
