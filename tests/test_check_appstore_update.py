import io
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from scripts import check_appstore_update as check


class AppStoreUpdateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.header = Path(temp.name) / "VersionCheckMath.h"
        self.header.write_text(' # define BPP_SUPPORTED_MAX_GAME_VERSION "1.0.15" // max\n')
        self.run_gh = self.enterContext(patch.object(subprocess, "run"))
        self.urlopen = self.enterContext(patch.object(check, "urlopen"))

    def invoke(self, *args, status=0):
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            result = check.main(["--header", str(self.header), "--json", *args])
        self.assertEqual(result, status, stderr.getvalue())
        if status:
            self.assertFalse(stdout.getvalue())
            self.assertTrue(stderr.getvalue())
            self.assertNotIn("SECRET", stderr.getvalue())
            return
        return json.loads(stdout.getvalue())

    def offline(self, version, *args, **kwargs):
        return self.invoke("--store-version", version, "--release-date", "2026-05-01",
                           "--create-issue", "--repo", "owner/project", *args, **kwargs)

    def test_header(self):
        self.assertEqual(check.supported_max(self.header), "1.0.15")
        for text in ('// #define BPP_SUPPORTED_MAX_GAME_VERSION "2.0"',
                     '#define BPP_SUPPORTED_MAX_GAME_VERSION "2.x"',
                     '#define BPP_SUPPORTED_MAX_GAME_VERSION "1.2"\n' * 2):
            self.header.write_text(text)
            self.offline("2.1", status=1)
        self.run_gh.assert_not_called()

    def test_versions(self):
        self.assertEqual(check.version_parts("00.0"), (0, 0, 0, 0))
        self.assertEqual(check.version_parts("1.2.3.4294967295"), (1, 2, 3, 4294967295))
        for version in ("", "1", "1..0", "1.2.", "1.2.3.4.5", "1.-2", "v1.2", " +1.2",
                        "1.2\n", "1.2b", "1.２", "4294967296.0", "00000000000.0"):
            with self.subTest(version=version):
                self.offline(version, status=1)
        self.run_gh.assert_not_called()

    def test_supported_versions(self):
        for version in ("0.99", "1.0.9", "1.0.15", "1.0.15.0"):
            result = self.offline(version)
            self.assertFalse(result["updateAvailable"])
            self.assertEqual(result["supportedMax"], "1.0.15")
        self.run_gh.assert_not_called()
        self.urlopen.assert_not_called()

    def test_dry_run(self):
        result = self.offline("1.0.15.1", "--dry-run")
        self.assertTrue(result["updateAvailable"])
        self.assertEqual(result["releaseDate"], "2026-05-01")
        self.run_gh.assert_not_called()
        self.urlopen.assert_not_called()

    def test_existing_open_or_closed(self):
        for state in ("OPEN", "CLOSED"):
            self.run_gh.reset_mock()
            self.run_gh.return_value.stdout = json.dumps([
                {"number": 9, "title": "[App Store] 适配游戏新版本 1.0.16", "state": state}])
            self.assertEqual(self.offline("1.0.16")["issue"], "existing")
            self.run_gh.assert_called_once()
            cmd = self.run_gh.call_args.args[0]
            self.assertEqual(cmd[:11], ["gh", "issue", "list", "--repo", "owner/project", "--state",
                                        "all", "--limit", "100", "--json", "number,title,state"])

    def test_older_closed_issue(self):
        recent = [{"title": f"Other {i}"} for i in range(100)]
        older = [{"title": "[App Store] 适配游戏新版本 2.0", "state": "CLOSED"}]
        self.run_gh.side_effect = [subprocess.CompletedProcess([], 0, json.dumps(rows)) for rows in (recent, older)]
        self.assertEqual(self.offline("2.0")["issue"], "existing")
        self.assertIn("--search", self.run_gh.call_args.args[0])
        self.assertEqual(self.run_gh.call_count, 2)

    def test_create_checklist(self):
        self.run_gh.return_value.stdout = json.dumps([{"title": "[App Store] 适配游戏新版本 1.0.160"}])
        self.assertEqual(self.offline("1.0.16")["issue"], "created")
        self.assertEqual(self.run_gh.call_count, 2)
        cmd = self.run_gh.call_args.args[0]
        self.assertEqual(cmd[:-1], ["gh", "issue", "create", "--repo", "owner/project", "--title",
                                    "[App Store] 适配游戏新版本 1.0.16", "--body"])
        for item in ("- [ ]", "python -B scripts/check_il2cpp_compat.py <新版.ipa>",
                     "NativeReplay.m", "RunMessageHooks.m", "TooltipDock.m", "VersionCheckMath.h"):
            self.assertIn(item, cmd[-1])

    def test_failed_search_never_creates(self):
        self.run_gh.return_value.stdout = "SECRET"
        self.offline("2.0", status=1)
        self.run_gh.assert_called_once()
        self.run_gh.side_effect = subprocess.CalledProcessError(1, ["SECRET"])
        self.offline("2.0", status=1)
        self.assertEqual(self.run_gh.call_count, 2)

    def test_lookup(self):
        record = {"bundleId": check.BUNDLE_ID, "version": "1.1",
                  "currentVersionReleaseDate": "2026-05-01T13:00:00Z"}
        self.urlopen.return_value = io.BytesIO(json.dumps({"results": [record]}).encode())
        result = self.invoke()
        self.urlopen.assert_called_once_with(
            "https://itunes.apple.com/lookup?bundleId=com.playthebazaar.TheBazaar&country=us", timeout=15)
        self.assertTrue(result["updateAvailable"])
        self.assertEqual(result["releaseDate"], record["currentVersionReleaseDate"])
        self.run_gh.assert_not_called()

    def test_bad_lookup(self):
        for raw in (b"SECRET", b"{}", b'{"results":[]}',
                    b'{"results":[{"bundleId":"SECRET","version":"1.1"}]}',
                    json.dumps({"results": [{"bundleId": check.BUNDLE_ID, "version": 2}]}).encode()):
            self.urlopen.return_value = io.BytesIO(raw)
            self.invoke(status=1)
        self.urlopen.side_effect = TimeoutError("SECRET")
        self.invoke(status=1)
        self.run_gh.assert_not_called()


if __name__ == "__main__":
    unittest.main()
