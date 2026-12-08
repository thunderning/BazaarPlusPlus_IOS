"""Pure-Python ARM64 Mach-O parser, dylib verifier, and LC_LOAD_DYLIB + ad-hoc signer."""

import hashlib
import struct

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 2
MH_DYLIB = 6

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0C
LC_ID_DYLIB = 0x0D
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_RPATH = 0x8000001C
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_CODE_SIGNATURE = 0x1D
LC_ENCRYPTION_INFO_64 = 0x2C
LC_BUILD_VERSION = 0x32

DYLIB_COMMANDS = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB}

CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSSLOT_CODEDIRECTORY = 0
CS_ADHOC = 0x00000002
CS_LINKER_SIGNED = 0x00020000
CS_HASH_TYPE_SHA256 = 2
CS_PAGE_SHIFT = 12
CS_PAGE_SIZE = 1 << CS_PAGE_SHIFT


def _align(value, boundary):
    return (value + boundary - 1) & ~(boundary - 1)


def _read_cstr(blob, offset, limit):
    if offset >= limit:
        return ""
    raw = blob[offset:limit].split(b"\x00", 1)[0]
    return raw.decode("utf-8", errors="replace")


def parse_macho(binary):
    """Parse an ARM64 Mach-O binary and return headers, segments, dylibs, rpaths, and signing metadata."""
    if len(binary) < 32:
        raise ValueError("Mach-O binary is too small")
    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<8I", binary, 0)
    if magic != MH_MAGIC_64 or cputype != CPU_TYPE_ARM64:
        raise ValueError("Expected a 64-bit ARM64 Mach-O binary")
    if 32 + sizeofcmds > len(binary):
        raise ValueError("Mach-O load commands extend beyond file end")

    commands = []
    segments = {}
    dylibs = []
    dylib_id = None
    rpaths = []
    encryption = None
    code_signature = None
    build_version = None
    first_sect_off = len(binary)

    offset = 32
    for index in range(ncmds):
        if offset + 8 > 32 + sizeofcmds:
            raise ValueError("Truncated Mach-O load command")
        cmd, size = struct.unpack_from("<II", binary, offset)
        if size < 8 or offset + size > 32 + sizeofcmds:
            raise ValueError(f"Invalid Mach-O load command size at index {index}")
        raw = binary[offset:offset + size]
        commands.append({"index": index, "offset": offset, "cmd": cmd, "size": size, "raw": raw})

        if cmd == LC_SEGMENT_64 and size >= 72:
            segname = raw[8:24].split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            vmaddr, vmsize, fileoff, filesize, maxprot, initprot, nsects, segflags = struct.unpack_from("<4Q4I", raw, 24)
            segments[segname] = {
                "offset": offset,
                "segname": segname,
                "vmaddr": vmaddr,
                "vmsize": vmsize,
                "fileoff": fileoff,
                "filesize": filesize,
                "maxprot": maxprot,
                "initprot": initprot,
                "nsects": nsects,
                "flags": segflags,
            }
            for s in range(nsects):
                soff = 72 + s * 80
                if soff + 80 > size:
                    raise ValueError("Invalid LC_SEGMENT_64 section entry")
                sect_fileoff = struct.unpack_from("<I", raw, soff + 48)[0]
                if 0 < sect_fileoff < first_sect_off:
                    first_sect_off = sect_fileoff
        elif cmd == LC_ID_DYLIB and size >= 24:
            str_off = struct.unpack_from("<I", raw, 8)[0]
            dylib_id = _read_cstr(raw, str_off, size)
        elif cmd in DYLIB_COMMANDS and size >= 24:
            str_off = struct.unpack_from("<I", raw, 8)[0]
            dylibs.append(_read_cstr(raw, str_off, size))
        elif cmd == LC_RPATH and size >= 12:
            str_off = struct.unpack_from("<I", raw, 8)[0]
            rpaths.append(_read_cstr(raw, str_off, size))
        elif cmd == LC_ENCRYPTION_INFO_64 and size >= 24:
            cryptoff, cryptsize, cryptid = struct.unpack_from("<III", raw, 8)
            encryption = {"offset": offset, "cryptoff": cryptoff, "cryptsize": cryptsize, "cryptid": cryptid}
        elif cmd == LC_CODE_SIGNATURE and size >= 16:
            dataoff, datasize = struct.unpack_from("<II", raw, 8)
            code_signature = {"offset": offset, "dataoff": dataoff, "datasize": datasize}
        elif cmd == LC_BUILD_VERSION and size >= 24:
            platform, minimum, sdk = struct.unpack_from("<III", raw, 8)
            build_version = (
                platform,
                f"{minimum >> 16}.{(minimum >> 8) & 255}.{minimum & 255}",
                f"{sdk >> 16}.{(sdk >> 8) & 255}.{sdk & 255}",
            )

        offset += size

    return {
        "magic": magic,
        "cputype": cputype,
        "cpusubtype": cpusubtype,
        "filetype": filetype,
        "ncmds": ncmds,
        "sizeofcmds": sizeofcmds,
        "flags": flags,
        "reserved": reserved,
        "commands": commands,
        "segments": segments,
        "first_sect_off": first_sect_off,
        "dylib_id": dylib_id,
        "dylibs": dylibs,
        "rpaths": rpaths,
        "encryption": encryption,
        "code_signature": code_signature,
        "build_version": build_version,
    }


def verify_dylib(binary, expected_install_name="@rpath/BazaarPlusPlus.dylib", expected_marker=None):
    """Validate an arm64 standalone plugin dylib has no non-system dependencies and is signed."""
    info = parse_macho(binary)
    if info["filetype"] != MH_DYLIB:
        raise ValueError(f"Expected MH_DYLIB (6), got {info['filetype']}")
    if info["dylib_id"] != expected_install_name:
        raise ValueError(f"Unexpected LC_ID_DYLIB: {info['dylib_id']!r}")
    if not info["code_signature"]:
        raise ValueError("Missing LC_CODE_SIGNATURE on dylib")
    for dep in info["dylibs"]:
        if not (dep.startswith("/System/Library/") or dep.startswith("/usr/lib/")):
            raise ValueError(f"Disallowed non-system dylib dependency: {dep}")
    if expected_marker and expected_marker.encode("utf-8") not in binary:
        raise ValueError("Missing build marker inside dylib")
    return info


def build_adhoc_code_signature(code_bytes, identifier, exec_seg_base, exec_seg_limit, exec_seg_flags=1):
    """Construct an Apple CS_SuperBlob containing a SHA-256 CS_CodeDirectory (version 0x20400)."""
    ident_bytes = identifier.encode("utf-8") + b"\x00"
    header_size = 88
    code_limit = len(code_bytes)
    n_code_slots = (code_limit + CS_PAGE_SIZE - 1) // CS_PAGE_SIZE
    ident_offset = header_size
    hash_offset = ident_offset + len(ident_bytes)
    hashes = bytearray()
    for page in range(n_code_slots):
        start = page * CS_PAGE_SIZE
        end = min(start + CS_PAGE_SIZE, code_limit)
        hashes.extend(hashlib.sha256(code_bytes[start:end]).digest())

    cd_length = hash_offset + len(hashes)
    code_limit_32 = code_limit if code_limit < (1 << 32) else 0
    code_limit_64 = 0 if code_limit < (1 << 32) else code_limit

    cd_header = struct.pack(
        ">9I4B4IQ3Q",
        CSMAGIC_CODEDIRECTORY,
        cd_length,
        0x20400,
        CS_ADHOC | CS_LINKER_SIGNED,
        hash_offset,
        ident_offset,
        0,
        n_code_slots,
        code_limit_32,
        32,
        CS_HASH_TYPE_SHA256,
        0,
        CS_PAGE_SHIFT,
        0,
        0,
        0,
        0,
        code_limit_64,
        exec_seg_base,
        exec_seg_limit,
        exec_seg_flags,
    )
    assert len(cd_header) == header_size
    cd_blob = cd_header + ident_bytes + hashes

    super_header_size = 20
    total_length = super_header_size + len(cd_blob)
    super_blob = struct.pack(
        ">5I",
        CSMAGIC_EMBEDDED_SIGNATURE,
        total_length,
        1,
        CSSLOT_CODEDIRECTORY,
        super_header_size,
    )
    return super_blob + cd_blob


def _pack_dylib_command(cmd, path, version=0x00050000):
    encoded = path.encode("utf-8") + b"\x00"
    cmdsize = _align(24 + len(encoded), 8)
    header = struct.pack("<6I", cmd, cmdsize, 24, 2, version, version)
    return header + encoded + b"\x00" * (cmdsize - 24 - len(encoded))


def _pack_rpath_command(rpath):
    encoded = rpath.encode("utf-8") + b"\x00"
    cmdsize = _align(12 + len(encoded), 8)
    header = struct.pack("<3I", LC_RPATH, cmdsize, 12)
    return header + encoded + b"\x00" * (cmdsize - 12 - len(encoded))


def inject_load_dylib(binary, dylib_path="@rpath/BazaarPlusPlus.dylib",
                      ensure_rpath="@executable_path/Frameworks", identifier="com.playthebazaar.TheBazaar"):
    """Inject LC_LOAD_DYLIB (and LC_RPATH if needed) into a decrypted ARM64 executable and ad-hoc sign."""
    info = parse_macho(binary)
    if info["filetype"] != MH_EXECUTE:
        raise ValueError(f"Expected MH_EXECUTE (2), got {info['filetype']}")
    if info["encryption"] and info["encryption"]["cryptid"] != 0:
        raise ValueError("输入 IPA 的主程序仍处于 FairPlay 加密状态（未脱壳），请使用干净的脱壳 IPA。")
    if dylib_path in info["dylibs"]:
        raise ValueError(f"主程序已注入 {dylib_path}，请使用未修改的原版脱壳 IPA。")

    extra_cmds = bytearray()
    added_cmds = 0
    if ensure_rpath and ensure_rpath not in info["rpaths"]:
        extra_cmds.extend(_pack_rpath_command(ensure_rpath))
        added_cmds += 1
    extra_cmds.extend(_pack_dylib_command(LC_LOAD_DYLIB, dylib_path))
    added_cmds += 1

    old_cmds_end = 32 + info["sizeofcmds"]
    existing_sig = info["code_signature"]
    need_new_sig_cmd = existing_sig is None
    if need_new_sig_cmd:
        extra_cmds.extend(struct.pack("<4I", LC_CODE_SIGNATURE, 16, 0, 0))
        added_cmds += 1

    new_cmds_end = old_cmds_end + len(extra_cmds)
    if new_cmds_end > info["first_sect_off"]:
        raise ValueError(
            f"Mach-O header padding 不足（需要 {len(extra_cmds)} 字节，剩余 {info['first_sect_off'] - old_cmds_end} 字节）。"
        )

    if existing_sig and existing_sig["dataoff"] + existing_sig["datasize"] == len(binary):
        code_end = existing_sig["dataoff"]
        sig_cmd_offset = existing_sig["offset"]
    else:
        code_end = _align(len(binary), 16)
        sig_cmd_offset = existing_sig["offset"] if existing_sig else (new_cmds_end - 16)

    buf = bytearray(binary[:code_end])
    if len(buf) < code_end:
        buf.extend(b"\x00" * (code_end - len(buf)))

    # Write header count/size and append new load commands into header padding.
    new_ncmds = info["ncmds"] + added_cmds
    new_sizeofcmds = info["sizeofcmds"] + len(extra_cmds)
    struct.pack_into("<II", buf, 16, new_ncmds, new_sizeofcmds)
    buf[old_cmds_end:new_cmds_end] = extra_cmds

    text_seg = info["segments"].get("__TEXT")
    linkedit_seg = info["segments"].get("__LINKEDIT")
    if not text_seg or not linkedit_seg:
        raise ValueError("Missing __TEXT or __LINKEDIT segment")

    exec_seg_base = text_seg["fileoff"]
    exec_seg_limit = text_seg["filesize"]

    # Pre-compute signature length before hashing so LC_CODE_SIGNATURE & __LINKEDIT match final header bytes.
    sig_len = len(build_adhoc_code_signature(bytes(code_end), identifier, exec_seg_base, exec_seg_limit))
    new_total_len = code_end + sig_len
    new_linkedit_filesize = new_total_len - linkedit_seg["fileoff"]
    new_linkedit_vmsize = _align(new_linkedit_filesize, 0x4000)

    struct.pack_into("<II", buf, sig_cmd_offset + 8, code_end, sig_len)
    struct.pack_into("<Q", buf, linkedit_seg["offset"] + 32, new_linkedit_vmsize)
    struct.pack_into("<Q", buf, linkedit_seg["offset"] + 48, new_linkedit_filesize)

    signature = build_adhoc_code_signature(bytes(buf), identifier, exec_seg_base, exec_seg_limit)
    if len(signature) != sig_len:
        raise RuntimeError("Ad-hoc code signature size mismatch")
    return bytes(buf) + signature
