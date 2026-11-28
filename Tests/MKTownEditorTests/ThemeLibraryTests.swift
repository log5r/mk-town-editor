import Foundation
import XCTest
@testable import MKTownEditor

@MainActor
final class ThemeLibraryTests: XCTestCase {
    func testDuplicateRenameAndEditKeepTheSameSelectionAcrossAllSlots() throws {
        var settings = AppEditorSettings()
        let original = ThemeLibraryID.builtIn(.paper)
        let copy = try XCTUnwrap(settings.duplicateTheme(original, for: .editor, appearance: .light))
        XCTAssertNotEqual(copy, original)
        XCTAssertNotEqual(settings.duplicateTheme(original, for: .editor, appearance: .light), copy)
        let copied = try XCTUnwrap(settings.themeLibraryEntry(copy, for: .editor, appearance: .light))
        XCTAssertTrue(copied.canRename)
        XCTAssertTrue(copied.canDelete)
        XCTAssertEqual(copied.definition.background,
                       settings.themeLibraryEntry(original, for: .editor, appearance: .light)?.definition.background)

        for target in ThemeTarget.allCases {
            for slot in ThemeSlot.allCases { settings.selectTheme(copy, for: target, slot: slot) }
        }
        XCTAssertEqual(try settings.renameTheme(copy, to: "  Studio  "), copy)
        var changed = try XCTUnwrap(settings.themeLibraryEntry(copy, for: .editor, appearance: .light)?.definition)
        changed.background = "#E2D8CA"
        XCTAssertEqual(try settings.updateTheme(copy, definition: changed), copy)
        XCTAssertEqual(settings.themeLibraryEntry(copy, for: .preview, appearance: .dark)?.title, "Studio")

        var restored = try JSONDecoder().decode(AppEditorSettings.self, from: JSONEncoder().encode(settings))
        for target in ThemeTarget.allCases {
            for slot in ThemeSlot.allCases {
                XCTAssertEqual(restored.themeChoice(for: target, slot: slot), copy)
                XCTAssertEqual(restored.theme(for: target, slot: slot).definition?.background, "#E2D8CA")
            }
        }
        XCTAssertNotEqual(restored.themeLibraryEntry(original, for: .editor, appearance: .light)?.definition.background,
                          "#E2D8CA")

        restored.deleteTheme(copy)
        XCTAssertNil(restored.themeLibraryEntry(copy, for: .editor, appearance: .light))
        for target in ThemeTarget.allCases {
            for slot in ThemeSlot.allCases {
                XCTAssertEqual(restored.theme(for: target, slot: slot), target.defaultTheme(for: slot))
            }
        }
    }

    func testBuiltInOverrideAppliesToImplicitAndExplicitSlotsAndCanReset() throws {
        var settings = AppEditorSettings()
        let base = PreviewTheme.preset(.githubLight)
        let id = ThemeLibraryID.builtIn(base)
        settings.selectTheme(id, for: .editor, slot: .fixed)
        settings.selectTheme(id, for: .preview, slot: .dark)
        let entry = try XCTUnwrap(settings.themeLibraryEntry(id, for: .editor, appearance: .light))
        XCTAssertFalse(entry.isModified)
        XCTAssertFalse(entry.canRename)
        XCTAssertFalse(entry.canDelete)
        var changed = entry.definition
        changed.link = "#287743"
        try settings.updateTheme(id, definition: changed)

        for (target, slot) in [(ThemeTarget.editor, ThemeSlot.fixed), (.editor, .light),
                               (.preview, .light), (.preview, .dark)] {
            XCTAssertEqual(settings.themeChoice(for: target, slot: slot), id)
            XCTAssertEqual(settings.theme(for: target, slot: slot).definition?.link, "#287743")
        }
        XCTAssertNil(settings.editorLightTheme)
        XCTAssertNil(settings.previewLightTheme)
        XCTAssertEqual(settings.theme(for: .preview, slot: .fixed), .system)
        settings.deleteTheme(id)
        XCTAssertTrue(try XCTUnwrap(settings.themeLibraryEntry(id, for: .editor, appearance: .light)).isModified)

        settings.resetTheme(id)
        XCTAssertFalse(try XCTUnwrap(settings.themeLibraryEntry(id, for: .editor, appearance: .light)).isModified)
        XCTAssertEqual(settings.theme(for: .editor, slot: .fixed), base)
        XCTAssertEqual(settings.theme(for: .editor, slot: .light), base)
        XCTAssertEqual(settings.theme(for: .preview, slot: .dark), base)
    }

    func testEditedThemeRoundTripsThroughExistingExtensionJSON() throws {
        var source = AppEditorSettings()
        let id = source.newTheme(for: .editor, appearance: .dark)
        try source.renameTheme(id, to: "After Hours")
        var definition = try XCTUnwrap(source.themeLibraryEntry(id, for: .editor, appearance: .dark)?.definition)
        definition.body = definition.background
        try source.updateTheme(id, definition: definition)
        let exported = try source.themePackage(id, for: .editor, appearance: .dark)
        let data = try JSONEncoder().encode(exported)
        let decoded = try JSONDecoder().decode(DeclarativeExtension.self, from: data)
        try decoded.validate()
        XCTAssertEqual(decoded, exported)

        var target = AppEditorSettings()
        target.previewThemeFollowsAppearance = true
        let importedID = try target.importTheme(decoded, selecting: .preview, appearance: .dark)
        XCTAssertEqual(importedID, id)
        XCTAssertEqual(target.themeChoice(for: .preview, slot: .dark), id)
        XCTAssertEqual(target.theme(for: .preview, slot: .dark).definition, decoded.theme)
        XCTAssertTrue(target.extensionPackages?.isEmpty ?? true)
        XCTAssertEqual(try target.importTheme(decoded, selecting: .preview, appearance: .dark), id)
        XCTAssertEqual(target.themeOptions(for: .preview).map(\.id).filter { $0 == id }.count, 1)

        var extensions = AppEditorSettings()
        extensions.installExtension(decoded)
        extensions.selectTheme(.installed(decoded.id), for: .editor, slot: .fixed)
        XCTAssertEqual(extensions.theme(for: .editor, slot: .fixed).definition, decoded.theme)
    }

    func testEditingAndDeletingOneInstalledThemePreservesSnippetsAndTheOtherSelection() throws {
        let theme = PreviewThemePreset.githubLight.theme
        let snippet = DeclarativeExtension.Snippet(trigger: "signature", template: "Example")
        let first = DeclarativeExtension(id: "example.first", name: "First", theme: theme, snippets: [snippet])
        let second = DeclarativeExtension(id: "example.second", name: "Second", theme: theme)
        var settings = AppEditorSettings()
        let firstID = try settings.importTheme(first, selecting: .editor, appearance: .light)
        settings.installExtension(second)
        settings.selectTheme(.installed(second.id), for: .preview, slot: .fixed)
        try settings.renameTheme(firstID, to: "Updated")

        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .fixed), firstID)
        XCTAssertEqual(settings.theme(for: .editor, slot: .fixed).definition?.name, "Updated")
        XCTAssertEqual(settings.themeChoice(for: .preview, slot: .fixed), .installed(second.id))
        XCTAssertEqual(settings.theme(for: .preview, slot: .fixed).definition, theme)
        XCTAssertEqual(settings.effectiveSnippets.map(\.id), [snippet.id])

        settings.deleteTheme(firstID)
        XCTAssertEqual(settings.theme(for: .editor, slot: .fixed), .navy)
        XCTAssertEqual(settings.themeChoice(for: .preview, slot: .fixed), .installed(second.id))
        let snippetsPackage = try XCTUnwrap(settings.extensionPackages?.first { $0.id == first.id })
        XCTAssertNil(snippetsPackage.theme)
        XCTAssertEqual(snippetsPackage.snippets, [snippet])
    }

    func testReimportingThemeWithTheSameFileIDUpdatesSelectionsWithoutDuplicatingIt() throws {
        var settings = AppEditorSettings()
        let first = DeclarativeExtension(id: "example.reusable", name: "Reusable",
                                         theme: PreviewThemePreset.githubLight.theme)
        let id = try settings.importTheme(first, selecting: .editor, appearance: .light)
        var changed = first
        changed.theme = PreviewThemePreset.nord.theme
        XCTAssertEqual(try settings.importTheme(changed, selecting: .preview, appearance: .light), id)
        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .fixed), id)
        XCTAssertEqual(settings.theme(for: .editor, slot: .fixed).definition, changed.theme)
        XCTAssertEqual(settings.themeOptions(for: .preview).filter { $0.id == id }.count, 1)

        let snippet = DeclarativeExtension.Snippet(trigger: "hello", template: "Hello")
        changed.snippets = [snippet]
        let installed = try settings.importTheme(changed, selecting: .preview, appearance: .light)
        XCTAssertEqual(installed, .installed(changed.id))
        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .fixed), installed)
        XCTAssertFalse(settings.themeOptions(for: .preview).contains { $0.id == id })

        changed.snippets = []
        changed.theme = PreviewThemePreset.dracula.theme
        XCTAssertEqual(try settings.importTheme(changed, selecting: .preview, appearance: .light), installed)
        XCTAssertEqual(settings.theme(for: .editor, slot: .fixed).definition, changed.theme)
        XCTAssertEqual(settings.effectiveSnippets.map(\.id), [snippet.id])
    }

    func testInstallingExtensionReusesAnImportedThemeAndItsSelections() throws {
        var settings = AppEditorSettings()
        var package = DeclarativeExtension(id: "example.shared", name: "Shared",
                                           theme: PreviewThemePreset.githubLight.theme)
        let custom = try settings.importTheme(package, selecting: .editor, appearance: .light)
        settings.selectTheme(custom, for: .preview, slot: .dark)
        package.theme = PreviewThemePreset.nord.theme
        settings.installExtension(package)

        let installed = ThemeLibraryID.installed(package.id)
        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .fixed), installed)
        XCTAssertEqual(settings.themeChoice(for: .preview, slot: .dark), installed)
        XCTAssertEqual(settings.theme(for: .preview, slot: .dark).definition, package.theme)
        XCTAssertFalse(settings.themeOptions(for: .preview).contains { $0.id == custom })
    }

    func testEditingLegacyThemePromotesItsSelectionsAndRejectsInvalidChanges() throws {
        var settings = AppEditorSettings()
        let definition = PreviewThemePreset.nord.theme
        let legacy = ThemeLibraryID.legacy(definition)
        settings.editorLightTheme = .extensionTheme(definition)
        settings.previewDarkTheme = .extensionTheme(definition)
        XCTAssertThrowsError(try settings.renameTheme(legacy, to: " \n "))
        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .light), legacy)

        let custom = try settings.renameTheme(legacy, to: "Promoted")
        XCTAssertNotEqual(custom, legacy)
        XCTAssertEqual(settings.themeChoice(for: .editor, slot: .light), custom)
        XCTAssertEqual(settings.themeChoice(for: .preview, slot: .dark), custom)

        var edited = try XCTUnwrap(settings.themeLibraryEntry(custom, for: .editor, appearance: .light)?.definition)
        edited.background = "invalid"
        let before = settings
        XCTAssertThrowsError(try settings.updateTheme(custom, definition: edited))
        XCTAssertEqual(settings, before)
    }

    func testThemeArchiveRestoresAllSlotsAndOverridesWhileOlderArchivesKeepTheLibrary() throws {
        var source = AppEditorSettings()
        let id = source.newTheme(for: .preview, appearance: .light)
        for target in ThemeTarget.allCases {
            for slot in ThemeSlot.allCases { source.selectTheme(id, for: target, slot: slot) }
        }
        let navy = ThemeLibraryID.builtIn(.navy)
        var modifiedNavy = try XCTUnwrap(source.themeLibraryEntry(navy, for: .editor, appearance: .dark)?.definition)
        modifiedNavy.background = "#182039"
        try source.updateTheme(navy, definition: modifiedNavy)

        let localExtension = DeclarativeExtension(id: "example.local", name: "Local",
                                                  snippets: [.init(trigger: "local", template: "only here")])
        var destination = SettingsArchive.Snapshot()
        destination.app.extensionPackages = [localExtension]
        let data = try SettingsArchive(snapshot: .init(app: source), categories: [.themes]).encoded()
        let archive = try SettingsArchive(data: data)
        let imported = archive.merging(into: destination, categories: [.themes])
        XCTAssertEqual(imported.app.extensionPackages, [localExtension])
        XCTAssertEqual(imported.app.themeLibrarySettings, source.themeLibrarySettings)
        for target in ThemeTarget.allCases {
            for slot in ThemeSlot.allCases { XCTAssertEqual(imported.app.themeChoice(for: target, slot: slot), id) }
        }

        let oldJSON = """
        {"format":"MKTownEditor-settings","categories":{"themes":{
          "editorTheme":null,"editorLightTheme":null,"editorDarkTheme":null,
          "previewTheme":null,"previewLightTheme":null,"previewDarkTheme":null}}}
        """
        let oldArchive = try SettingsArchive(data: Data(oldJSON.utf8))
        let reset = oldArchive.merging(into: imported, categories: [.themes])
        XCTAssertEqual(reset.app.themeChoice(for: .editor, slot: .fixed), navy)
        XCTAssertEqual(reset.app.theme(for: .editor, slot: .fixed).definition?.background, "#182039")
        XCTAssertEqual(reset.app.theme(for: .preview, slot: .fixed), .system)
        XCTAssertTrue(reset.app.themeOptions(for: .preview).contains { $0.id == id })
    }

    func testThemeOnlyArchiveDoesNotAssociateUninstalledThemeWithAnIdenticallyColoredPackage() throws {
        let theme = PreviewThemePreset.githubLight.theme
        let archivedPackage = DeclarativeExtension(id: "example.archived", name: "Archived", theme: theme)
        let localPackage = DeclarativeExtension(id: "example.local", name: "Local", theme: theme)
        var source = SettingsArchive.Snapshot()
        source.app.installExtension(archivedPackage, selectingThemeFor: \.previewTheme)
        var destination = SettingsArchive.Snapshot()
        destination.app.installExtension(localPackage)

        let data = try SettingsArchive(snapshot: source, categories: [.themes]).encoded()
        let archive = try SettingsArchive(data: data)
        var imported = archive.merging(into: destination, categories: [.themes]).app
        XCTAssertEqual(imported.themeChoice(for: .preview, slot: .fixed), .legacy(theme))
        try imported.renameTheme(.installed(localPackage.id), to: "Changed locally")
        XCTAssertEqual(imported.theme(for: .preview, slot: .fixed).definition, theme)
        XCTAssertEqual(imported.themeChoice(for: .preview, slot: .fixed), .legacy(theme))
    }
}
