import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import build_injector  # noqa: E402
import build_plugin  # noqa: E402


class ShortcutLayoutTests(unittest.TestCase):
    def test_launcher_uses_compiled_shortcut_layout(self):
        # Pixel positions and safe-area containment are exercised in test_overlay_layout.c.
        self.assertIn("OverlayLayoutMath.c", build_plugin.C_SOURCES)
        source = (ROOT / "src/ios/Launcher.m").read_text(encoding="utf8")
        self.assertIn("BPPComputeShortcutsLayout(", source)
        self.assertIn("CatalogShortcutTarget, self.hudInRun", source)
        self.assertIn("BOOL showTenWin = layout.showTenWin", source)
        self.assertIn("if (showTenWin) self.tenWinEntry.frame = ViewRect(layout.tenWin)", source)
        self.assertIn("self.tenWinEntry.hidden = !showTenWin", source)


class InjectorPackageTests(unittest.TestCase):
    def test_injector_zip_contains_only_desktop_tools_and_docs(self):
        with tempfile.TemporaryDirectory() as tmp:
            version = build_plugin.read_plugin_version()
            output = build_injector.build_injector(Path(tmp))
            self.assertEqual(output.name, f"BazaarPlusPlus-iOS-v{version}-injector.zip")
            with ZipFile(output) as archive:
                self.assertIsNone(archive.testzip())
                self.assertCountEqual(archive.namelist(), [
                    "inject_ipa.py", "inject_ipa_gui.py", "macho_inject.py",
                    "BPP-Injector.bat", "README.md", "LICENSE",
                ])
                for filename in ("inject_ipa.py", "inject_ipa_gui.py", "macho_inject.py"):
                    self.assertEqual(archive.read(filename), (ROOT / "scripts" / filename).read_bytes())
                self.assertIn(f"BazaarPlusPlus-iOS-v{version}-plugin.zip",
                              archive.read("README.md").decode("utf-8"))


class HistoryBundleTests(unittest.TestCase):
    def test_rejects_host_without_history_assets(self):
        with tempfile.TemporaryDirectory() as tmp:
            panel = Path(tmp)
            required = ("history-panel.mjs", "history.css", "battle-result-badges.png",
                        "run-state-badges.png", "history-menu.png", "BazaarPlusPlus-LICENSE.txt")
            for source in (ROOT / "src/panel").iterdir():
                if source.name not in required:
                    (panel / source.name).touch()
            for asset in ("catalog.json", "catalog-shortcut.png"):
                (panel / asset).touch()
            for name in required:
                with self.assertRaises(FileNotFoundError) as missing:
                    build_plugin.validate_panel(panel, "source")
                self.assertEqual(missing.exception.args[0], panel / name)
                (panel / name).touch()


class BuildPluginToolchainTests(unittest.TestCase):
    def test_qol_sources_linked_once(self):
        self.assertEqual(build_plugin.C_SOURCES.count("TooltipDockMath.c"), 1)
        for name in ("TooltipDock.m", "DisplayTuning.m", "TooltipExtras.m", "QoL.m"):
            self.assertEqual(build_plugin.OBJC_SOURCES.count(name), 1)
            self.assertTrue((ROOT / "src/ios" / name).is_file())

    def test_resolves_windows_llvm_tools(self):
        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp)
            clang = bin_dir / "clang.exe"
            linker = bin_dir / "ld64.lld.exe"
            clang.touch()
            linker.touch()
            tools = build_plugin.resolve_toolchain(bin_dir, platform="win32")
            self.assertEqual((tools.clang, tools.linker, tools.codesign), (clang, linker, None))

    def test_resolves_xcode_clang_and_native_linker(self):
        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp)
            clang = bin_dir / "clang"
            linker = bin_dir / "ld"
            clang.touch()
            linker.touch()
            tools = build_plugin.resolve_toolchain(bin_dir, platform="darwin")
            self.assertEqual((tools.clang, tools.linker, tools.codesign),
                             (clang, linker, Path("/usr/bin/codesign")))

    def test_objective_c_uses_subframework_search_only_when_present(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp) / "iPhoneOS.sdk"
            clang = Path(tmp) / "clang"
            command = build_plugin.compile_command(clang, sdk, "15.0", objective_c=True)
            self.assertEqual(command[:6], [str(clang), "--no-default-config", "-target",
                                          "arm64-apple-ios15.0", "-isysroot", str(sdk)])
            self.assertNotIn("-iframework", command)
            subframeworks = sdk / "System/Library/SubFrameworks"
            subframeworks.mkdir(parents=True)
            command = build_plugin.compile_command(clang, sdk, "15.0", objective_c=True)
            self.assertEqual(command[-2:], ["-iframework", str(subframeworks)])

    def test_native_link_command_signs_and_verifies_ios_dylib(self):
        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp)
            sdk = bin_dir / "iPhoneOS.sdk"
            out = bin_dir / "BazaarPlusPlus.dylib"
            obj = bin_dir / "probe.o"
            for tool in ("clang", "ld"):
                (bin_dir / tool).touch()
            tools = build_plugin.resolve_toolchain(bin_dir, platform="darwin")
            with patch("build_plugin.subprocess.run") as run:
                build_plugin.link_dylib(tools, sdk, out, "15.0", "26.2", [obj])
            link, sign, verify = run.call_args_list
            self.assertEqual(link.args[0][:11],
                             [str(bin_dir / "ld"), "-dylib", "-arch", "arm64",
                              "-platform_version", "ios", "15.0", "26.2", "-syslibroot",
                              str(sdk), "-install_name"])
            self.assertIn("@rpath/BazaarPlusPlus.dylib", link.args[0])
            self.assertNotIn("-adhoc_codesign", link.args[0])
            self.assertEqual(link.args[0][-3:], ["-o", str(out), str(obj)])
            self.assertEqual(sign.args[0], [str(tools.codesign), "--force", "--sign", "-", str(out)])
            self.assertEqual(verify.args[0], [str(tools.codesign), "--verify", "--strict", str(out)])
            self.assertTrue(all(call.kwargs["check"] for call in (link, sign, verify)))

    def test_sdk_version_prefers_explicit_then_json_then_plist(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp)
            settings_json = sdk / "SDKSettings.json"
            settings_plist = sdk / "SDKSettings.plist"
            settings_json.write_text('{"Version":"26.4"}', encoding="utf-8")
            settings_plist.write_bytes(plistlib.dumps({"Version": "18.5"}))
            self.assertEqual(build_plugin.resolve_sdk_version(sdk, "27.0"), "27.0")
            self.assertEqual(build_plugin.resolve_sdk_version(sdk), "26.4")
            settings_json.write_text('{"Version":"unknown"}', encoding="utf-8")
            self.assertEqual(build_plugin.resolve_sdk_version(sdk), "18.5")
            settings_json.write_text("{", encoding="utf-8")
            settings_plist.write_text('<?xml version="1.0"?><plist>', encoding="utf-8")
            self.assertEqual(build_plugin.resolve_sdk_version(sdk), "26.2.0")
