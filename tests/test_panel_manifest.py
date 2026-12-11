import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import panel_manifest


class PanelManifestTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.root), *args], text=True).strip()

    def commit(self):
        self.git("add", "src")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "Test input")
        return self.git("rev-parse", "HEAD")

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(panel_manifest, "ROOT", self.root))
        self.git("init", "-q")
        pin = self.root / "src/CatalogCore/upstream-revision.txt"
        pin.parent.mkdir(parents=True)
        pin.write_text("pinned-core", encoding="utf-8")
        self.panel_source = self.root / "src/panel/index.html"
        self.panel_source.parent.mkdir()
        self.panel_source.write_text("panel", encoding="utf-8")
        self.panel_revision = self.commit()
        self.bundle = self.root / "BPPCatalog.bundle"
        self.bundle.mkdir()
        self.asset = self.bundle / "index.html"
        self.asset.write_text("panel", encoding="utf-8")
        panel_manifest.stamp(self.bundle, "pinned-core")
        (self.bundle / "build.json").write_text(json.dumps({"build": "published"}), encoding="utf-8")

    def test_reuses_published_bundle_for_native_only_changes(self):
        native_source = self.root / "src/ios/Launcher.m"
        native_source.parent.mkdir()
        native_source.write_text("native source", encoding="utf-8")
        source_revision = self.commit()
        inputs = panel_manifest.verify(self.bundle, source_revision, reuse=True)
        self.assertEqual(inputs["sourceRevision"], self.panel_revision)
        self.assertNotIn("build.json", inputs["files"])
        with self.assertRaises(ValueError):
            panel_manifest.verify(self.bundle, source_revision)

    def test_rejects_reuse_when_panel_sources_changed(self):
        self.panel_source.write_text("new panel", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "panel sources differ"):
            panel_manifest.verify(self.bundle, self.commit(), reuse=True)

    def test_rejects_modified_bundle_assets(self):
        self.asset.write_text("modified copy", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "Panel assets or build revisions changed"):
            panel_manifest.verify(self.bundle, self.panel_revision, reuse=True)
