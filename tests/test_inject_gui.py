import json
import plistlib
import sys
import subprocess
from unittest.mock import patch
import tempfile
import tkinter as tk
import unittest
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "tests"))

import inject_ipa  # noqa: E402
import inject_ipa_gui  # noqa: E402
import macho_inject  # noqa: E402
from test_macho_inject import make_minimal_arm64_exe, verify_adhoc_signature  # noqa: E402


def create_mock_ipa(ipa_path, *, plist=None):
    main_bin = make_minimal_arm64_exe(cryptid=0, with_rpath=True, with_code_sig=True)
    app_plist = plist if plist is not None else plistlib.dumps({
        "CFBundleIdentifier": "com.playthebazaar.TheBazaar",
        "CFBundleExecutable": "TheBazaar",
        "CFBundleShortVersionString": "1.0.10",
        "CFBundleVersion": "13334",
    })
    unity_plist = plistlib.dumps({"NSPrincipalClass": "UnityFramework"})
    with ZipFile(ipa_path, "w") as archive:
        archive.writestr("Payload/TheBazaar.app/Info.plist", app_plist)
        archive.writestr("Payload/TheBazaar.app/Frameworks/UnityFramework.framework/Info.plist", unity_plist)
        archive.writestr("Payload/TheBazaar.app/TheBazaar", main_bin)
        archive.writestr("Payload/TheBazaar.app/Data/dummy.dat", b"asset-payload" * 16)


def create_mock_plugin_dir(plugin_dir, version="0.5.0"):
    plugin_dir.mkdir(parents=True, exist_ok=True)
    (plugin_dir / "BazaarPlusPlus.dylib").write_bytes(b"fake-dylib-payload")
    bundle = plugin_dir / "BPPCatalog.bundle"
    bundle.mkdir(exist_ok=True)
    (bundle / "host.html").write_text("<html>ok</html>", encoding="utf-8")
    (plugin_dir / "plugin.json").write_text(
        json.dumps({"name": "BazaarPlusPlus", "version": version, "build": "bpp-test"}),
        encoding="utf-8",
    )


class InjectGuiTests(unittest.TestCase):
    def test_inject_ipa_progress_and_overwrite(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            stock_ipa = tmp_dir / "TheBazaar.ipa"
            plugin_dir = tmp_dir / "plugin"
            out_ipa = tmp_dir / "TheBazaar-BPP-v0.5.0.ipa"
            create_mock_ipa(stock_ipa)
            create_mock_plugin_dir(plugin_dir, version="0.5.0")

            self.assertEqual(inject_ipa.default_output_path(stock_ipa, plugin_dir), out_ipa)
            self.assertEqual(inject_ipa.read_plugin_meta(plugin_dir).get("version"), "0.5.0")

            events = []
            record = inject_ipa.inject_ipa(
                stock_ipa,
                plugin_dir,
                out_ipa,
                overwrite=False,
                progress=lambda frac, msg: events.append((frac, msg)),
            )
            self.assertTrue(out_ipa.is_file())
            self.assertEqual(record["pluginVersion"], "0.5.0")
            self.assertGreaterEqual(len(events), 4)
            fractions = [f for f, _ in events]
            self.assertEqual(fractions, sorted(fractions))
            self.assertEqual(fractions[-1], 1.0)

            with ZipFile(out_ipa) as archive, ZipFile(stock_ipa) as stock:
                key = "Payload/TheBazaar.app/Info.plist"
                self.assertEqual(archive.read(key), stock.read(key))
                names = set(archive.namelist())
                self.assertIn("Payload/TheBazaar.app/Frameworks/BazaarPlusPlus.dylib", names)
                self.assertIn("Payload/TheBazaar.app/BPPCatalog.bundle/host.html", names)
                info = verify_adhoc_signature(archive.read("Payload/TheBazaar.app/TheBazaar"))
                self.assertIn("@rpath/BazaarPlusPlus.dylib", info["dylibs"])

            with self.assertRaises(FileExistsError):
                inject_ipa.inject_ipa(stock_ipa, plugin_dir, out_ipa, overwrite=False)

            record2 = inject_ipa.inject_ipa(stock_ipa, plugin_dir, out_ipa, overwrite=True)
            self.assertEqual(record2["path"], str(out_ipa.resolve()))

    def test_game_mode_cli_and_integrity(self):
        with tempfile.TemporaryDirectory() as tmp:
            stock, plugin, out = (Path(tmp) / name for name in ("input.ipa", "plugin", "out.ipa"))
            create_mock_plugin_dir(plugin)
            create_mock_ipa(stock)
            subprocess.run([sys.executable, inject_ipa.__file__, stock, plugin, out, "--game-mode"],
                           check=True, capture_output=True)
            key = "Payload/TheBazaar.app/Info.plist"
            with ZipFile(stock) as original, ZipFile(out) as updated:
                expected = plistlib.loads(original.read(key))
                expected.update(LSSupportsGameMode=True, LSApplicationCategoryType="public.app-category.games")
                self.assertEqual(plistlib.loads(updated.read(key)), expected)
                for name in original.namelist():
                    if name != key and not name.endswith("/TheBazaar"):
                        self.assertEqual(updated.read(name), original.read(name))

            # Replace a payload before ZIP compression, so its own ZIP CRC remains valid.
            previous = out.read_bytes()
            write = ZipFile.writestr
            def corrupt(archive, entry, data, **kwargs):
                return write(archive, entry, b"changed" if entry.filename == key else data, **kwargs)
            with patch.object(ZipFile, "writestr", corrupt), self.assertRaisesRegex(ValueError, "Game Mode"):
                inject_ipa.inject_ipa(stock, plugin, out, game_mode=True, overwrite=True)
            self.assertEqual(out.read_bytes(), previous)
            for bad in (b"broken", plistlib.dumps([])):
                create_mock_ipa(stock, plist=bad)
                with self.assertRaises((plistlib.InvalidFileException, ValueError)):
                    inject_ipa.inject_ipa(stock, plugin, out, game_mode=True, overwrite=True)
                self.assertEqual(out.read_bytes(), previous)

    def test_gui_app_instantiation(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            stock_ipa = tmp_dir / "StockGame.ipa"
            plugin_dir = tmp_dir / "plugin"
            create_mock_ipa(stock_ipa)
            create_mock_plugin_dir(plugin_dir, version="0.5.0")

            try:
                root = tk.Tk()
            except tk.TclError as exc:
                self.skipTest(f"Tk display unavailable: {exc}")
            root.withdraw()
            try:
                app = inject_ipa_gui.InjectorApp(root, initial_ipa=stock_ipa, initial_plugin=plugin_dir)
                root.update_idletasks()
                self.assertEqual(app.stock_var.get(), str(stock_ipa.resolve()))
                self.assertEqual(app.output_var.get(), str((tmp_dir / "StockGame-BPP-v0.5.0.ipa").resolve()))
                self.assertIn("v0.5.0", app.plugin_badge_var.get())
            finally:
                root.destroy()


if __name__ == "__main__":
    unittest.main()
