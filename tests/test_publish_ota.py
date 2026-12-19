import base64
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import publish_ota as ota  # noqa: E402


class PublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)
        self.root = self.tmp / "BazaarPlusPlus-iOS-v1.0.0-plugin"
        self.panel = self.root / ota.BUNDLE
        self.full = self.root.with_name(self.root.name + ".zip")
        self.record = self.tmp / "plugin.build.json"
        self.base = self.tmp / "panel-inputs.json"
        self.config = self.tmp / "bark.env"
        self.output = self.tmp / "output"
        self.patch = self.output / "BazaarPlusPlus-iOS-v1.0.0-patch.zip"
        for name in ["art/a.png", "_framework/lib.wasm", "index.html", "test.js", "panel.mjs",
                     "panel.css", "badge.png", "BazaarPlusPlus-LICENSE.txt", *ota.DATA]:
            path = self.panel / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        for name in (ota.DYLIB, "LICENSE", "INSTALL.md"):
            (self.root / name).write_text(name)
        self.build()
        self.base.write_bytes((self.panel / ota.STAMP).read_bytes())
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.gh = self.enterContext(patch.object(subprocess, "run"))
        self.opener = self.enterContext(patch.object(ota, "build_opener"))
        self.opener.return_value.open.return_value.__enter__.return_value.read.return_value = b'{"code":200}'
        self.log = io.StringIO()
        self.enterContext(redirect_stderr(self.log))
        self.enterContext(redirect_stdout(self.log))

    def build(self):
        files = ota.panel_hashes(self.panel)
        files.pop("build.json", None)
        meta = dict(version="1.0.0", build="marker", sourceRevision="a"*40, coreRevision="b"*40)
        stamp = dict(files=files, sourceRevision="c"*40, coreRevision=meta["coreRevision"])
        (self.panel / ota.STAMP).write_bytes(ota.encode(stamp))
        build = dict(meta, panelSourceRevision=stamp["sourceRevision"], catalogSha256=files["catalog.json"],
                     tenWinCorpus={"sha256": files["ten-win-builds.json"]})
        (self.panel / "build.json").write_bytes(ota.encode(build))
        dylib = self.root / ota.DYLIB
        plugin = dict(meta, bundleManifest=build, dylib=ota.DYLIB, bundle=ota.BUNDLE,
                      dylibSha256=ota.digest(dylib), dylibBytes=dylib.stat().st_size,
                      bundleFileCount=len(files)+2)
        (self.root / "plugin.json").write_bytes(ota.encode(plugin))
        with ZipFile(self.full, "w") as archive:
            for entry in self.root.rglob("*"):
                if entry.is_file():
                    archive.write(entry, entry.relative_to(self.root))
        self.record.write_bytes(ota.encode(dict(plugin, pluginDir=str(self.root), zipPath=str(self.full),
                                                zipSha256=ota.digest(self.full), zipBytes=self.full.stat().st_size)))

    def cli(self, *opts, base=True):
        args = [self.record, "--output", self.output, "--bark-env", self.config, *opts]
        if base and "--base-manifest" not in opts:
            args.extend(["--base-manifest", self.base])
        return ota.main(list(map(str, args)))

    def test_dry_run_and_every_entry(self):
        with patch.object(ota, "notify") as notify:
            self.assertEqual(self.cli("--dry-run", "--upload-full"), 0)
            self.gh.assert_not_called()
            notify.assert_not_called()
            self.opener.assert_not_called()
        with ZipFile(self.patch) as z:
            self.assertIsNone(z.testzip())
            expected = {p.name for p in self.panel.iterdir() if p.is_file()} - ota.DATA
            names = {ota.DYLIB, "plugin.json"} | {f"{ota.BUNDLE}/{n}" for n in expected}
            self.assertCountEqual(z.namelist(), names | {"patch.json"})
            manifest = json.loads(z.read("patch.json"))
            self.assertEqual(manifest["files"], {n: ota.digest(self.root / n) for n in names})
            self.assertEqual(set(manifest["omitted"]), set(ota.TREES))
            for name in names:
                self.assertEqual(ota.sha(z.read(name)), manifest["files"][name])
        checksum = ota.digest(self.patch)
        self.assertEqual(self.cli("--dry-run", base=False), 0)
        self.assertEqual(checksum, ota.digest(self.patch))

    def test_changes_to_shipped_files_and_supported_baselines(self):
        for path in [self.panel / "test.js", self.panel / "panel.css", self.root / ota.DYLIB]:
            path.write_text("new")
        self.build()
        for path in (self.base, self.record, self.panel / "build.json"):
            self.assertEqual(self.cli("--dry-run", "--base-manifest", path), 0)

    def test_resource_add_modify_delete_and_stale_manifest(self):
        for name in ("art/a.png", "_framework/lib.wasm"):
            original = self.panel / name
            sibling = original.with_name("extra")
            sibling.write_text("also in baseline")
            self.build()
            self.base.write_bytes((self.panel / ota.STAMP).read_bytes())
            for change in ("add", "modify", "delete"):
                with self.subTest(name=name, change=change):
                    path = original.with_name("added") if change == "add" else original
                    if change == "delete":
                        path.unlink()
                    else:
                        path.write_text("changed")
                    self.assertEqual(self.cli("--include-data"), 1)
                    self.build()
                    self.assertEqual(self.cli("--include-data", "--upload-full"), 1)
                    self.assertIn("--full", self.log.getvalue())
                    if change == "add":
                        path.unlink()
                    original.write_text(name)
                    self.build()
        self.gh.assert_not_called()

    def test_changed_large_data(self):
        for name in sorted(ota.DATA):
            (self.panel / name).write_text("different")
            self.build()
            self.assertEqual(self.cli("--dry-run"), 1)
            self.assertEqual(self.cli("--dry-run", "--include-data"), 0)
            with ZipFile(self.patch) as archive:
                self.assertEqual(archive.read(f"{ota.BUNDLE}/{name}"), b"different")
            (self.panel / name).write_text(name)

    def test_missing_evidence_and_damaged_archives(self):
        self.assertEqual(self.cli(base=False), 1)
        for content in ({}, {"files": {}}, ota.read(self.panel / "build.json")):
            self.base.write_bytes(ota.encode(content))
            self.assertEqual(self.cli(), 1)
        self.full.write_bytes(b"damaged")
        self.assertEqual(self.cli("--full"), 1)
        self.assertEqual(self.cli("--base-manifest", self.record), 1)
        self.gh.assert_not_called()

    def test_crc_and_sha_fail_before_replace(self):
        self.output.mkdir()
        self.patch.write_bytes(b"previous")
        with patch.object(ZipFile, "testzip", return_value="bad"):
            self.assertEqual(self.cli(), 1)
        with patch.object(ZipFile, "read", return_value=b"bad"):
            self.assertEqual(self.cli(), 1)
        self.assertEqual(self.patch.read_bytes(), b"previous")
        self.gh.assert_not_called()

    def test_incomplete_baseline_and_unrelated_sibling(self):
        stamp = ota.read(self.base)
        del stamp["files"]["art/a.png"]
        self.base.write_bytes(ota.encode(stamp))
        self.assertEqual(self.cli(), 1)
        old = self.tmp / "build.json"
        old.write_bytes((self.panel / "build.json").read_bytes())
        stamp["sourceRevision"] = "d"*40
        self.base.write_bytes(ota.encode(stamp))
        self.assertEqual(self.cli("--base-manifest", old), 1)
        self.assertIn("does not match", self.log.getvalue())
        self.gh.assert_not_called()

    def test_old_zip_stale_panel_inputs(self):
        (self.panel / "art/a.png").write_text("different")
        with ZipFile(self.full, "w") as archive:
            for entry in self.root.rglob("*"):
                if entry.is_file():
                    archive.write(entry, entry.relative_to(self.root))
        record = ota.read(self.record)
        record.update(zipBytes=self.full.stat().st_size, zipSha256=ota.digest(self.full))
        self.record.write_bytes(ota.encode(record))
        with self.assertRaisesRegex(ota.DeployError, "Baseline ZIP"):
            ota.baseline(self.record)

    def simulate(self, existing=False, invalid=None, fail_put=False):
        self.assets = []
        self.latest = None
        self.exists = existing

        def respond(cmd, input, **kwargs):
            result = {}
            if cmd[1] == "api":
                endpoint = cmd[4]
                if endpoint.endswith("/contents/latest.json"):
                    if input:
                        if fail_put:
                            return subprocess.CompletedProcess(cmd, 1, b"", b"secret-error")
                        self.put = json.loads(input)
                        self.latest = json.loads(base64.b64decode(self.put["content"]))
                    elif existing:
                        result = {"sha": "old"}
                    else:
                        result = None
                elif "/releases/tags/" in endpoint:
                    self.assertTrue(endpoint.endswith("/v1.0.0-aaaaaaaaa"))
                    result = {"assets": self.assets} if self.exists else None
                else:
                    result = {"private": True}
            elif cmd[2] == "create":
                self.exists = True
            else:
                self.assertEqual(cmd[2], "upload")
                path = Path(cmd[-1])
                number = 123 + len(self.assets)
                asset = dict(name=path.name, id=number, size=path.stat().st_size, state="uploaded",
                             url=f"https://api.github.com/repos/{ota.REPO}/releases/assets/{number}",
                             digest="sha256:" + ota.digest(path))
                if invalid:
                    asset.update(invalid)
                self.assets.append(asset)
            if result is None:
                return subprocess.CompletedProcess(cmd, 1, b"", b"gh: Not Found (HTTP 404)")
            return subprocess.CompletedProcess(cmd, 0, ota.encode(result), b"")

        self.gh.side_effect = respond

    def test_bark_without_home(self):
        args = [str(self.record), "--output", str(self.output), "--full"]
        with patch.object(ota.Path, "home", side_effect=RuntimeError):
            self.simulate()
            self.assertEqual(ota.main(args), 0)
            self.assertIn("Bark skipped", self.log.getvalue())
            self.opener.assert_not_called()

            self.simulate()
            os.environ["BPP_BARK_URL"] = "https://example.invalid/key"
            self.assertEqual(ota.main(args), 0)
            self.opener.return_value.open.assert_called_once()
            self.assertEqual(self.opener.return_value.open.call_args.args[0].full_url,
                             os.environ["BPP_BARK_URL"])

    def test_publish_new_release_and_bark(self):
        self.simulate()
        self.config.write_text("BPP_BARK_URL=https://example.invalid/secret-key\nBPP_SHORTCUT_NAME=unused")
        self.config.chmod(0o600)
        os.environ["BPP_SHORTCUT_NAME"] = "更新 BPP&+"
        self.assertEqual(self.cli("--upload-full", "--notes", "图鉴"), 0)
        self.assertNotIn("sha", self.put)
        latest = self.latest
        self.assertEqual(set(latest), set("version build shortSha publishedAt mode assetUrl assetName "
                                          "assetBytes assetSha256 fullAssetUrl notes".split()))
        self.assertEqual(latest["mode"], "patch")
        self.assertEqual(latest["assetSha256"], ota.digest(self.patch))
        self.assertEqual(latest["assetBytes"], self.patch.stat().st_size)
        self.assertEqual(latest["fullAssetUrl"], self.assets[0]["url"])
        self.assertEqual(latest["assetUrl"], self.assets[1]["url"])
        request = self.opener.return_value.open.call_args.args[0]
        self.assertEqual(request.get_method(), "POST")
        self.assertEqual(request.full_url, "https://example.invalid/secret-key")
        body = json.loads(request.data)
        self.assertEqual(body["title"], "BPP iOS v1.0.0 (aaaaaaaaa)")
        self.assertIn("增量", body["body"])
        self.assertEqual(body["group"], "BPP-iOS")
        self.assertTrue(body["url"].startswith("shortcuts://run-shortcut?name=%"))
        self.assertEqual(parse_qs(urlsplit(body["url"]).query),
                         {"name": ["更新 BPP&+"], "input": ["text"], "text": [latest["assetUrl"]]})
        self.assertNotIn("secret-key", self.log.getvalue() + str(self.gh.call_args_list) + str(body))

    def test_full_update_and_reuse(self):
        self.simulate(existing=True)
        self.assertEqual(self.cli("--full", "--no-bark", base=False), 0)
        self.assertEqual(self.latest["mode"], "full")
        self.assertEqual(self.latest["assetUrl"], self.latest["fullAssetUrl"])
        self.assertEqual(self.put["sha"], "old")
        self.assertEqual(self.cli("--full", base=False), 0)
        self.assertIn("chmod 600", self.log.getvalue())
        self.assertEqual(len(self.assets), 1)
        self.opener.assert_not_called()

    def test_reject_incorrect_remote_assets(self):
        for bad in ({"id": "123"}, {"url": "https://example.invalid/123"}, {"digest": None},
                    {"state": "starter"}, {"size": 0}, {"name": "other.zip"}):
            self.simulate(invalid=bad)
            self.assertEqual(self.cli(), 1)
            self.assertIsNone(self.latest)
        self.opener.assert_not_called()

    def test_failures_redacted_and_bark_only_after_publish(self):
        os.environ["BPP_BARK_URL"] = "https://example.invalid/secret-key"
        self.gh.return_value = subprocess.CompletedProcess([], 1, b"", b"secret-error")
        self.assertEqual(self.cli(), 1)
        self.gh.return_value = subprocess.CompletedProcess([], 0, b'{"private":false}', b"")
        self.assertEqual(self.cli(), 1)
        self.simulate(fail_put=True)
        self.assertEqual(self.cli(), 1)
        self.opener.assert_not_called()
        self.simulate()
        self.opener.return_value.open.side_effect = OSError("secret-key")
        self.assertEqual(self.cli(), 0)
        self.assertIn("Bark failed", self.log.getvalue())
        self.assertNotIn("secret", self.log.getvalue())

    @unittest.skipUnless(os.name == "posix", "POSIX permissions")
    def test_bark_permissions_and_server_failure(self):
        self.simulate()
        self.config.write_text("BPP_BARK_URL=https://example.invalid/secret")
        self.config.chmod(0o644)
        self.assertEqual(self.cli(), 0)
        self.opener.assert_not_called()
        self.config.chmod(0o600)
        self.opener.return_value.open.return_value.__enter__.return_value.read.return_value = (
            b'{"code":400,"message":"secret"}')
        self.assertEqual(self.cli(), 0)
        self.assertIn("Bark failed", self.log.getvalue())
        self.assertNotIn("secret", self.log.getvalue())


if __name__ == "__main__":
    unittest.main()
