import SwiftUI
import UIKit

/// Keeps the caret and selected range while the editor is removed for the preview.
/// A plain reference avoids re-rendering the workspace for every caret movement.
@MainActor
final class MobileTextSelection {
    var range = NSRange(location: 0, length: 0)
}

/// The iOS Markdown editor.
///
/// SwiftUI's `TextEditor` lays out the whole text again for every binding update. TextKit 2
/// then estimates the heights of paragraphs it has not laid out yet, so a long wrapped document
/// shrank and jumped while typing near its end (issue #84). This view publishes typed text from
/// UIKit to the binding and replaces the UIKit text only for changes made elsewhere.
/// See docs/mobile-editor-scroll-jump.md.
struct MobileMarkdownTextView: UIViewRepresentable {
    @Binding var text: String
    let selection: MobileTextSelection
    @Binding var isFocused: Bool
    @Binding var isFindNavigatorPresented: Bool
    var font: MobileEditorFont = .default
    var onConflict: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EditorTextView {
        let view = EditorTextView()
        view.backgroundColor = .systemBackground
        view.textColor = .label
        view.font = Self.font(for: context.environment.dynamicTypeSize, choice: font)
        context.coordinator.appliedFont = view.font
        view.isFindInteractionEnabled = true
        view.accessibilityLabel = String(localized: "Markdown本文")
        view.accessibilityIdentifier = "markdownEditor"
        view.text = text
        view.selectedRange = Self.clamped(selection.range, to: view.text)
        context.coordinator.syncedText = text
        view.delegate = context.coordinator
        view.findSessionDidChange = { [weak coordinator = context.coordinator] active in
            coordinator?.findSessionDidChange(active)
        }
        return view
    }

    func updateUIView(_ view: EditorTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        // Setting the font re-attributes and lays out the whole document, so only apply
        // Dynamic Type changes and a different font chosen in Settings.
        let font = Self.font(for: context.environment.dynamicTypeSize, choice: self.font)
        if font != coordinator.appliedFont {
            coordinator.appliedFont = font
            view.font = font
        }

        // Typed text already reached the binding from UIKit, so the common case is identical
        // storage. Never replace the text during IME composition (docs/ime-composition-reset.md):
        // `syncedText` stays behind, and the coordinator reconciles the change when it ends.
        if view.markedTextRange == nil, !coordinator.hasUnpublishedComposition,
           !MarkdownTextFormat.identicalText(text, coordinator.syncedText) {
            coordinator.apply(outsideText: text, to: view)
        }

        if isFocused != coordinator.focusBinding {
            coordinator.focusBinding = isFocused
            if isFocused, !view.isFirstResponder, view.window != nil {
                view.becomeFirstResponder()
            } else if !isFocused, view.isFirstResponder {
                view.resignFirstResponder()
            }
        }

        if let interaction = view.findInteraction {
            if isFindNavigatorPresented, !interaction.isFindNavigatorVisible, view.window != nil {
                interaction.presentFindNavigator(showingReplace: false)
            } else if !isFindNavigatorPresented, interaction.isFindNavigatorVisible {
                interaction.dismissFindNavigator()
            }
        }
    }

    static func dismantleUIView(_ view: EditorTextView, coordinator: Coordinator) {
        // The workspace resets focus and find state when it removes the editor.
        view.findSessionDidChange = nil
        view.delegate = nil
        if view.findInteraction?.isFindNavigatorVisible == true {
            view.findInteraction?.dismissFindNavigator()
        }
    }

    /// The chosen font at the body size of the environment's Dynamic Type size. The default
    /// matches SwiftUI's `.body.monospaced()`.
    static func font(for size: DynamicTypeSize, choice: MobileEditorFont = .default) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        return choice.uiFont(ofSize: body.pointSize)
    }

    static func clamped(_ range: NSRange, to text: String) -> NSRange {
        let length = (text as NSString).length
        let location = min(max(range.location, 0), length)
        return NSRange(location: location, length: min(max(range.length, 0), length - location))
    }

    private struct Edit {
        let range: NSRange
        let replacement: String
        var delta: Int { replacement.utf16.count - range.length }

        /// Positions are relative to the text before this edit. A caret at the end of
        /// committed text stays before an outside insertion immediately following it.
        func mapped(_ position: Int) -> Int {
            if position <= range.location { return position }
            if position < NSMaxRange(range) { return range.location + replacement.utf16.count }
            return position + delta
        }
    }

    private typealias Graphemes = ArraySlice<MarkdownSourceText>

    /// The input method replaces one contiguous range. Prefer the actual marked position
    /// when repeated characters allow more than one equivalent insertion point.
    private static func changes(from base: Graphemes, to updated: Graphemes, offset: Int = 0,
                                compositionStart: Int? = nil) -> [Edit] {
        var before = base, after = updated, location = offset
        while let first = before.first, first == after.first, location < (compositionStart ?? Int.max) {
            location += first.text.utf16.count
            before.removeFirst()
            after.removeFirst()
        }
        while let last = before.last, last == after.last {
            before.removeLast()
            after.removeLast()
        }
        guard !before.isEmpty || !after.isEmpty else { return [] }
        if compositionStart == nil, !before.isEmpty, !after.isEmpty {
            // Bound the potentially quadratic diff on the main thread. Split large spans
            // only at an unambiguous match, otherwise conservatively keep one replacement.
            if before.count + after.count <= 1_024 {
                return outsideEdits(before: before, after: after, offset: location)
            }
            if let (anchor, match) = sharedRange(before: before, after: after) {
                let rightOffset = before[..<anchor.endIndex].reduce(location) { $0 + $1.text.utf16.count }
                return changes(from: before[..<anchor.startIndex], to: after[..<match.lowerBound], offset: location)
                    + changes(from: before[anchor.endIndex...], to: after[match.upperBound...], offset: rightOffset)
            }
        }
        let length = before.reduce(0) { $0 + $1.text.utf16.count }
        return [Edit(range: NSRange(location: location, length: length), replacement: after.map(\.text).joined())]
    }

    private static func sharedRange(before: Graphemes, after: Graphemes) -> (Graphemes, Range<Int>)? {
        func uniqueRange(of anchor: Graphemes, in text: Graphemes) -> Range<Int>? {
            guard let match = text.firstRange(of: anchor),
                  text[(match.lowerBound + 1)...].firstRange(of: anchor) == nil else { return nil }
            return match
        }
        if let match = uniqueRange(of: before, in: after) { return (before, match) }
        guard before.count >= 64 else { return nil }
        let middle = before.startIndex + before.count / 2
        let anchor = before[(middle - 16)..<(middle + 16)]
        guard let match = uniqueRange(of: anchor, in: after), uniqueRange(of: anchor, in: before) != nil else {
            return nil
        }
        return (anchor, match)
    }

    private static func outsideEdits(before: Graphemes, after: Graphemes, offset: Int) -> [Edit] {
        var location = offset
        // Group adjacent removals and insertions. Compare graphemes with exact spelling
        // and convert the resulting ranges to UIKit's UTF-16 coordinates.
        let difference = after.difference(from: before)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(before.startIndex + offset)
            case .insert(let offset, _, _): inserted.insert(after.startIndex + offset)
            }
        }
        var edits: [Edit] = []
        var old = before.startIndex, new = after.startIndex
        while old < before.endIndex || new < after.endIndex {
            let start = location, newStart = new
            while removed.contains(old) {
                location += before[old].text.utf16.count
                old += 1
            }
            while inserted.contains(new) { new += 1 }
            if location != start || new != newStart {
                edits.append(Edit(range: NSRange(location: start, length: location - start),
                                  replacement: after[newStart..<new].map(\.text).joined()))
            }
            if old < before.endIndex {
                location += before[old].text.utf16.count
                old += 1
                new += 1
            }
        }
        return edits
    }

    /// Map each outside edit onto the committed text, from back to front so earlier
    /// ranges remain valid. Cancellation only needs the selection mapped to the new text.
    static func merging(typed: String, outside: String, base: String, selection: NSRange,
                        markedStart: Int? = nil) -> (text: String, selection: NSRange)? {
        if MarkdownTextFormat.identicalText(typed, outside) { return (outside, selection) }
        func graphemes(_ text: String) -> Graphemes { text.map { MarkdownSourceText(String($0)) }[...] }
        let original = graphemes(base)
        let local = MarkdownTextFormat.identicalText(typed, base) ? nil :
            changes(from: original, to: graphemes(typed), compositionStart: markedStart ?? Int.max).first
        let edits = changes(from: original, to: graphemes(outside))
        let result = NSMutableString(string: typed)
        var start = selection.location, end = NSMaxRange(selection)
        for edit in edits.reversed() {
            var range = edit.range
            if let local {
                if range == local.range {
                    guard MarkdownTextFormat.identicalText(edit.replacement, local.replacement) else { return nil }
                    continue
                }
                if range.location >= NSMaxRange(local.range) {
                    range.location += local.delta
                } else if NSMaxRange(range) > local.range.location {
                    return nil
                }
            }
            let mapped = Edit(range: range, replacement: edit.replacement)
            start = mapped.mapped(start)
            end = mapped.mapped(end)
            result.replaceCharacters(in: range, with: edit.replacement)
        }
        return (result as String, NSRange(location: start, length: end - start))
    }

    /// Keep both versions in the saved document, sharing unchanged leading/trailing lines.
    static func conflictText(typed: String, outside: String) -> String {
        let local = typed.components(separatedBy: "\n")
        let remote = outside.components(separatedBy: "\n")
        var first = 0, last = local.count, remoteLast = remote.count
        while first < min(last, remoteLast), MarkdownTextFormat.identicalText(local[first], remote[first]) {
            first += 1
        }
        while last > first, remoteLast > first,
              MarkdownTextFormat.identicalText(local[last - 1], remote[remoteLast - 1]) {
            last -= 1
            remoteLast -= 1
        }
        var lines = Array(local[..<first])
        lines.append("<<<<<<< LOCAL")
        lines.append(contentsOf: local[first..<last])
        lines.append("=======")
        lines.append(contentsOf: remote[first..<remoteLast])
        lines.append(">>>>>>> EXTERNAL")
        lines.append(contentsOf: local[last...])
        return lines.joined(separator: "\n")
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MobileMarkdownTextView
        /// The text known to match the binding. Typed text is stored here before it is published.
        var syncedText = ""
        /// The focus value last applied from, or published to, the binding.
        var focusBinding = false
        var appliedFont: UIFont?
        private var markedStart: Int?
        var hasUnpublishedComposition: Bool { markedStart != nil }

        init(_ parent: MobileMarkdownTextView) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            // Composition text is not part of the document until the input method commits it.
            if let marked = view.markedTextRange {
                if markedStart == nil { markedStart = view.offset(from: view.beginningOfDocument, to: marked.start) }
                return
            }
            publishText(of: view)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            parent.selection.range = view.selectedRange
            if hasUnpublishedComposition, view.markedTextRange == nil { publishText(of: view) }
        }

        func textViewDidBeginEditing(_ view: UITextView) { publishFocus(true) }
        func textViewDidEndEditing(_ view: UITextView) {
            if hasUnpublishedComposition, view.markedTextRange == nil { publishText(of: view) }
            publishFocus(false)
        }

        func findSessionDidChange(_ active: Bool) {
            if parent.isFindNavigatorPresented != active { parent.isFindNavigatorPresented = active }
        }

        /// Replaces the editor's text with a change made elsewhere.
        func apply(outsideText: String, to view: UITextView) {
            syncedText = outsideText
            guard !MarkdownTextFormat.identicalText(view.text, outsideText) else { return }
            replaceText(in: view, with: outsideText, selection: view.selectedRange)
        }

        private func replaceText(in view: UITextView, with text: String, selection: NSRange) {
            view.text = text
            view.selectedRange = MobileMarkdownTextView.clamped(selection, to: text)
            parent.selection.range = view.selectedRange
        }

        private func publishText(of view: UITextView) {
            let compositionStart = markedStart
            markedStart = nil
            let typed = view.text ?? ""
            let outside = parent.text
            if !MarkdownTextFormat.identicalText(outside, syncedText) {
                let merged = MobileMarkdownTextView.merging(typed: typed, outside: outside, base: syncedText,
                    selection: view.selectedRange, markedStart: compositionStart)
                let text = merged?.text ?? MobileMarkdownTextView.conflictText(typed: typed, outside: outside)
                syncedText = text
                replaceText(in: view, with: text, selection: merged?.selection ?? view.selectedRange)
                if !MarkdownTextFormat.identicalText(text, outside) { parent.text = text }
                if merged == nil { parent.onConflict() }
                return
            }
            guard !MarkdownTextFormat.identicalText(typed, syncedText) else { return }
            syncedText = typed
            parent.text = typed
        }

        private func publishFocus(_ focused: Bool) {
            focusBinding = focused
            if parent.isFocused != focused { parent.isFocused = focused }
        }
    }

    /// Reports when the built-in find navigator opens or closes, including when the person
    /// closes it from the system find bar.
    final class EditorTextView: UITextView {
        var findSessionDidChange: ((Bool) -> Void)?

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            observeDisplayedParagraphs()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            observeDisplayedParagraphs()
        }

        /// Lets `textContentStorage(_:textParagraphWith:)` choose the fonts of displayed paragraphs.
        /// `textLayoutManager` is read without touching `layoutManager`, so the view stays on TextKit 2.
        private func observeDisplayedParagraphs() {
            (textLayoutManager?.textContentManager as? NSTextContentStorage)?.delegate = self
        }

        // UITextView is the delegate of its built-in UIFindInteraction. The SDK declares these
        // as optional protocol methods, so call UIKit's implementation only when it exists.
        override func findInteraction(_ interaction: UIFindInteraction, didBegin session: UIFindSession) {
            if UITextView.instancesRespond(to: #selector(UIFindInteractionDelegate.findInteraction(_:didBegin:))) {
                super.findInteraction(interaction, didBegin: session)
            }
            findSessionDidChange?(true)
        }

        override func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
            if UITextView.instancesRespond(to: #selector(UIFindInteractionDelegate.findInteraction(_:didEnd:))) {
                super.findInteraction(interaction, didEnd: session)
            }
            findSessionDidChange?(false)
        }
    }
}

extension MobileMarkdownTextView.EditorTextView: @MainActor NSTextContentStorageDelegate {
    /// Core Text keeps the Korean fallback font of Hangul for the Japanese that follows it at the
    /// start of a line or after a space, so the kana look smaller (issue #217). The displayed
    /// paragraph gets a fallback font chosen for each character. The text storage keeps the body
    /// font: a fallback font stored there would become `font` and the typing attributes.
    /// See docs/editor-mixed-script-fallback-font.md.
    func textContentStorage(_ textContentStorage: NSTextContentStorage,
                            textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage,
              let text = FallbackFontAssigner.shared.displayText(for: storage, range: range) else { return nil }
        return NSTextParagraph(attributedString: text)
    }
}

extension MobileEditorFont {
    /// The font at `size`. A bundled font that cannot be loaded falls back to the system
    /// monospaced font, the editor's default.
    func uiFont(ofSize size: CGFloat) -> UIFont {
        let base: UIFont
        switch face {
        case .system(.monospaced):
            base = .monospacedSystemFont(ofSize: size, weight: .regular)
        case .system(let design):
            let system = UIFont.systemFont(ofSize: size)
            let descriptor = system.fontDescriptor.withDesign(design.uiDesign) ?? system.fontDescriptor
            base = UIFont(descriptor: descriptor, size: size)
        case .named(let name):
            guard let font = UIFont(name: name, size: size) else {
                return .monospacedSystemFont(ofSize: size, weight: .regular)
            }
            base = font
        }
        guard let japaneseFallback,
              UIFont(name: japaneseFallback, size: size) != nil else { return base }
        let cascade = UIFontDescriptor(name: japaneseFallback, size: size)
        return UIFont(descriptor: base.fontDescriptor.addingAttributes([.cascadeList: [cascade]]), size: size)
    }
}

extension MobileEditorFont.SystemDesign {
    var uiDesign: UIFontDescriptor.SystemDesign {
        switch self {
        case .standard: .default
        case .monospaced: .monospaced
        case .serif: .serif
        case .rounded: .rounded
        }
    }
}
