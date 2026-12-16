"""Offline checks of the serialized graph. No signing, network or platform APIs."""
import hashlib
import json
import plistlib
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_shortcut as shortcut
import publish_ota as ota
import test_publish_ota


def dictionaries(obj):
    if isinstance(obj, dict):
        yield obj
        for value in obj.values():
            yield from dictionaries(value)
    elif isinstance(obj, list):
        for value in obj:
            yield from dictionaries(value)


def generated(repo=ota.REPO):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "sub/更新BPP.unsigned.shortcut"
        shortcut.main(["--output", str(path), "--repo", repo])
        raw = path.read_bytes()
        assert raw.startswith(b"bplist00")
        return plistlib.loads(raw)


def actions(workflow):
    for item in workflow["WFWorkflowActions"]:
        identifier = item["WFWorkflowActionIdentifier"]
        assert identifier.startswith("is.workflow.actions.")
        yield identifier.removeprefix("is.workflow.actions."), item["WFWorkflowActionParameters"]


class ShortcutTests(unittest.TestCase):
    def setUp(self):
        self.workflow = generated()
        self.steps = list(actions(self.workflow))

    def test_metadata_and_import(self):
        self.assertEqual(shortcut.DEFAULT_REPO, ota.REPO)
        self.assertEqual(shortcut.DEFAULT_OUTPUT, Path("out/ota/更新BPP.unsigned.shortcut"))
        self.assertEqual(self.workflow["WFWorkflowInputContentItemClasses"], ["WFStringContentItem"])
        self.assertTrue(self.workflow["WFWorkflowHasShortcutInputVariables"])
        self.assertEqual(self.workflow["WFWorkflowNoInputBehavior"], {})
        self.assertEqual(str(self.workflow["WFWorkflowMinimumClientVersion"]),
                         self.workflow["WFWorkflowMinimumClientVersionString"])
        self.assertTrue(self.workflow["WFWorkflowClientVersion"])
        self.assertTrue(self.workflow["WFWorkflowIcon"]["WFWorkflowIconGlyphNumber"])
        question, = self.workflow["WFWorkflowImportQuestions"]
        self.assertEqual(question["ActionIndex"], 0)
        self.assertEqual(question["ParameterKey"], "WFTextActionText")
        self.assertEqual(question["Category"], "Parameter")
        self.assertIn(ota.REPO, question["Text"])
        self.assertEqual(question["DefaultValue"], "")
        self.assertEqual(self.steps[0][0], "gettext")
        self.assertEqual(self.steps[0][1]["WFTextActionText"], "")
        self.assertNotRegex(str(self.workflow), r"github_pat_|gh[pousr]_|api\.day\.app|Bearer [A-Za-z0-9]")

    def test_graph_and_magic_variables(self):
        allowed = set("""gettext text.match text.match.getgroup text.changecase text.combine
            conditional repeat.each count alert exit comment downloadurl detect.dictionary
            detect.text getvalueforkey setitemname hash documentpicker.save unzip
            properties.files file.getfoldercontents appendvariable""".split())
        seen, stack, groups = {}, [], set()
        for action, params in self.steps:
            self.assertIn(action, allowed)
            for obj in dictionaries(params):
                if obj.get("Type") == "ActionOutput":
                    self.assertEqual(seen[obj["OutputUUID"]], obj["OutputName"])
                if obj.get("VariableName") == "Repeat Item":
                    self.assertTrue(any(kind == "repeat.each" for kind, _ in stack))
                if "attachmentsByRange" in obj:
                    offsets = {f"{{{i}, 1}}" for i, char in enumerate(obj["string"]) if char == "\ufffc"}
                    self.assertEqual(set(obj["attachmentsByRange"]), offsets)
            if "UUID" in params:
                UUID(params["UUID"])
                self.assertNotIn(params["UUID"], seen)
                seen[params["UUID"]] = params.get("CustomOutputName")
            if action in ("conditional", "repeat.each"):
                group = params["GroupingIdentifier"]
                mode = params["WFControlFlowMode"]
                if mode == 0:
                    self.assertNotIn(group, groups)
                    groups.add(group)
                    stack.append((action, group))
                elif mode == 1:
                    self.assertEqual(stack[-1], ("conditional", group))
                else:
                    self.assertEqual(mode, 2)
                    self.assertEqual(stack.pop(), (action, group))
        self.assertFalse(stack)

    def test_pat_only_in_trusted_request_headers_and_local_validation(self):
        requests = [p for a, p in self.steps if a == "downloadurl"]
        latest, asset = requests
        api = f"https://api.github.com/repos/{ota.REPO}/"
        self.assertEqual(latest["WFURL"], api + "contents/latest.json")
        self.assertEqual(asset["WFURL"]["Value"]["string"], api + "releases/assets/\ufffc")
        ref, = asset["WFURL"]["Value"]["attachmentsByRange"].values()
        group, = [p for a, p in self.steps if p.get("UUID") == ref["OutputUUID"] and a == "text.match.getgroup"]
        self.assertEqual(group["WFGroupIndex"], 1)
        pat = self.steps[0][1]["UUID"]
        for action, params in self.steps:
            if pat in str(params):
                self.assertIn(action, ("gettext", "conditional", "text.match", "downloadurl"))
        for request, accept in zip(requests, ("application/vnd.github.raw+json", "application/octet-stream")):
            self.assertEqual(request["WFHTTPMethod"], "GET")
            entries = request["WFHTTPHeaders"]["Value"]["WFDictionaryFieldValueItems"]
            fields = {e["WFKey"]["Value"]["string"]: e["WFValue"]["Value"] for e in entries}
            self.assertEqual({k: v["string"] for k, v in fields.items()}, {
                "Accept": accept, "X-GitHub-Api-Version": "2022-11-28", "Authorization": "Bearer \ufffc"})
            self.assertEqual(fields["Authorization"]["attachmentsByRange"]["{7, 1}"]["OutputUUID"], pat)

    def test_custom_repo_and_whitelist(self):
        for repo in ("x/..", "a/b/c", "a/b?c", "a/b#c", "a/@", "a/b\n", "a/%2f", "a/b\\c"):
            with self.assertRaises(ValueError):
                shortcut.build_shortcut(repo)
        checks = [p for a, p in actions(generated("dev/a.b-c")) if a == "text.match"
                  and "releases/assets" in str(p)]
        self.assertEqual(len(checks), 2)
        for p in checks:
            self.assertTrue(p["WFMatchTextCaseSensitive"])
            pattern = p["WFMatchTextPattern"]
            self.assertEqual(pattern, r"\Ahttps://api\.github\.com/repos/dev/a\.b\-c/releases/assets/([0-9]+)\z")

    def test_patch_routing_and_save_checks(self):
        kinds = [a for a, _ in self.steps]
        unzip = kinds.index("unzip")
        saves = [i for i, a in enumerate(kinds) if a == "documentpicker.save"]
        full, dylib, bundle = saves
        self.assertLess(full, kinds.index("exit", full))
        self.assertLess(kinds.index("exit", full), unzip)
        self.assertEqual(self.steps[full][1]["WFInput"], self.steps[unzip][1]["WFArchive"])
        self.assertTrue(self.steps[full][1]["WFAskWhereToSave"])
        self.assertEqual([p["Recursive"] for a, p in self.steps if a == "file.getfoldercontents"], [True, True])
        preflight = str(self.steps[unzip:dylib])
        for name in (ota.DYLIB, ota.BUNDLE, ota.STAMP, "build.json", "files", "patch.json", "plugin.json"):
            self.assertIn(name, preflight)
        for start, end, directory in ((dylib, bundle, "bazaar"), (bundle, len(kinds), "bazaar/" + ota.BUNDLE)):
            self.assertIn("我的 iPhone/LiveContainer/Tweaks/" + directory, self.steps[start-1][1]["WFCommentActionText"])
            save = self.steps[start][1]
            self.assertEqual(save["WFInput"]["Value"]["VariableName"], "Repeat Item")
            self.assertFalse(save["WFAskWhereToSave"])
            self.assertTrue(save["WFSaveFileOverwrite"])
            self.assertIn(save["UUID"], str(self.steps[start+1:end]))
            self.assertIn("exit", kinds[start+1:end])
        self.assertEqual(kinds[-1], "alert")
        self.assertIn("重启", str(self.steps[-1]))


class DownloadSimulation:
    """Exercise actual plist branches up to extraction, substituting in-memory HTTP and Files."""
    def __init__(self, steps, latest, archive):
        self.steps = steps
        self.latest = latest
        self.archive = archive

    def run(self, incoming="", pat="placeholder"):
        outputs = {}
        events = []
        active = [True]

        def resolve(value):
            if not isinstance(value, dict):
                return value
            if value.get("Type") == "ExtensionInput":
                return incoming
            if value.get("Type") == "ActionOutput":
                return outputs[value["OutputUUID"]]
            if value["WFSerializationType"] == "WFTextTokenAttachment":
                return resolve(value["Value"])
            token = value["Value"]
            result = token["string"]
            for ref in token["attachmentsByRange"].values():
                result = result.replace("\ufffc", str(resolve(ref)), 1)
            return result

        for action, p in self.steps:
            if action == "conditional":
                mode = p["WFControlFlowMode"]
                if mode == 2:
                    active.pop()
                elif mode == 1:
                    active[-1] = active[-2] and not active[-1]
                elif not active[-1]:
                    active.append(False)
                else:
                    left = resolve(p["WFInput"]["Variable"])
                    right = resolve(p.get("WFNumberValue", p.get("WFConditionalActionString")))
                    active.append({4: left == right, 5: left != right, 100: bool(left), 101: not left}[p["WFCondition"]])
                continue
            if not active[-1]:
                continue
            if action in ("unzip", "exit"):
                return events + [action]
            if action == "alert":
                events.append(resolve(p["WFAlertActionMessage"]))
                continue
            if action == "gettext":
                result = resolve(p["WFTextActionText"]) if outputs else pat
            elif action == "text.match":
                pattern = p["WFMatchTextPattern"].replace(r"\z", r"\Z")
                result = list(re.finditer(pattern, resolve(p["text"])))
            elif action == "count":
                value = resolve(p["Input"])
                result = len(value) if isinstance(value, list) else int(bool(value))
            elif action == "downloadurl":
                events.append(resolve(p["WFURL"]))
                result = ota.encode(self.latest) if len(events) == 1 else self.archive
            elif action == "detect.dictionary":
                result = json.loads(resolve(p["WFInput"]))
            elif action == "getvalueforkey":
                result = resolve(p["WFInput"]).get(p["WFDictionaryKey"], "")
            elif action == "text.match.getgroup":
                result = resolve(p["matches"])[0].group(p["WFGroupIndex"])
            elif action == "detect.text":
                result = resolve(p["WFInput"]).decode()
            elif action == "setitemname":
                events.append(p["WFName"])
                result = resolve(p["WFInput"])
            elif action == "hash":
                assert p["WFHashType"] == "SHA256"
                result = hashlib.sha256(resolve(p["WFInput"])).hexdigest()
            elif action == "text.changecase":
                assert p["WFCaseType"] == "lowercase"
                result = resolve(p["text"]).lower()
            elif action == "documentpicker.save":
                events.append("save")
                result = resolve(p["WFInput"])
            else:
                raise AssertionError(action)
            outputs[p["UUID"]] = result
        raise AssertionError("unexpected fallthrough")


class PublishContractTests(unittest.TestCase):
    def setUp(self):
        self.steps = list(actions(generated()))
        self.fixture = test_publish_ota.PublishTests()
        self.addCleanup(self.fixture.doCleanups)
        self.fixture.setUp()

    def publication(self, full=False):
        f = self.fixture
        f.simulate()
        self.assertEqual(f.cli("--full" if full else "--upload-full", "--no-bark"), 0)
        # The publisher test fixture substitutes "marker" for build_plugin's marker.
        f.latest["build"] = "bpp-ios-1.0.0-aaaaaaaaa-123456789-abcdef123"
        return DownloadSimulation(self.steps, f.latest, (f.full if full else f.patch).read_bytes())

    def test_manual_bark_and_full(self):
        for full in (False, True):
            sim = self.publication(full)
            sim.latest["assetSha256"] = sim.latest["assetSha256"].upper()
            payload = ota.bark_payload(sim.latest, "更新BPP")
            incoming = parse_qs(urlsplit(payload["url"]).query)["text"][0]
            manual = sim.run()
            self.assertEqual(manual, sim.run(incoming))
            self.assertIn(sim.latest["build"], manual[1])
            self.assertIn(sim.latest["mode"], manual[1])
            self.assertEqual(manual[2:4], [incoming, "BPP.zip"])
            self.assertEqual(manual[-1], "exit" if full else "unzip")
            self.assertEqual("save" in manual, full)

    def test_rejections(self):
        sim = self.publication()
        url = sim.latest["assetUrl"]
        self.assertEqual(len(sim.run(pat="")), 2)
        for bad in (url + "\n", url + "?q", url + "#", url + " ", url + "４", url.upper(),
                    url.replace("github.com", "github.com@evil.example"), url.replace(ota.REPO, "a/b"),
                    url.replace("https:", "http:"), " " + url, url + "/1", url + "%2f"):
            with self.subTest(bad=bad):
                events = sim.run(bad)
                self.assertEqual(len(events), 2)
                self.assertEqual(events[-1], "exit")
        self.assertEqual(sim.run(url + "1")[-2], "旧通知，请手动更新")
        for key, value in (("mode", "unknown"), ("assetUrl", url + "?a"), ("assetUrl", url + "\n"),
                           ("assetUrl", url.rsplit("/", 1)[0] + "/0"), ("assetName", "other.zip"),
                           ("assetSha256", "0"), ("build", ""), ("notes", [])):
            with self.subTest(key=key), patch.dict(sim.latest, {key: value}):
                self.assertEqual(len(sim.run()), 3)
                self.assertEqual(sim.run()[-1], "exit")
        sim.archive += b"tamper"
        self.assertEqual(sim.run()[-2:], ["SHA-256 校验失败，未安装", "exit"])
