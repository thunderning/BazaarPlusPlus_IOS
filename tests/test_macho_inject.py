import hashlib
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import inject_ipa
import build_plugin  # noqa: E402
import macho_inject  # noqa: E402


def make_minimal_arm64_exe(*, cryptid=None, with_rpath=True, with_code_sig=True):
    """Build a minimal valid 64-bit ARM64 Mach-O executable with header padding."""
    ncmds = 3
    text_sect_off = 0x4000
    text_size = 0x4000
    linkedit_off = 0x8000
    linkedit_base_size = 0x200

    # __PAGEZERO (72) + __TEXT (72 + 80) + __LINKEDIT (72)
    text_seg = bytearray(72 + 80)
    struct.pack_into("<II16s4Q4I", text_seg, 0,
                     macho_inject.LC_SEGMENT_64, 152, b"__TEXT",
                     0x100000000, 0x8000, 0, 0x8000, 5, 5, 1, 0)
    struct.pack_into("<16s16s2Q8I", text_seg, 72,
                     b"__text", b"__TEXT", 0x100004000, 16, text_sect_off, 4, 0, 0, 0x80000400, 0, 0, 0)

    pagezero = struct.pack("<II16s4Q4I", macho_inject.LC_SEGMENT_64, 72, b"__PAGEZERO",
                           0, 0x100000000, 0, 0, 0, 0, 0, 0)
    linkedit = struct.pack("<II16s4Q4I", macho_inject.LC_SEGMENT_64, 72, b"__LINKEDIT",
                           0x100008000, 0x4000, linkedit_off, linkedit_base_size, 1, 1, 0, 0)

    cmds = bytearray()
    cmds.extend(pagezero)
    cmds.extend(text_seg)
    cmds.extend(linkedit)

    if with_rpath:
        cmds.extend(macho_inject._pack_rpath_command("@executable_path/Frameworks"))
        ncmds += 1
    if cryptid is not None:
        cmds.extend(struct.pack("<6I", macho_inject.LC_ENCRYPTION_INFO_64, 24, 0x4000, text_size, cryptid, 0))
        ncmds += 1

    code_end = linkedit_off + linkedit_base_size
    sig_cmd_offset = None
    if with_code_sig:
        sig_cmd_offset = 32 + len(cmds)
        cmds.extend(struct.pack("<4I", macho_inject.LC_CODE_SIGNATURE, 16, code_end, 0))
        ncmds += 1

    header = struct.pack("<8I", macho_inject.MH_MAGIC_64, macho_inject.CPU_TYPE_ARM64, 0,
                         macho_inject.MH_EXECUTE, ncmds, len(cmds), 0x200085, 0)

    buf = bytearray(code_end)
    buf[:32] = header
    buf[32:32 + len(cmds)] = cmds
    # Put ARM64 RET instruction in __text
    struct.pack_into("<I", buf, text_sect_off, 0xD65F03C0)

    if with_code_sig:
        sig = macho_inject.build_adhoc_code_signature(bytes(buf), "com.test.app", 0, 0x8000)
        new_linkedit_size = linkedit_base_size + len(sig)
        struct.pack_into("<II", buf, sig_cmd_offset + 8, code_end, len(sig))
        linkedit_cmd_off = 32 + len(pagezero) + len(text_seg)
        struct.pack_into("<Q", buf, linkedit_cmd_off + 32, 0x4000)
        struct.pack_into("<Q", buf, linkedit_cmd_off + 48, new_linkedit_size)
        sig = macho_inject.build_adhoc_code_signature(bytes(buf), "com.test.app", 0, 0x8000)
        buf.extend(sig)

    return bytes(buf)


def verify_adhoc_signature(binary):
    info = macho_inject.parse_macho(binary)
    sig_meta = info["code_signature"]
    assert sig_meta is not None
    sig = binary[sig_meta["dataoff"]:sig_meta["dataoff"] + sig_meta["datasize"]]
    magic, total_len, count = struct.unpack_from(">3I", sig, 0)
    assert magic == macho_inject.CSMAGIC_EMBEDDED_SIGNATURE
    # Apple codesign can leave zero padding in the LC_CODE_SIGNATURE allocation.
    assert 12 + 8 * count <= total_len <= len(sig)
    assert not any(sig[total_len:])
    assert count >= 1

    cd_off = None
    for idx in range(count):
        slot_type, off = struct.unpack_from(">2I", sig, 12 + idx * 8)
        if slot_type == macho_inject.CSSLOT_CODEDIRECTORY:
            cd_off = off
            break
    assert cd_off is not None
    cd_magic, cd_len, version, flags, hash_off, ident_off, n_special, n_code, code_limit, \
        hash_size, hash_type, _platform, page_shift, _spare2 = struct.unpack_from(">9I4BI", sig, cd_off)
    assert cd_magic == macho_inject.CSMAGIC_CODEDIRECTORY
    assert version >= 0x20400
    assert (flags & macho_inject.CS_ADHOC) != 0
    assert hash_size == 32 and hash_type == macho_inject.CS_HASH_TYPE_SHA256
    assert code_limit == sig_meta["dataoff"]
    page_size = 1 << page_shift
    for page in range(n_code):
        start = page * page_size
        end = min(start + page_size, code_limit)
        expected = hashlib.sha256(binary[start:end]).digest()
        actual = sig[cd_off + hash_off + page * 32:cd_off + hash_off + (page + 1) * 32]
        assert actual == expected, f"page {page} SHA-256 mismatch"
    return info


class MachoInjectTests(unittest.TestCase):
    def test_game_mode_preserves_format_and_nested_keys(self):
        for fmt in (plistlib.FMT_BINARY, plistlib.FMT_XML):
            with self.subTest(fmt=fmt):
                info = {"LSSupportsGameMode": False, "LSApplicationCategoryType": "old",
                        "custom": ["中文", {"bytes": b"data"}]}
                original = plistlib.dumps(info, fmt=fmt)
                result = inject_ipa.game_mode_plist(original, info)
                updated = plistlib.loads(result, fmt=fmt)
                self.assertIs(updated["LSSupportsGameMode"], True)
                self.assertEqual(updated["LSApplicationCategoryType"], "public.app-category.games")
                self.assertEqual(updated["custom"], info["custom"])
                self.assertEqual(inject_ipa.game_mode_plist(result, updated), result)

    def test_inject_adds_dylib_and_valid_signature(self):
        exe = make_minimal_arm64_exe(cryptid=0, with_rpath=False, with_code_sig=True)
        patched = macho_inject.inject_load_dylib(exe)
        info = verify_adhoc_signature(patched)
        self.assertIn("@executable_path/Frameworks", info["rpaths"])
        self.assertIn("@rpath/BazaarPlusPlus.dylib", info["dylibs"])
        linkedit = info["segments"]["__LINKEDIT"]
        self.assertEqual(linkedit["fileoff"] + linkedit["filesize"], len(patched))
        self.assertEqual(linkedit["vmsize"] % 0x4000, 0)

    def test_inject_without_existing_signature(self):
        exe = make_minimal_arm64_exe(cryptid=0, with_rpath=True, with_code_sig=False)
        patched = macho_inject.inject_load_dylib(exe)
        info = verify_adhoc_signature(patched)
        self.assertEqual(info["dylibs"], ["@rpath/BazaarPlusPlus.dylib"])

    def test_rejects_encrypted_binary(self):
        exe = make_minimal_arm64_exe(cryptid=1)
        with self.assertRaisesRegex(ValueError, "FairPlay|脱壳"):
            macho_inject.inject_load_dylib(exe)

    def test_rejects_double_injection(self):
        exe = make_minimal_arm64_exe(cryptid=0)
        patched = macho_inject.inject_load_dylib(exe)
        with self.assertRaisesRegex(ValueError, "已注入"):
            macho_inject.inject_load_dylib(patched)

    def test_stock_ipa_main_binary_if_present(self):
        ipa = ROOT / "com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa"
        if not ipa.is_file():
            self.skipTest("Stock IPA not present")
        with ZipFile(ipa) as z:
            stock_main = z.read("Payload/TheBazaar.app/TheBazaar")
        patched = macho_inject.inject_load_dylib(stock_main)
        info = verify_adhoc_signature(patched)
        self.assertIn("@rpath/BazaarPlusPlus.dylib", info["dylibs"])
        self.assertIn("@executable_path/Frameworks", info["rpaths"])

    def test_compile_minimal_dylib_if_toolchain_present(self):
        tools = Path(os.environ.get("LOCALAPPDATA", "")) / "NS Port Builder"
        sdk_env = os.environ.get("BPP_IOS_SDK")
        llvm_env = os.environ.get("BPP_LLVM_BIN")
        sdk = Path(sdk_env) if sdk_env is not None else tools / "sdks/iPhoneOS27.2.sdk"
        llvm = Path(llvm_env) if llvm_env is not None else tools / "tools/llvm-mingw-20261020/bin"
        if not sdk.is_dir():
            if sdk_env is not None:
                self.fail(f"BPP_IOS_SDK does not point to a directory: {sdk}")
            self.skipTest("Set BPP_IOS_SDK to run the iOS dylib test")
        try:
            toolchain = build_plugin.resolve_toolchain(llvm)
        except FileNotFoundError as error:
            if llvm_env is not None:
                raise
            self.skipTest(f"Set BPP_LLVM_BIN to run the iOS dylib test ({error})")

        min_ios = "15.0.0"
        sdk_version = build_plugin.resolve_sdk_version(sdk)
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            src = tmp_dir / "probe.c"
            obj = tmp_dir / "probe.o"
            out = tmp_dir / "BazaarPlusPlus.dylib"
            src.write_text('const char *marker = "bpp-test-marker"; void entry(void) {}\n', encoding="utf-8")
            subprocess.run([
                *build_plugin.compile_command(toolchain.clang, sdk, min_ios),
                "-c", str(src), "-o", str(obj),
            ], check=True)
            build_plugin.link_dylib(toolchain, sdk, out, min_ios, sdk_version, [obj])
            binary = out.read_bytes()
            info = macho_inject.verify_dylib(binary, expected_marker="bpp-test-marker")
            verify_adhoc_signature(binary)
            self.assertEqual(info["filetype"], macho_inject.MH_DYLIB)


if __name__ == "__main__":
    unittest.main()
