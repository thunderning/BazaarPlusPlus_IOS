"""V6 interop using only the standard library. Set BPP_BUNDLE_SAMPLE for live exports."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import unittest
import zlib


# Frozen test_bundle_v6 export (zlib + base64), accepted by both upstream C# readers.
NATIVE = zlib.decompress(base64.b64decode(
    "eNqtVFFoHEUY3hqTpoihNCF9MVgGxEr30tvd29vdUpC0oWIuSY8cpFEbLnO7c8nm9na3u3Nnj3DQRn2I0YdUaxOMtQVL"
    "eyEPGkrRB/E8DDREYq1YK1Sh0kZofWnvJYKIM7vX81LuSdyHYf5///n/7/v/b+ZANHqgv7s3zDBME8M0PjkBVAdBjLQ4"
    "xPG0C/bt4iRF5mQpJHCCEmaBkzGJcwLYBswhJw5V1cqYOK5rxAtCPPAiKibZBYIccdmONY5UrFv+2QTE2EA0+WsTwEFu"
    "xsA03LBclwRbtm2ZyMReqIGyyCA7M2MYLBhDjuXn9m1NdymOuAnTiGYY0LPQICk2o1IUigqaqeq5rK5iy9E9CL7HgVg3"
    "R6umTVBhfRRtrvyoTLdlGSgH8ixQrTQhE0/pplcpOhg96HkoZ69B/4FE1D/4OAu/t/8ji0FoIteFlMaYlaFIyXh1N57U"
    "TWjE/RkRJ3YyiAXI9LCQiftoiE3hINVytE1iCXqfopCFrQy6csQ3AlQPZNIkk988WGVYJa7BHLFFFryum2adwMOPFJIf"
    "rhHkv2Q5FowSkvG0pfmyIF1DGqAs6oDlvJUFLoYOrsOl8ttvS0X21UZznBzcPImQlwln6J7qwzYQ9orT5tf23WuD653h"
    "HktvI5iqqRGqU9/TAXjJMrTahtUBGdeQgSH5HeCDeTJrG+YMC2pez9wxyIthT12KqPGKipAgkNHxCYgkhRcSSJYEFUlI"
    "0sJhIRlSgoIsKZIIVS4p82RFYYnXRDFJQVjJpIvorSVgDWSO4jGyF0JBekuIcsj0cM725gFt29BVSN+DvccDCdsO0Jci"
    "G6ZSpK9H0nLSZApZ5Lj+kxEmPxIZUyNaqnFWfb4qglxfV1QUuw+FYtGh2JFIV48kHpL7IkrEv42YpqWBukWfGf+sU5MQ"
    "BDvlziDIPzvdzHhfw4crVxYvhQ7/VLRnpr7vaJq7C6dyheXlqdXJHeWlWKzz1ovfFYs383/rTQ1vPvjjl8nTK39+0agU"
    "niu8sGiw70Ruld2BtSXjxHX313n0V+nq2nl7pHDy7Ftnv96y+0tZ+GqDTTVu75svNUvjgWv3jn9+bHoh9Xz/8Mz7QwOn"
    "3ltIya0L935sGbyyXMit7GkoPTFfdk9ejzgPp6ePbOxsu/P7hfXT7FNXX17sDezbr7dc2xpt+Xbn1l0nZuAaiKxe6JpD"
    "U8rq0YcEw57bfOvF3leGmRttH8/MnlkqKZ+d++TybvFu8RslwpffjrSfabtDL0LHUPv8XOyDV/HIb6e2n9v2buroDrf1"
    "h1iHW46Ue9ZCz8wutY/3HMsm+/u50vy22I31gx/1nH/6/u31kZvcGw+a3cQAP8nkTLCfvdg7W7Q3GGaR+/Tn+1sY5h+y"
    "XD1P"
))
GOLDEN_SHA = "04175ab2290ed6e7175df5bf705093a269867b37c67ed6a2b8beb15ac8fd87d7"
ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}")
LABELS = ("player_hand", "player_skills", "opponent_hand", "opponent_skills")


def pack(value):
    """Independent canonical MessagePack encoding for every slot in the fixtures."""
    if value is None:
        return b"\xc0"
    if isinstance(value, bool):
        return b"\xc3" if value else b"\xc2"
    if isinstance(value, int):
        if -32 <= value <= 127:
            return bytes([value & 255])
        for i, width in enumerate((1, 2, 4, 8)):
            try:
                body = value.to_bytes(width, "big", signed=value < 0)
            except OverflowError:
                continue
            return bytes([(0xd0 if value < 0 else 0xcc) + i]) + body
        raise OverflowError(value)
    if isinstance(value, str):
        raw = value.encode()
        if len(raw) < 32:
            return bytes([0xa0 + len(raw)]) + raw
        return prefix(0xd9, len(raw)) + raw
    if isinstance(value, bytes):
        return prefix(0xc4, len(value)) + value
    if isinstance(value, list):
        head = bytes([0x90 + len(value)]) if len(value) < 16 else struct.pack(">BH", 0xdc, len(value))
        return head + b"".join(map(pack, value))
    if isinstance(value, dict) and len(value) < 16:
        return bytes([0x80 + len(value)]) + b"".join(pack(k) + pack(v) for k, v in value.items())
    raise TypeError(value)


def prefix(tag, size):
    for i, width in enumerate((1, 2, 4)):
        if size < 1 << (8 * width):
            return bytes([tag + i]) + size.to_bytes(width, "big")
    raise OverflowError(size)


def expected_payload(suffix):
    missing, trimmed = suffix == ".missing", suffix == ".trim"
    run = ["Vanessa", "Ranked", -33, 1700000000000, 1700000100000, "completed", 5, 6, 4, 1,
           "Gold", 1200, "Gold", 1180, -20, 500, 1, 7, 8, 32, None, "0.8.0", None, None,
           "0.8.0", "ios", 1400, 1400]
    events = [[1, 1700000100000, "run_completed", "{}"]]
    facts = [1700000099000, 5, 6, "enc", "PVPCombat", "loss", "Opponent", "Player", True]
    player = ["42", "Player", "Vanessa"] + [None]*7 + ([None, None] if missing else [1, 0])
    opponent = ([None]*10 if suffix else ["99", "Rival", "Dooley"] + [None]*7) + [1, 0]
    card = ["inst", "tpl", 0, 2, 0, 2, None, "Silver", None, ["Tool"], {"DamageAmount": 128}, None]
    sets = [[label, "Captured", None, [card] if label.endswith("_hand") else []] for label in LABELS]
    if missing:
        sets[:2] = [[label, "Missing", None, []] for label in LABELS[:2]]
    replay = [1, b"abc", b"abc", b"abc", None, None, None, None]
    categories = []
    if trimmed:
        categories = ["non_projection_replay_trimmed", "events_trimmed"]
        events = [[1, 1, "run_started", "{}"]]
    omitted = missing or trimmed
    battle = ["battle-1", facts, [player, opponent], None if trimmed else [sets], None if omitted else replay]
    degradation = [categories, ["battle-1"] if omitted else [], int(trimmed), suffix != ".shot"]
    return [6, "run-01", "42", run, events, [battle], [] if omitted else ["battle-1"], degradation, None]


def expected_projection(suffix):
    run = dict(status="completed", game_mode="Ranked", hero="Vanessa", started_at_ms=1700000000000,
               ended_at_ms=1700000100000, day=5, victories=4, losses=1, prestige=1, final_player_rank="Gold",
               final_player_rating=1180, final_player_rating_delta=-20, final_player_peak_rating=1400)
    common = dict(hero_id=None, rank=None, rating=None, level=None, prestige=None, victories=None)
    battle = dict(battle_id="battle-1", recorded_at_ms=1700000099000, day=5, hour=6, encounter_id="enc",
                  combat_kind="PVPCombat", result="loss", winner_combatant_id="Opponent",
                  loser_combatant_id="Player", is_final_battle=True,
                  player=dict(common, account_id="42", display_name="Player", hero_name="Vanessa"),
                  opponent=dict(common, account_id="99", display_name="Rival", hero_name="Dooley"))
    return dict(run=run, battles=[] if suffix else [battle])


class BundleV6Interop(unittest.TestCase):
    def check_bundle(self, data, suffix="", info=None):
        magic, version, size = struct.unpack_from(">8sII", data)
        self.assertEqual((magic, version), (b"BPPBNDL6", 6))
        self.assertTrue(0 < size <= 2097152 and 16 + size < len(data) <= 8388607)
        raw = data[16:16+size]
        self.assertFalse(raw.startswith(b"\xef\xbb\xbf"))
        m = json.loads(raw.decode("utf-8"))
        self.assertEqual(m["bundle_version"], 6)
        self.assertEqual((m["platform"], m["bundler_version"]), ("ios", "0.8.0"))
        self.assertTrue(re.fullmatch(r"[0-7][0-9A-HJKMNP-TV-Z]{25}", m["bundle_id"]))
        self.assertIs(type(m["created_at_ms"]), int)
        timestamp = sum(ALPHABET.index(c) << (45 - 5*i) for i, c in enumerate(m["bundle_id"][:10]))
        self.assertEqual(timestamp, m["created_at_ms"])
        run = m["run"]
        self.assertEqual(run["run_format_version"], 6)
        self.assertEqual((run["run_id"], run["player_account_id"]), ("run-01", "42"))
        for value in (run["run_id"], run["player_account_id"]):
            self.assertTrue(IDENTIFIER.fullmatch(value))
        projection = json.dumps(run["projection"], sort_keys=True)
        self.assertLessEqual(len(projection.encode()), 524288)
        # Compare typed JSON as well as values (True and 1 compare equal in Python).
        self.assertEqual(projection, json.dumps(expected_projection(suffix), sort_keys=True))
        segment = run["payload"]
        body = data[16+size:]
        n = segment["length"]
        self.assertTrue(type(n) is int and 0 < n <= 2097151)
        self.assertEqual(segment, dict(offset=0, length=n, sha256=hashlib.sha256(body[:n]).hexdigest(),
                                       content_type="application/x-bpp-run-v6"))
        if suffix == ".shot":
            self.assertEqual(body[n:], b"abc")
            self.assertEqual(m["screenshot"], dict(offset=n, length=3, content_type="image/webp",
                             sha256=hashlib.sha256(body[n:]).hexdigest(), width=12, height=13,
                             quality=85, captured_at_ms=100))
        else:
            self.assertNotIn("screenshot", m)
            self.assertEqual(len(body), n)
        stream = zlib.decompressobj(31)
        payload = stream.decompress(body[:n], 64*1024*1024 + 1)
        self.assertTrue(stream.eof and not stream.unused_data)
        self.assertEqual(payload, pack(expected_payload(suffix)))
        digest = hashlib.sha256(data)
        if info is not None:
            self.assertEqual(info, dict(bytes=len(data), bundle_id=m["bundle_id"], run_id=run["run_id"],
                             created_at_ms=timestamp, sha256Hex=digest.hexdigest(),
                             contentDigest="sha-256=:" + base64.b64encode(digest.digest()).decode() + ":"))
        return digest.hexdigest()

    def test_native_wire(self):
        self.assertEqual(self.check_bundle(NATIVE), GOLDEN_SHA)
        if "BPP_BUNDLE_SAMPLE" in os.environ:
            for suffix in ("", ".shot", ".missing", ".trim"):
                with self.subTest(suffix=suffix):
                    path = os.environ["BPP_BUNDLE_SAMPLE"] + suffix
                    info = json.loads(Path(path + ".json").read_text(encoding="utf-8"))
                    self.check_bundle(Path(path).read_bytes(), suffix, info)

    def test_corruption(self):
        for offset in (0, 11, 12, -1):
            data = bytearray(NATIVE)
            data[offset] ^= 1
            with self.subTest(offset=offset), self.assertRaises(AssertionError):
                self.check_bundle(data)
        for data in (NATIVE[:-1], NATIVE + b"\0"):
            with self.assertRaises(AssertionError):
                self.check_bundle(data)


if __name__ == "__main__":
    unittest.main()
