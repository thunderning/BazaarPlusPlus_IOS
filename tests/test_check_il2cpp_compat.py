import contextlib
import io
import json
from pathlib import Path
import plistlib
import re
import struct
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from scripts import check_il2cpp_compat as compat


BASELINE = Path(r"D:\bazaar_IOS_2\out\device-1.0.14-13629")
PACK = struct.pack
ARM = 0x100000c
PLIST = plistlib.dumps(dict(CFBundleShortVersionString="1.2", CFBundleVersion="3",
                            CFBundleIdentifier="com.test"), fmt=plistlib.FMT_BINARY)


def metadata():
    strings = bytearray()

    def put(value):
        offset = len(strings)
        strings.extend(value.encode() + b"\0")
        return offset

    def row(name, namespace, index, parent, nested):
        return PACK("<5IhI8i8HII", put(name), put(namespace), index, parent, 0xffffffff,
                    -1, 0, 0, 0, -1, -1, 0, -1, -1, -1,
                    1 - nested, 0, 1 - nested, 0, nested, 0, 0, 0, 0, 0)

    types = row("Outer", "Game", 42, 0xffffffff, 1) + row("Inner", "", 43, 42, 0)
    method = PACK("<IH24xH", put("FindObjectOfType"), 1, 1)
    field = PACK("<III", put("字段"), 0, 0)
    data = bytearray(380)
    struct.pack_into("<II", data, 0, 0xfab11baf, 39)
    for i, chunk, count in [(2, strings, 6), (5, method, 1), (11, field, 1),
                            (15, PACK("<I", 1), 1), (19, types, 2)]:
        struct.pack_into("<III", data, 8 + 12 * i, len(data), len(chunk), count)
        data.extend(chunk)
    return data


def binary(trie=True, encrypted=False, symbols=("a", "b"), omit=None, split=False, terminal=b"\0\1"):
    sections = {"__text": b""}
    if split:
        sections["il2cpp"] = b""
    for label, (_, words) in compat.PATTERNS.items():
        key = "il2cpp" if split and label != "vtable" else "__text"
        if label != omit:
            sections[key] += PACK(f"<{len(words)}I", *words)
    seglen = 72 + 80 * len(sections)
    offset = 32 + seglen + 24 + 24 + (16 if trie else 0)
    segment = PACK("<II16s4Q4I", 25, seglen, b"__TEXT", 0, 0, 0, 0, 5, 5, len(sections), 0)
    text = b""
    for name, code in sections.items():
        segment += PACK("<16s16sQQI28x", name.encode(), b"__TEXT", 0, len(code), offset + len(text))
        text += code
    crypt = PACK("<6I", 44, 24, 0, 0, int(encrypted), 0)
    names = b"\0"
    entries = b""
    for name in symbols:
        entries += PACK("<IBBHQ", len(names), 15, 1, 0, 4)
        names += b"_il2cpp_" + name.encode() + b"\0"
    off = offset + len(text)
    sym = PACK("<6I", 2, 24, off, len(symbols), off + len(entries), len(names))
    payload = text + entries + names
    commands = segment + crypt + sym
    if trie:
        # Common prefix and ULEB128 child offsets > 127.
        tree = b"\0\1_il2cpp_\0\x80\1".ljust(128, b"\0")
        tree += bytes((0, len(symbols)))
        leaf = bytes([len(terminal)]) + terminal + b"\0"
        for i, name in enumerate(symbols):
            tree += name.encode() + bytes((0, 160 + i * len(leaf), 1))
        tree = tree.ljust(160, b"\0") + leaf * len(symbols)
        commands += PACK("<4I", 0x80000033, 16, 32 + len(commands) + 16 + len(payload), len(tree))
        payload += tree
    return PACK("<8I", 0xfeedfacf, ARM, 0, 6, 3 + trie, len(commands), 0, 0) + commands + payload


class ParserTests(unittest.TestCase):
    def test_export_contract_matches_sources(self):
        ios = Path(__file__).resolve().parents[1] / "src/ios"
        api = re.findall(r"^\s*X\((\w+),", (ios / "UnityRuntime.h").read_text("utf8"), re.M)
        self.assertEqual(api, compat.BINDINGS)
        extra = set()
        for file in ios.glob("*.m"):
            extra.update(re.findall(r'dlsym\(RTLD_DEFAULT,\s*"il2cpp_(\w+)"', file.read_text("utf8")))
        self.assertEqual(set(compat.GUARDED), extra)

    def test_fat_symtab(self):
        thin = binary(trie=False)
        header = PACK(">II", 0xcafebabe, 2) + PACK(">5I", 7, 0, 48, 16, 0)
        fat = header + PACK(">5I", ARM, 0, 64, len(thin), 0) + bytes(16) + thin
        target = {}
        self.assertEqual(compat.macho(fat, target)[0], {"il2cpp_a", "il2cpp_b"})
        self.assertEqual(target["exports"], "LC_SYMTAB")
        for data in (fat[:-1], thin[:-1], bytes(32), thin[:4] + bytes(4) + thin[8:],
                     thin[:12] + PACK("<I", 2) + thin[16:]):
            with self.assertRaises((ValueError, struct.error)):
                compat.macho(data, {})

    def test_export_terminals(self):
        for terminal in (b"\x10\x81\x01\x82\x02", b"\x08\x01_alias\0", b"\x08\x01\0", b"\0\x81\x01"):
            with self.subTest(terminal=terminal):
                target = {}
                exports = compat.macho(binary(terminal=terminal), target)[0]
                self.assertEqual(target["exports"], "LC_DYLD_EXPORTS_TRIE")
                self.assertEqual(exports, {"il2cpp_a", "il2cpp_b"})

    def test_export_terminal_boundaries(self):
        # The child count after the terminal must never supply a missing byte.
        for terminal, error in ((b"\x10\x81\x01", "ULEB128"),
                                (b"\x10\x01\x80", "ULEB128"),
                                (b"\x10\x01\x02\x03", "终端长度"),
                                (b"\x08\x01_alias", "NUL"),
                                (b"\x08\x01\0\0", "终端长度"),
                                (b"\0", "ULEB128"),
                                (b"\0\x01\x02", "终端长度")):
            with self.subTest(terminal=terminal), self.assertRaisesRegex(ValueError, error):
                compat.macho(binary(terminal=terminal), {})

    def test_bad_trie(self):
        for data in (b"\0\1a\0\0", b"\0\1a\0\x20", b"\x80", b"\xff" * 11, b"\2\0", b"\0\1abc"):
            with self.subTest(data=data), self.assertRaises(ValueError):
                compat.export_trie(data)

    def test_v39(self):
        index = compat.metadata(metadata(), {})
        self.assertEqual(index["Game.Outer+Inner"], [{"字段", "FindObjectOfType/1"}])
        self.assertEqual(index["Game.Outer"], [set()])

    def test_bad_metadata(self):
        data = metadata()
        start = struct.unpack_from("<I", data, 8 + 5 * 12)[0]
        for offset, value in [(0, 0), (4, 38), (8 + 19 * 12 + 4, 100),
                              (8 + 2 * 12, len(data)), (start, 50000),
                              (start + 4, 7), (start - 1, 65), (len(data) - 168, 99)]:
            bad = data.copy()
            struct.pack_into("<I", bad, offset, value)
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                compat.metadata(bad, {})
        with self.assertRaises(ValueError):
            compat.metadata(data[:-1], {})


class CommandTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / "A.app"
        self.contract = {"Core": {"Source.m": "Old|Game.Outer+Inner FindFirstObjectByType/1|FindObjectOfType/1 字段"}}
        self.d1_rows = compat.CONTRACTS["D1Haptics"]["HapticsObserver.m"]
        self.enterContext(patch.multiple(compat, CONTRACTS=self.contract, HISTORY_PATHS={},
                                         BINDINGS=["a"], GUARDED={"b": "Guard.m"}))

    def install(self, **kwargs):
        for name, data in zip(compat.FILES, (PLIST, binary(**kwargs), metadata())):
            path = self.app / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

    def run_json(self, path, *flags):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = compat.main([str(path), "--json", *flags])
        report = json.loads(out.getvalue())
        self.assertEqual(code, report["exitCode"])
        return report

    def test_d1_deal_is_optional_but_battle_events_are_required(self):
        self.install()
        source = "HapticsObserver.m"
        # Exercise the real rows against a partial 13334-style index.
        rows = self.d1_rows
        owners = {"TheBazaar.Events", "TheBazaar.BaseCardBoardAnimationController"}
        rows = [line.split() for line in rows.splitlines() if line.split() and line.split()[0] in owners]
        self.assertEqual(len(rows), 2)
        self.contract["D1Haptics"] = {source: "\n".join(" ".join(row) for row in rows)}
        index = compat.metadata(metadata(), {})
        for owner, *members in rows:
            index[owner] = [{m.lstrip("?") for m in members}]
        index["TheBazaar.BaseCardBoardAnimationController"][0].remove("PlayCardDealVFX/2")
        with patch.object(compat, "metadata", return_value=index):
            report = self.run_json(self.app)
            self.assertEqual(report["exitCode"], 2, report)
            self.assertEqual(report["modules"]["D1Haptics"]["WARN"], 1)
            index["TheBazaar.Events"][0].remove("EffectTriggered")
            self.assertEqual(self.run_json(self.app)["exitCode"], 1)

    def test_app_and_flat(self):
        self.install(split=True)
        report = self.run_json(self.app)
        self.assertEqual(report["exitCode"], 0, report)
        self.assertEqual(report["target"]["version"], "1.2")
        self.assertEqual(report["sections"]["il2cpp"]["Invoke/1"], 1)
        self.assertEqual(report["sections"]["__text"]["Invoke/1"], 0)
        self.assertEqual(report["checks"][-2]["match"], "FindObjectOfType/1")
        (self.root / "UnityFramework").write_bytes(binary(trie=False))
        (self.root / "global-metadata.dat").write_bytes(metadata())
        self.assertEqual(self.run_json(self.root)["exitCode"], 0)

    def test_ipa_and_missing_directory_crc(self):
        self.install()
        ipa = self.root / "test.ipa"
        with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("unrelated", "ignore")
            for name in compat.FILES:
                archive.write(self.app / name, "Payload/A.app/" + name)
        self.assertEqual(self.run_json(ipa)["exitCode"], 0)
        raw = ipa.read_bytes()
        local = bytearray(raw[:raw.index(b"PK\1\2")])
        ipa.write_bytes(local)
        report = self.run_json(ipa)
        self.assertEqual(report["exitCode"], 0, report)
        self.assertIn("archive_notice", report["target"])
        local[local.index(b"Payload/A.app/Info.plist") - 30 + 14] ^= 1
        ipa.write_bytes(local)
        self.assertEqual(self.run_json(ipa)["exitCode"], 1)

    def test_local_header_rejects_descriptor_and_duplicate(self):
        ipa = self.root / "local.ipa"
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("Payload/A.app/Info.plist", PLIST)
        raw = ipa.read_bytes()
        entry = raw[:raw.index(b"PK\1\2")]
        descriptor = bytearray(entry)
        descriptor[6] |= 0x08
        for data, reason in ((descriptor, "数据描述符"), (entry * 2, "本地条目冲突")):
            with self.subTest(reason=reason):
                ipa.write_bytes(data)
                report = self.run_json(ipa)
                self.assertEqual(report["exitCode"], 1)
                self.assertIn(reason, report["error"])

    def test_errors(self):
        self.install()
        (self.app / compat.METADATA).unlink()
        self.assertEqual(self.run_json(self.app)["exitCode"], 1)
        self.install(encrypted=True)
        self.assertIn("cryptid=1", self.run_json(self.app)["error"])
        self.install(omit="Trigger+25")
        report = self.run_json(self.app)
        self.assertEqual(report["exitCode"], 1)
        self.assertEqual(report["fingerprints"]["Trigger+25"], 0)
        self.install(symbols=("b",))
        self.assertEqual(self.run_json(self.app)["exitCode"], 1)
        self.install()
        for row in ("Game.Outer+Inner FindObjectOfType/0", "Game.Outer 字段", "Outer+Inner"):
            self.contract["Core"]["Source.m"] = row
            self.assertEqual(self.run_json(self.app)["exitCode"], 1)

    def test_optional_and_file(self):
        self.install(symbols=("a",))
        self.contract["Core"]["Source.m"] += " ?absent\n?Missing"
        report = self.run_json(self.app)
        self.assertEqual(report["exitCode"], 2)
        self.assertEqual(report["modules"]["Core"]["WARN"], 2)
        self.assertEqual(self.run_json(self.app, "--strict-optional")["exitCode"], 1)
        out = self.root / "result.json"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(compat.main([str(self.app), "--json", str(out)]), 2)
        self.assertEqual(json.loads(out.read_text("utf8")), report)


@unittest.skipUnless(BASELINE.is_dir(), "local 1.0.14 baseline not installed")
class BaselineTests(unittest.TestCase):
    def test_device(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = compat.main([str(BASELINE)])
        self.assertEqual(code, 0, out.getvalue())
