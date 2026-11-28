import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct ThemeLibraryView: View {
    @ObservedObject var settingsStore: EditorSettingsStore
    @Binding var target: ThemeTarget
    @State private var selectedID: ThemeLibraryID?
    @State private var name = ""
    @State private var renameID: ThemeLibraryID?
    @State private var deletion: ThemeLibraryOption?
    @State private var error: String?

    private var activeSlot: ThemeSlot {
        settingsStore.app.themeSlot(for: target, appearance: settingsStore.appearance)
    }

    private var activeID: ThemeLibraryID {
        settingsStore.app.themeChoice(for: target, slot: activeSlot)
    }

    private var entry: ThemeLibraryEntry? {
        let settings = settingsStore.app
        let appearance = settingsStore.appearance
        return selectedID.flatMap { settings.themeLibraryEntry($0, for: target, appearance: appearance) }
            ?? settings.themeLibraryEntry(activeID, for: target, appearance: appearance)
    }

    var body: some View {
        let entry = entry
        VStack(spacing: 12) {
            Picker("配色の対象", selection: $target) {
                Text("エディタ").tag(ThemeTarget.editor)
                Text("プレビュー").tag(ThemeTarget.preview)
            }
            .pickerStyle(.segmented)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    List(selection: Binding(get: { entry?.id }, set: { selectedID = $0 })) {
                        ForEach(settingsStore.app.themeOptions(for: target)) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                    .accessibilityLabel("配色一覧")

                    HStack {
                        Button("追加") { selectResult { $0.newTheme(for: target, appearance: settingsStore.appearance) } }
                        Button("読み込む…", action: importTheme)
                    }
                }
                .frame(width: 168)

                if let entry {
                    VStack(alignment: .leading, spacing: 8) {
                        ThemeColorSample(definition: entry.definition, target: target)
                        Form {
                            ForEach(DeclarativeExtension.Theme.ColorField.Group.allCases.filter { group in
                                target == .editor ? group.isEditor : !group.isEditor
                            }, id: \.self) { group in
                                Section(group.title) {
                                    ForEach(DeclarativeExtension.Theme.ColorField.allCases.filter { $0.group == group }) { field in
                                        colorWell(field, entry: entry)
                                    }
                                }
                            }
                        }
                        .formStyle(.grouped)
                        .id(entry.id)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }

            if let entry {
                HStack {
                    Button("複製") {
                        selectResult { $0.duplicateTheme(entry.id, for: target, appearance: settingsStore.appearance) }
                    }
                    Menu("操作") {
                        if entry.canRename {
                            Button("名前を変更…") { name = entry.title; renameID = entry.id }
                        }
                        if entry.canDelete {
                            Button("削除…", role: .destructive) { deletion = ThemeLibraryOption(id: entry.id, title: entry.title) }
                        }
                        if case .builtIn = entry.id {
                            Button("元に戻す") { change { $0.resetTheme(entry.id) } }
                                .disabled(!entry.isModified)
                        }
                        Button("書き出す…") { exportTheme(entry) }
                    }
                    .accessibilityLabel("配色の操作")
                    if let file = try? themeFile(for: entry) {
                        ShareLink(item: file, preview: SharePreview(entry.title)) {
                            Label("配色を共有", systemImage: "square.and.arrow.up")
                                .labelStyle(.iconOnly)
                        }
                    }

                    Spacer()
                    if activeID == entry.id {
                        Label("使用中", systemImage: "checkmark")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("この配色を使用") {
                            change { $0.selectTheme(entry.id, for: target, slot: activeSlot) }
                        }
                    }
                }
            }
        }
        .padding(16)
        .onChange(of: target) { selectedID = nil }
        .alert("配色の名前を変更", isPresented: Binding(get: { renameID != nil },
            set: { if !$0 { renameID = nil } }), presenting: renameID) { id in
            TextField("名前", text: $name)
            Button("キャンセル", role: .cancel) {}
            Button("変更") {
                selectResult { try $0.renameTheme(id, to: name) }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("「\(deletion?.title ?? "")」を削除しますか？", isPresented: Binding(get: { deletion != nil },
            set: { if !$0 { deletion = nil } }), titleVisibility: .visible, presenting: deletion) { option in
            Button("削除", role: .destructive) {
                change { $0.deleteTheme(option.id) }
                selectedID = nil
            }
        }
        .alert("配色を変更できません", isPresented: Binding(get: { error != nil },
            set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func colorWell(_ field: DeclarativeExtension.Theme.ColorField, entry: ThemeLibraryEntry) -> some View {
        let selection = Binding(get: { Color(nsColor: entry.definition.color(for: field)) }, set: { color in
            selectResult { settings in
                guard let current = settings.themeLibraryEntry(entry.id, for: target,
                                                               appearance: settingsStore.appearance)?.definition else { return nil }
                var definition = current
                definition.setColor(NSColor(color), for: field)
                guard definition != current else { return nil }
                return try settings.updateTheme(entry.id, definition: definition)
            }
        })

        return VStack(alignment: .leading, spacing: 4) {
            ColorPicker(field.title, selection: selection, supportsOpacity: false)
                .accessibilityLabel(Text(field.title))
            if let ratio = entry.definition.contrastRatio(for: field) {
                let rounded = (ratio * 100).rounded(.down) / 100
                let value = rounded.formatted(.number.precision(.fractionLength(2)))
                if ratio < DeclarativeExtension.Theme.minimumContrast {
                    Label("コントラスト \(value):1（4.5:1未満）", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("コントラスト \(value):1")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func change(_ action: (inout AppEditorSettings) throws -> Void) {
        do {
            var settings = settingsStore.app
            try action(&settings)
            if settings != settingsStore.app { settingsStore.setAppSettings(settings) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func selectResult(_ action: (inout AppEditorSettings) throws -> ThemeLibraryID?) {
        change { settings in
            if let id = try action(&settings) { selectedID = id }
        }
    }

    private func importTheme() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.beginAttached { response in
            guard response == .OK, let url = panel.url else { return }
            selectResult {
                try $0.importTheme(DeclarativeExtension.load(from: url), selecting: target,
                                   appearance: settingsStore.appearance)
            }
        }
    }

    private func themeFile(for entry: ThemeLibraryEntry) throws -> SharedThemeFile {
        let package = try settingsStore.app.themePackage(entry.id, for: target, appearance: settingsStore.appearance)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return SharedThemeFile(data: try encoder.encode(package), title: entry.title)
    }

    private func exportTheme(_ entry: ThemeLibraryEntry) {
        do {
            let file = try themeFile(for: entry)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = file.filename
            panel.beginAttached { response in
                guard response == .OK, let url = panel.url else { return }
                do { try file.data.write(to: url, options: .atomic) }
                catch { self.error = error.localizedDescription }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ThemeColorSample: View {
    typealias Field = DeclarativeExtension.Theme.ColorField
    let definition: DeclarativeExtension.Theme
    let target: ThemeTarget

    private func color(_ field: Field) -> Color { Color(nsColor: definition.color(for: field)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if target == .editor {
                HStack(spacing: 8) {
                    lineNumber("1")
                    HStack(spacing: 4) {
                        Text(verbatim: "#").foregroundStyle(color(.editor(.marker)))
                        Text("見出し").foregroundStyle(color(.editor(.heading)))
                    }
                    Text("リンク").underline().foregroundStyle(color(.editor(.link)))
                }
                HStack(spacing: 8) {
                    lineNumber("2")
                    HStack(spacing: 8) {
                        Text("本文").foregroundStyle(color(.editor(.body)))
                        Text("選択範囲")
                            .foregroundStyle(color(.editor(.selectedText)))
                            .background(color(.editor(.selection)))
                        Rectangle().fill(color(.editor(.insertionPoint))).frame(width: 2, height: 13)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(color(.highlight(.currentLine)))
                }
                HStack(spacing: 8) {
                    lineNumber("3")
                    Text(verbatim: ">").foregroundStyle(color(.editor(.quoteMarker)))
                    Text(verbatim: "-").foregroundStyle(color(.editor(.listMarker)))
                    Text(verbatim: "[x]").foregroundStyle(color(.editor(.taskMarker)))
                    Text(verbatim: "|").foregroundStyle(color(.editor(.tableMarker)))
                    Text(verbatim: "()")
                        .foregroundStyle(color(.editor(.body)))
                        .background(color(.highlight(.matchingBracketBackground)))
                        .border(color(.highlight(.matchingBracketOutline)))
                    Text("単語")
                        .foregroundStyle(color(.editor(.body)))
                        .background(color(.highlight(.selectedWord)))
                }
                HStack(alignment: .top, spacing: 8) {
                    lineNumber("4")
                    codeExample(isEditor: true)
                }
            } else {
                Text("見出し").font(.headline).foregroundStyle(color(.preview(.heading)))
                HStack {
                    Text("本文").foregroundStyle(color(.preview(.body)))
                    Text("リンク").underline().foregroundStyle(color(.preview(.link)))
                }
                codeExample(isEditor: false)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(target == .editor ? .editor(.background) : .preview(.background)),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("配色の見本")
    }

    private func lineNumber(_ number: String) -> some View {
        Text(number)
            .monospacedDigit()
            .foregroundStyle(color(.editor(.lineNumber)))
    }

    private func codeExample(isEditor: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            codeLine([("let", .keyword), ("id:", nil), ("Int", .type), ("=", nil), ("42", .number), ("// note", .comment)],
                     isEditor: isEditor)
            codeLine([("+", .inserted), ("$label", .variable), ("=", nil), ("\"blue\"", .string), ("@MainActor", .attribute), ("-", .deleted)],
                     isEditor: isEditor)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 2)
        .padding(.horizontal, isEditor ? 0 : 4)
        .background(isEditor ? .clear : color(.preview(.codeBackground)))
    }

    private func codeLine(_ tokens: [(String, CodeSyntaxToken?)], isEditor: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(tokens.indices, id: \.self) { index in
                let (label, token) = tokens[index]
                let field = token.map { isEditor ? Field.editorSyntax($0) : Field.previewSyntax($0) }
                    ?? (isEditor ? .editor(.code) : .preview(.code))
                Text(verbatim: label).foregroundStyle(color(field))
            }
        }
    }
}

struct SharedThemeFile: Transferable {
    let data: Data
    let title: String

    var filename: String {
        let sanitized = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\0")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var basename = ""
        var remainingBytes = 200
        for character in sanitized {
            let length = String(character).utf8.count
            guard length <= remainingBytes else { break }
            basename.append(character)
            remainingBytes -= length
        }
        return (basename.isEmpty ? "theme" : basename) + ".json"
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            let directory = FileManager.default.temporaryDirectory.appending(path: "MKTownEditor-Theme-\(UUID())",
                                                                             directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let url = directory.appending(path: file.filename, directoryHint: .notDirectory)
            try file.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
