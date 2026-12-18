"""Test the app bundle assembly without building the main app."""

import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

from test_xcode_project import project_objects


REPOSITORY = Path(__file__).resolve().parents[1]
SCRIPT = REPOSITORY / "Tools" / "make-app-bundle.sh"


def configurations(project, owner):
    """Map configuration names to the build settings of a configuration list in project.pbxproj."""
    objects = project_objects(project)
    kind, name = re.fullmatch(r'(PBXProject|PBXNativeTarget) "([^"]+)"', owner).groups()
    target = next(obj for obj in objects.values() if obj.get("isa") == kind
                  and (kind == "PBXProject" or obj.get("name") == name))
    identifiers = objects[target["buildConfigurationList"]]["buildConfigurations"]
    return {objects[key]["name"]: objects[key]["buildSettings"] for key in identifiers}


def app_target_build_settings():
    """Return the settings the Debug and Release builds of the Xcode app target agree on."""
    project = (REPOSITORY / "MKTownEditor.xcodeproj" / "project.pbxproj").read_text()
    project_level = configurations(project, 'PBXProject "MKTownEditor"')
    target = configurations(project, 'PBXNativeTarget "MKTownEditor"')
    merged = [{**project_level[name], **settings} for name, settings in target.items()]
    return {key: value for key, value in merged[0].items()
            if all(other.get(key) == value for other in merged)}


class MakeAppBundleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        cls.fixture = Path(temporary.name).resolve() / "MKTownEditor"
        cls.fixture_source = cls.fixture.with_suffix(".c")
        cls.fixture_source.write_text("int main(void) { return 0; }\n")
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", str(cls.fixture_source), "-o", str(cls.fixture)],
                       check=True, capture_output=True)

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.products = self.root / "products with spaces"
        self.products.mkdir()
        shutil.copy2(self.fixture, self.products / "MKTownEditor")
        for name in ("MKTownEditor_MKTownEditor", "SwiftMath_SwiftMath"):
            resources = self.products / f"{name}.bundle" / "Contents" / "Resources"
            resources.mkdir(parents=True)
            (resources / "resource.txt").write_text(name)
        english = self.products / "MKTownEditor_MKTownEditor.bundle" / "Contents" / "Resources" / "en.lproj"
        english.mkdir()
        (english / "Localizable.strings").write_text('"保存" = "Save";\n')
        swift_math_french = self.products / "SwiftMath_SwiftMath.bundle" / "Contents" / "Resources" / "fr.lproj"
        swift_math_french.mkdir()
        (self.products / "MKTownEditor.swiftmodule").write_text("not a resource bundle")
        self.app = self.root / "build" / "MKTownEditor.app"

    def run_script(self, *arguments, script=SCRIPT):
        return subprocess.run(["/bin/bash", str(script), *arguments], cwd=self.root,
                              env={**os.environ, "PATH": "/usr/bin:/bin"},
                              capture_output=True, text=True)

    def info(self):
        with (self.app / "Contents" / "Info.plist").open("rb") as file:
            return plistlib.load(file)

    def test_expands_info_plist_with_the_xcode_app_target_settings(self):
        result = self.run_script(str(self.products), str(self.app))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.app))
        text = (self.app / "Contents" / "Info.plist").read_text()
        self.assertNotIn("$(", text)
        settings = app_target_build_settings()
        info = self.info()
        self.assertEqual(info["CFBundleExecutable"], "MKTownEditor")
        self.assertEqual(settings["PRODUCT_NAME"], "$(TARGET_NAME)")
        self.assertEqual(info["CFBundleName"], "MKTownEditor")
        self.assertEqual(info["CFBundleIdentifier"], settings["PRODUCT_BUNDLE_IDENTIFIER"])
        self.assertEqual(info["LSMinimumSystemVersion"], settings["MACOSX_DEPLOYMENT_TARGET"])
        catalog = json.loads((REPOSITORY / "Sources" / "MKTownEditor" / "Localizable.xcstrings").read_text())
        self.assertEqual(info["CFBundleDevelopmentRegion"], catalog["sourceLanguage"])
        self.assertEqual(info["NSServices"][0]["NSPortName"], info["CFBundleName"])
        self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["mktowneditor"])
        self.assertTrue(info["NSAppleScriptEnabled"])
        usage = "NSAppleEventsUsageDescription"
        messages = json.loads((REPOSITORY / "Sources" / "MKTownEditor" / "InfoPlist.xcstrings").read_text())
        localizations = messages["strings"][usage]["localizations"]
        self.assertEqual(info[usage], localizations["ja"]["stringUnit"]["value"])
        self.assertTrue(localizations["en"]["stringUnit"]["value"])
        entitlement = "com.apple.security.automation.apple-events"
        expected = plistlib.loads((REPOSITORY / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
        actual = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", str(self.app)],
                                         stderr=subprocess.PIPE)
        self.assertTrue(expected[entitlement])
        self.assertTrue(plistlib.loads(actual)[entitlement])
        dictionary = info["OSAScriptingDefinition"]
        self.assertEqual(dictionary, "MKTownEditor.sdef")
        self.assertEqual((self.app / "Contents" / "Resources" / dictionary).read_bytes(),
                         (REPOSITORY / "Support" / dictionary).read_bytes())
        self.assertIn("NSLocalNetworkUsageDescription", info)
        self.assertEqual((self.app / "Contents" / "PkgInfo").read_text(), "APPL????")

    def test_places_executable_and_resource_bundles_where_bundle_module_looks(self):
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        executable = self.app / "Contents" / "MacOS" / "MKTownEditor"
        self.assertTrue(os.access(executable, os.X_OK))
        resources = self.app / "Contents" / "Resources"
        self.assertEqual(sorted(path.name for path in resources.iterdir()),
                         ["AppIcon.icns", "Assets.car", "MKTownEditor.sdef", "MKTownEditor_MKTownEditor.bundle",
                          "SwiftMath_SwiftMath.bundle", "en.lproj"])
        self.assertEqual(
            (resources / "SwiftMath_SwiftMath.bundle" / "Contents" / "Resources" / "resource.txt")
            .read_text(), "SwiftMath_SwiftMath")

    def test_packages_a_runnable_command_for_the_apps_architectures(self):
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-arch", "arm64", "-arch", "x86_64",
                        str(self.fixture_source), "-o", str(self.products / "MKTownEditor")],
                       check=True, capture_output=True)
        result = self.run_script(str(self.products), str(self.app))
        self.assertEqual(result.returncode, 0, result.stderr)
        helper = self.app / "Contents" / "MacOS" / "mktown-open"
        self.assertTrue(os.access(helper, os.X_OK))
        architectures = subprocess.check_output(["xcrun", "lipo", "-archs", str(helper)], text=True)
        self.assertEqual(set(architectures.split()), {"arm64", "x86_64"})
        command = subprocess.run([str(helper), "--help"], capture_output=True, text=True)
        self.assertEqual(command.returncode, 0, command.stderr)
        self.assertIn("Usage: mktown-open", command.stdout)

    def test_copies_the_app_string_tables_to_the_main_bundle(self):
        """SwiftUI resolves `Text` keys in Bundle.main, so the tables cannot stay in the module bundle."""
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        table = self.app / "Contents" / "Resources" / "en.lproj" / "Localizable.strings"
        self.assertEqual(table.read_text(), '"保存" = "Save";\n')
        self.assertFalse((self.app / "Contents" / "Resources" / "fr.lproj").exists())
        self.assertEqual(self.info()["CFBundleLocalizations"], ["ja", "en"])

    def test_copies_string_tables_from_a_flat_resource_bundle(self):
        module = self.products / "MKTownEditor_MKTownEditor.bundle"
        shutil.rmtree(module)
        (module / "en.lproj").mkdir(parents=True)
        (module / "en.lproj" / "Localizable.strings").write_text("flat")
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        self.assertEqual((self.app / "Contents" / "Resources" / "en.lproj" / "Localizable.strings")
                         .read_text(), "flat")

    def test_compiles_the_app_icon_as_the_xcode_build_does(self):
        """Finder and the Dock read Assets.car on macOS 26 and later and AppIcon.icns before that."""
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        name = app_target_build_settings()["ASSETCATALOG_COMPILER_APPICON_NAME"]
        info = self.info()
        self.assertEqual(info["CFBundleIconName"], name)
        self.assertEqual(info["CFBundleIconFile"], name)
        resources = self.app / "Contents" / "Resources"
        self.assertGreater((resources / f"{name}.icns").stat().st_size, 0)
        self.assertGreater((resources / "Assets.car").stat().st_size, 0)
        assets = subprocess.run(["xcrun", "assetutil", "--info", str(resources / "Assets.car")],
                                capture_output=True, text=True)
        self.assertEqual(assets.returncode, 0, assets.stderr)
        self.assertIn(f'"Name" : "{name}"', assets.stdout)

    def test_executable_recording_an_old_sdk_fails_without_creating_a_bundle(self):
        """SwiftPM links with --sysroot, so clang records the deployment target as the SDK version.
        AppKit would then draw the pre-Liquid Glass compatibility look (docs/swiftpm-sdk-version.md)."""
        executable = self.products / "MKTownEditor"
        subprocess.run(["xcrun", "vtool", "-set-build-version", "macos", "14.0", "14.0", "-replace",
                        "-output", str(executable), str(self.fixture)],
                       check=True, capture_output=True)
        result = self.run_script(str(self.products), str(self.app))
        self.assertEqual(result.returncode, 1)
        self.assertIn("records SDK 14.0", result.stderr)
        self.assertIn("-isysroot", result.stderr)
        self.assertFalse(self.app.exists())

    def test_markdown_document_icon_is_badged_with_the_compiled_app_icon(self):
        """Finder draws a Markdown file's icon from these keys when this app is the default handler."""
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        info = self.info()
        markdown = "net.daringfireball.markdown"
        claims = [claim for claim in info["CFBundleDocumentTypes"] if markdown in claim["LSItemContentTypes"]]
        self.assertEqual([claim.get("CFBundleTypeIconSystemGenerated") for claim in claims], [True])
        declarations = [declaration for declaration in info["UTImportedTypeDeclarations"]
                        if declaration["UTTypeIdentifier"] == markdown]
        self.assertEqual(len(declarations), 1)
        # The badge has to name an image that actool put into Assets.car.
        self.assertEqual(declarations[0]["UTTypeIcons"]["UTTypeIconBadgeName"], info["CFBundleIconName"])

    def test_missing_app_icon_fails_without_creating_a_bundle(self):
        project = self.root / "project"
        (project / "Tools").mkdir(parents=True)
        (project / "Support").mkdir()
        script = project / "Tools" / "make-app-bundle.sh"
        shutil.copy2(SCRIPT, script)
        shutil.copy2(REPOSITORY / "Support" / "Info.plist", project / "Support" / "Info.plist")
        result = self.run_script(str(self.products), str(self.app), script=script)
        self.assertEqual(result.returncode, 1)
        self.assertIn("actool could not compile", result.stderr)
        self.assertFalse(self.app.exists())
        self.assertEqual(list(self.app.parent.iterdir()), [])

    def test_signs_the_bundle_ad_hoc(self):
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        verify = subprocess.run(["codesign", "--verify", "--deep", "--strict", str(self.app)],
                                capture_output=True, text=True)
        self.assertEqual(verify.returncode, 0, verify.stderr)
        details = subprocess.run(["codesign", "--display", "--verbose=2", str(self.app)],
                                 capture_output=True, text=True)
        self.assertIn("Signature=adhoc", details.stderr)
        self.assertIn("Identifier=com.mktown.editor", details.stderr)

    def test_replaces_a_previous_bundle_without_leaving_staging_files(self):
        stale = self.app / "Contents" / "Resources" / "Stale.bundle"
        stale.mkdir(parents=True)
        self.assertEqual(self.run_script(str(self.products), str(self.app)).returncode, 0)
        self.assertFalse(stale.exists())
        self.assertEqual([path.name for path in self.app.parent.iterdir()], ["MKTownEditor.app"])

    def test_missing_executable_fails_and_keeps_the_previous_bundle(self):
        (self.products / "MKTownEditor").unlink()
        previous = self.app / "Contents" / "Info.plist"
        previous.parent.mkdir(parents=True)
        previous.write_text("previous")
        result = self.run_script(str(self.products), str(self.app))
        self.assertEqual(result.returncode, 1)
        self.assertIn("swift build", result.stderr)
        self.assertEqual(previous.read_text(), "previous")

    def test_unknown_build_setting_in_info_plist_fails(self):
        project = self.root / "project"
        (project / "Tools").mkdir(parents=True)
        (project / "Support").mkdir()
        script = project / "Tools" / "make-app-bundle.sh"
        shutil.copy2(SCRIPT, script)
        template = (REPOSITORY / "Support" / "Info.plist").read_text()
        (project / "Support" / "Info.plist").write_text(
            template.replace("<string>1.0</string>", "<string>$(MARKETING_VERSION)</string>"))
        result = self.run_script(str(self.products), str(self.app), script=script)
        self.assertEqual(result.returncode, 1)
        self.assertIn("$(MARKETING_VERSION)", result.stderr)
        self.assertFalse(self.app.exists())
        self.assertEqual(list(self.app.parent.iterdir()), [])

    def test_invalid_arguments_print_usage(self):
        for arguments in [(), (str(self.products),), ("", str(self.app)),
                          (str(self.products), str(self.app), "extra")]:
            with self.subTest(arguments=arguments):
                result = self.run_script(*arguments)
                self.assertEqual(result.returncode, 2)
                self.assertIn("Usage:", result.stderr)
                self.assertFalse(self.app.exists())


if __name__ == "__main__":
    unittest.main()
