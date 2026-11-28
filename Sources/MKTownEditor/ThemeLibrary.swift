import Foundation
import SwiftUI

enum ThemeLibraryID: Hashable {
    case builtIn(PreviewTheme)
    case custom(UUID)
    case installed(String)
    /// Older settings archives can include a selected theme without its extension package.
    case legacy(DeclarativeExtension.Theme)
}

struct ThemeLibraryOption: Identifiable {
    let id: ThemeLibraryID
    let title: String
}

struct ThemeLibraryEntry: Identifiable {
    let id: ThemeLibraryID
    let title: String
    let definition: DeclarativeExtension.Theme
    let isModified: Bool

    var canRename: Bool {
        if case .builtIn = id { return false }
        return true
    }

    var canDelete: Bool { canRename }
}

struct ThemeLibrarySettings: Codable, Equatable {
    struct CustomTheme: Codable, Equatable, Identifiable {
        let id: UUID
        let sourceID: String?
        var definition: DeclarativeExtension.Theme
    }

    enum Reference: Codable, Equatable {
        case custom(UUID)
        case installed(String)
    }

    var customThemes: [CustomTheme] = []
    var builtInOverrides: [String: DeclarativeExtension.Theme] = [:]
    /// 配色の値は従来どおり各表示設定にも保存し、同じ色や名前の項目を区別するためにIDを記録する。
    var selections: [String: Reference] = [:]

    var isEmpty: Bool { customThemes.isEmpty && builtInOverrides.isEmpty && selections.isEmpty }

    var hasValidIdentifiers: Bool {
        let customIDs = Set(customThemes.map(\.id))
        let sourceIDs = customThemes.compactMap(\.sourceID)
        let builtInIDs = Set(PreviewTheme.allCases.compactMap(\.libraryKey))
        let slotIDs = Set(ThemeTarget.allCases.flatMap { target in
            ThemeSlot.allCases.map { target.libraryKey(for: $0) }
        })
        guard customIDs.count == customThemes.count,
              Set(sourceIDs).count == sourceIDs.count,
              Set(builtInOverrides.keys).isSubset(of: builtInIDs),
              Set(selections.keys).isSubset(of: slotIDs) else {
            return false
        }
        for reference in selections.values {
            if case .custom(let id) = reference, !customIDs.contains(id) { return false }
        }
        return true
    }

    @MainActor func validateDefinitions() throws {
        for custom in customThemes { try custom.definition.validate() }
        for definition in builtInOverrides.values { try definition.validate() }
    }
}

enum ThemeLibraryError: LocalizedError {
    case invalidName, missingTheme

    var errorDescription: String? {
        switch self {
        case .invalidName: String(localized: "配色の名前は1〜80文字で入力してください。")
        case .missingTheme: String(localized: "配色が見つかりません。")
        }
    }
}

extension AppEditorSettings {
    private static let sharedThemePrefix = "mktowneditor.theme."

    private var themeLibrary: ThemeLibrarySettings {
        get { themeLibrarySettings ?? ThemeLibrarySettings() }
        set { themeLibrarySettings = newValue.isEmpty ? nil : newValue }
    }

    func storedTheme(for target: ThemeTarget, slot: ThemeSlot) -> PreviewTheme {
        target.normalized(self[keyPath: target.keyPath(for: slot)] ?? target.defaultTheme(for: slot))
    }

    func builtInThemeOverride(for theme: PreviewTheme) -> DeclarativeExtension.Theme? {
        guard let key = theme.libraryKey else { return nil }
        return themeLibrarySettings?.builtInOverrides[key]
    }

    func themeChoice(for target: ThemeTarget, slot: ThemeSlot) -> ThemeLibraryID {
        let theme = storedTheme(for: target, slot: slot)
        guard case .extensionTheme(let definition) = theme else { return .builtIn(theme) }

        let reference = themeLibrarySettings?.selections[target.libraryKey(for: slot)]
        switch reference {
        case .custom(let id):
            return customTheme(id)?.definition == definition ? .custom(id) : .legacy(definition)
        case .installed(let id):
            return installedPackage(id)?.theme == definition ? .installed(id) : .legacy(definition)
        case nil:
            if let package = extensionPackages?.first(where: { $0.theme == definition }) {
                return .installed(package.id)
            }
            return .legacy(definition)
        }
    }

    func themeOptions(for target: ThemeTarget) -> [ThemeLibraryOption] {
        let builtIn = target.allBuiltInThemes.map {
            ThemeLibraryOption(id: .builtIn($0), title: $0.title)
        }
        let custom = (themeLibrarySettings?.customThemes ?? []).map {
            ThemeLibraryOption(id: .custom($0.id), title: $0.definition.name)
        }
        let installed = (extensionPackages ?? []).compactMap { package in
            package.theme.map { ThemeLibraryOption(id: .installed(package.id), title: $0.name) }
        }
        var seen = Set<ThemeLibraryID>()
        let legacy = ThemeTarget.allCases.flatMap { target in
            ThemeSlot.allCases.compactMap { slot -> ThemeLibraryOption? in
                let id = themeChoice(for: target, slot: slot)
                guard case .legacy(let theme) = id, seen.insert(id).inserted else { return nil }
                return ThemeLibraryOption(id: id, title: theme.name)
            }
        }
        return builtIn + custom + installed + legacy
    }

    @MainActor
    func themeLibraryEntry(_ id: ThemeLibraryID, for target: ThemeTarget,
                           appearance: InterfaceAppearance) -> ThemeLibraryEntry? {
        if case .builtIn(let theme) = id {
            guard target.allBuiltInThemes.contains(theme) else { return nil }
            let override = builtInThemeOverride(for: theme)
            let definition = override ?? theme.editableDefinition(appearance: appearance.colorScheme)
            return ThemeLibraryEntry(id: id, title: theme.title, definition: definition, isModified: override != nil)
        }
        guard let source = themeDefinition(id) else { return nil }
        let definition = source.hasCompleteEditableColors ? source
            : PreviewTheme.extensionTheme(source).editableDefinition(appearance: appearance.colorScheme)
        return ThemeLibraryEntry(id: id, title: source.name, definition: definition, isModified: false)
    }

    mutating func selectTheme(_ id: ThemeLibraryID, for target: ThemeTarget, appearance: InterfaceAppearance) {
        selectTheme(id, for: target, slot: themeSlot(for: target, appearance: appearance))
    }

    mutating func selectTheme(_ id: ThemeLibraryID, for target: ThemeTarget, slot: ThemeSlot) {
        if case .builtIn(let theme) = id, target.allBuiltInThemes.contains(theme) {
            setThemeChoice(theme, for: target, slot: slot)
        } else if let definition = themeDefinition(id) {
            let reference: ThemeLibrarySettings.Reference?
            switch id {
            case .custom(let id): reference = .custom(id)
            case .installed(let id): reference = .installed(id)
            case .legacy, .builtIn: reference = nil
            }
            setThemeChoice(.extensionTheme(definition), for: target, slot: slot, reference: reference)
        }
    }

    mutating func setThemeChoice(_ theme: PreviewTheme?, for target: ThemeTarget, slot: ThemeSlot,
                                 reference: ThemeLibrarySettings.Reference? = nil) {
        self[keyPath: target.keyPath(for: slot)] = theme.map(target.normalized)
        themeLibrary.selections[target.libraryKey(for: slot)] = reference
    }

    @MainActor
    mutating func newTheme(for target: ThemeTarget, appearance: InterfaceAppearance) -> ThemeLibraryID {
        let base = target.defaultTheme(for: appearance == .dark ? .dark : .light)
        var definition = base.editableDefinition(appearance: appearance.colorScheme)
        definition.name = unusedThemeName(String(localized: "カスタム配色"), for: target)
        return addCustomTheme(definition)
    }

    @MainActor
    mutating func duplicateTheme(_ id: ThemeLibraryID, for target: ThemeTarget,
                                 appearance: InterfaceAppearance) -> ThemeLibraryID? {
        guard let entry = themeLibraryEntry(id, for: target, appearance: appearance) else { return nil }
        let name = String(entry.title.prefix(60))
        var definition = entry.definition
        definition.name = unusedThemeName(String(localized: "\(name)のコピー"), for: target)
        return addCustomTheme(definition)
    }

    @MainActor @discardableResult
    mutating func renameTheme(_ id: ThemeLibraryID, to name: String) throws -> ThemeLibraryID {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(trimmed.count) else { throw ThemeLibraryError.invalidName }
        guard var definition = themeDefinition(id) else { throw ThemeLibraryError.missingTheme }
        definition.name = trimmed
        return try replaceDefinition(definition, for: id)
    }

    @MainActor @discardableResult
    mutating func updateTheme(_ id: ThemeLibraryID, definition: DeclarativeExtension.Theme) throws -> ThemeLibraryID {
        var definition = definition
        definition.allowsLowContrast = true
        return try replaceDefinition(definition, for: id)
    }

    mutating func deleteTheme(_ id: ThemeLibraryID) {
        let selectedSlots = themeSlots(selecting: id)
        switch id {
        case .builtIn: return
        case .custom(let id): themeLibrary.customThemes.removeAll { $0.id == id }
        case .installed(let id):
            if let index = extensionPackages?.firstIndex(where: { $0.id == id }) {
                if extensionPackages?[index].snippets.isEmpty == true { extensionPackages?.remove(at: index) }
                else { extensionPackages?[index].theme = nil }
            }
        case .legacy: break
        }
        for (target, slot) in selectedSlots { setThemeChoice(nil, for: target, slot: slot) }
    }

    mutating func resetTheme(_ id: ThemeLibraryID) {
        guard case .builtIn(let theme) = id, let key = theme.libraryKey else { return }
        themeLibrary.builtInOverrides.removeValue(forKey: key)
    }

    @MainActor
    func themePackage(_ id: ThemeLibraryID, for target: ThemeTarget,
                      appearance: InterfaceAppearance) throws -> DeclarativeExtension {
        guard let entry = themeLibraryEntry(id, for: target, appearance: appearance) else {
            throw ThemeLibraryError.missingTheme
        }
        let exportedID: UUID
        if case .custom(let uuid) = id { exportedID = uuid } else { exportedID = UUID() }
        var definition = themeDefinition(id) ?? entry.definition
        definition.name = entry.title
        let package = DeclarativeExtension(id: Self.sharedThemePrefix + exportedID.uuidString.lowercased(),
                                           name: entry.title, theme: definition)
        try package.validate()
        return package
    }

    @MainActor @discardableResult
    mutating func importTheme(_ package: DeclarativeExtension, selecting target: ThemeTarget,
                              appearance: InterfaceAppearance) throws -> ThemeLibraryID {
        try package.validate()
        guard let definition = package.theme else { throw ThemeLibraryError.missingTheme }

        let installed = installedPackage(package.id)
        let id: ThemeLibraryID
        if package.snippets.isEmpty, installed == nil {
            if let local = customTheme(matchingExtensionID: package.id) {
                id = try replaceDefinition(definition, for: .custom(local.id))
            } else {
                id = addCustomTheme(definition, id: Self.sharedThemeID(for: package.id) ?? UUID(), sourceID: package.id)
            }
        } else {
            var updated = package
            if package.snippets.isEmpty, let installed { updated.snippets = installed.snippets }
            installExtension(updated)
            id = .installed(package.id)
        }
        selectTheme(id, for: target, appearance: appearance)
        return id
    }

    /// 拡張を追加する。同じIDの拡張や配色を置き換え、使っていた表示設定を更新する。
    mutating func installExtension(_ package: DeclarativeExtension,
                                   selectingThemeFor keyPath: WritableKeyPath<AppEditorSettings, PreviewTheme?>? = nil) {
        let id = ThemeLibraryID.installed(package.id)
        var selectedSlots = themeSlots(selecting: id)
        if package.theme != nil, let local = customTheme(matchingExtensionID: package.id) {
            selectedSlots += themeSlots(selecting: .custom(local.id))
            themeLibrary.customThemes.removeAll { $0.id == local.id }
        }
        extensionPackages = (extensionPackages ?? []).filter { $0.id != package.id } + [package]

        guard package.theme != nil else {
            for (target, slot) in selectedSlots { resetExtensionTheme(for: target, slot: slot) }
            return
        }
        for (target, slot) in selectedSlots { selectTheme(id, for: target, slot: slot) }
        if let keyPath {
            for target in ThemeTarget.allCases {
                for slot in ThemeSlot.allCases where target.keyPath(for: slot) == keyPath {
                    selectTheme(id, for: target, slot: slot)
                }
            }
        }
    }

    /// 拡張を削除する。そのテーマを選んでいた配色は既定に戻す。
    mutating func removeExtension(_ id: String) {
        let selectedSlots = themeSlots(selecting: .installed(id))
        extensionPackages?.removeAll { $0.id == id }
        for (target, slot) in selectedSlots { resetExtensionTheme(for: target, slot: slot) }
    }

    private mutating func resetExtensionTheme(for target: ThemeTarget, slot: ThemeSlot) {
        let fallback = target == .preview && slot == .fixed ? target.defaultTheme(for: slot) : nil
        setThemeChoice(fallback, for: target, slot: slot)
    }

    private func themeSlots(selecting id: ThemeLibraryID) -> [(ThemeTarget, ThemeSlot)] {
        ThemeTarget.allCases.flatMap { target in
            ThemeSlot.allCases.compactMap { slot in
                themeChoice(for: target, slot: slot) == id ? (target, slot) : nil
            }
        }
    }

    private func themeDefinition(_ id: ThemeLibraryID) -> DeclarativeExtension.Theme? {
        switch id {
        case .custom(let id): customTheme(id)?.definition
        case .installed(let id): installedPackage(id)?.theme
        case .legacy(let definition): themeSlots(selecting: id).isEmpty ? nil : definition
        case .builtIn: nil
        }
    }

    private func customTheme(_ id: UUID) -> ThemeLibrarySettings.CustomTheme? {
        themeLibrarySettings?.customThemes.first { $0.id == id }
    }

    private func customTheme(matchingExtensionID id: String) -> ThemeLibrarySettings.CustomTheme? {
        let sharedID = Self.sharedThemeID(for: id)
        return themeLibrarySettings?.customThemes.first { $0.sourceID == id || $0.id == sharedID }
    }

    private static func sharedThemeID(for extensionID: String) -> UUID? {
        guard extensionID.hasPrefix(sharedThemePrefix) else { return nil }
        return UUID(uuidString: String(extensionID.dropFirst(sharedThemePrefix.count)))
    }

    private func installedPackage(_ id: String) -> DeclarativeExtension? {
        extensionPackages?.first { $0.id == id }
    }

    private func unusedThemeName(_ base: String, for target: ThemeTarget) -> String {
        let names = Set(themeOptions(for: target).map(\.title))
        var name = base
        var number = 2
        while names.contains(name) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    private mutating func addCustomTheme(_ definition: DeclarativeExtension.Theme,
                                         id: UUID = UUID(), sourceID: String? = nil) -> ThemeLibraryID {
        themeLibrary.customThemes.append(.init(id: id, sourceID: sourceID, definition: definition))
        return .custom(id)
    }

    @MainActor
    private mutating func replaceDefinition(_ definition: DeclarativeExtension.Theme,
                                            for id: ThemeLibraryID) throws -> ThemeLibraryID {
        try definition.validate()
        let selectedSlots = themeSlots(selecting: id)
        let resultingID: ThemeLibraryID
        switch id {
        case .builtIn(let theme):
            guard let key = theme.libraryKey else { throw ThemeLibraryError.missingTheme }
            themeLibrary.builtInOverrides[key] = definition
            return id
        case .custom(let id):
            guard let index = themeLibrary.customThemes.firstIndex(where: { $0.id == id }) else {
                throw ThemeLibraryError.missingTheme
            }
            themeLibrary.customThemes[index].definition = definition
            resultingID = .custom(id)
        case .installed(let id):
            guard let index = extensionPackages?.firstIndex(where: { $0.id == id }) else {
                throw ThemeLibraryError.missingTheme
            }
            extensionPackages?[index].theme = definition
            resultingID = .installed(id)
        case .legacy:
            guard !selectedSlots.isEmpty else { throw ThemeLibraryError.missingTheme }
            resultingID = addCustomTheme(definition)
        }
        for (target, slot) in selectedSlots { selectTheme(resultingID, for: target, slot: slot) }
        return resultingID
    }
}

private extension ThemeTarget {
    func libraryKey(for slot: ThemeSlot) -> String { "\(rawValue).\(slot.rawValue)" }

    var allBuiltInThemes: [PreviewTheme] { basicThemes + PreviewThemePreset.allCases.map(PreviewTheme.preset) }
}

private extension InterfaceAppearance {
    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
}

private extension PreviewTheme {
    var libraryKey: String? {
        switch self {
        case .system: "system"
        case .navy: "navy"
        case .paper: "paper"
        case .preset(let preset): preset.rawValue
        case .extensionTheme: nil
        }
    }
}

private extension DeclarativeExtension.Theme {
    var hasCompleteEditableColors: Bool {
        guard allowsLowContrast == true, let editorColors, let editorHighlights else { return false }
        return ColorField.Editor.allCases.allSatisfy { editorColors[keyPath: $0.keyPath] != nil }
            && ColorField.Highlight.allCases.allSatisfy { editorHighlights[keyPath: $0.keyPath] != nil }
            && CodeSyntaxToken.allCases.allSatisfy { editorColors.syntax?[$0.rawValue] != nil }
    }
}
