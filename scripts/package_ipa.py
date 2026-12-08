"""Build the iOS executable and package a local, signable catalog test IPA."""

import argparse
import copy
import hashlib
import json
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile
from panel_manifest import STAMP, digest, verify

ROOT = Path(__file__).resolve().parents[1]
APP = "Payload/TheBazaar.app/"
PANEL = APP + "BPPCatalog/"
INFO = APP + "Info.plist"


def load_commands(binary):
    header = struct.unpack_from("<8I", binary)
    if header[:4] != (0xFEEDFACF, 0x0100000C, 0, 2):
        raise ValueError("Expected an ARM64 executable")
    offset = 32
    commands = {}
    for _ in range(header[4]):
        cmd, size = struct.unpack_from("<II", binary, offset)
        if size < 8 or offset + size > len(binary):
            raise ValueError("Invalid Mach-O load command")
        commands[cmd] = binary[offset:offset + size]
        offset += size
    return commands


def platform_version(commands):
    platform, minimum, sdk = struct.unpack_from("<III", commands[0x32], 8)
    if platform != 2:
        raise ValueError("Expected iPhoneOS")
    return tuple(f"{value >> 16}.{(value >> 8) & 255}.{value & 255}" for value in (minimum, sdk))


def build_host(sdk, llvm, stage, version, marker):
    objects = []
    for filename in ("UnityRuntimeCache.c", "GameFrameSchedule.c"):
        obj = stage / (filename + ".o")
        subprocess.run([
            str(llvm / "clang.exe"), "--no-default-config", "-target", f"arm64-apple-ios{version[0]}",
            "-isysroot", str(sdk), "-std=c11", "-Os", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-parameter", "-c", str(ROOT / "src/ios" / filename),
            "-o", str(obj),
        ], check=True)
        objects.append(str(obj))
    for filename in ("Launcher.m", "CoreWebHost.m", "CatalogServer.m", "GameCatalog.m", "CatalogArtwork.m", "UnityRuntime.m",
                     "GameFrameCoordinator.m", "GameEncounters.m", "ItemPreviewView.m", "CombatStatus.m", "CombatClockView.m"):
        obj = stage / (filename + ".o")
        subprocess.run([
            str(llvm / "clang.exe"), "--no-default-config", "-target", f"arm64-apple-ios{version[0]}",
            "-isysroot", str(sdk), "-fobjc-arc", "-fblocks", "-Os", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-parameter", f'-DBPP_BUILD_MARKER="{marker}"', "-c", str(ROOT / "src/ios" / filename),
            "-o", str(obj),
        ], check=True)
        objects.append(str(obj))
    out = stage / "TheBazaar"
    subprocess.run([
        str(llvm / "ld64.lld.exe"), "-arch", "arm64", "-platform_version", "ios", *version,
        "-syslibroot", str(sdk), "-rpath", "@executable_path/Frameworks", "-headerpad", "0x4000",
        "-framework", "Foundation", "-framework", "UIKit", "-framework", "WebKit",
        "-framework", "QuartzCore", "-framework", "CoreGraphics",
        "-lSystem", "-lobjc", "-lsqlite3", "-adhoc_codesign", "-o", str(out), *objects,
    ], check=True)
    binary = out.read_bytes()
    commands = load_commands(binary)
    if platform_version(commands) != version or not {0x80000028, 0x1D} <= commands.keys():
        raise ValueError("Missing launcher entry, signing slot or expected SDK")
    if marker.encode() not in binary:
        raise ValueError("Missing launcher build marker")
    return binary


def package(args):
    output = args.output.resolve()
    if output.exists():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    panel = args.panel.resolve()
    framework = panel / "_framework"
    for required in (panel / "index.html", panel / "app.mjs", panel / "catalog-panel.mjs", panel / "catalog-close.js",
                     panel / "catalog.json", panel / "catalog-shortcut.png",
                     panel / "host.html", panel / "host.mjs", panel / "core-runtime.mjs",
                     panel / "encounter-core.html", panel / "encounter-core.mjs", panel / "encounter-client.mjs",
                     panel / "card-art.mjs",
                     panel / "ten-win.html", panel / "ten-win.mjs", panel / "ten-win-panel.mjs", panel / "ten-win.css",
                     panel / "ten-win-shortcut.png", panel / "ten-win-close.js",
                     panel / "art/control-normal.png", panel / "art/control-selected.png",
                     panel / "ten-win-builds.json", framework / "dotnet.js"):
        if not required.is_file():
            raise FileNotFoundError(required)
    if not any(framework.glob("BazaarPlusPlus.Core*")) or not any(framework.glob("CatalogCore*")):
        raise ValueError("Shared Core and iOS bridge must both be present")
    catalog_path = panel / "catalog.json"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    for card in catalog["cards"]:
        if not (panel / card["art"]).is_file():
            raise FileNotFoundError(card["art"])
    inputs = verify(panel)
    source_revision = inputs["sourceRevision"]
    corpus_path = panel / "ten-win-builds.json"
    corpus = json.loads(corpus_path.read_text(encoding="utf-8"))
    if (corpus["kind"], corpus["schema_version"]) != ("ten_win_builds", 2):
        raise ValueError("Unsupported ten-win corpus")
    corpus_hash = inputs["files"][corpus_path.name]
    catalog_hash = inputs["files"][catalog_path.name]
    marker = f"ios-catalog-13334-{source_revision[:9]}-{catalog_hash[:9]}-{corpus_hash[:9]}"
    if not re.fullmatch(r"[a-z0-9-]+", marker):
        raise ValueError("Invalid build marker")
    manifest = {
        "build": marker, "game": "1.0.10 (13334)", "sourceRevision": source_revision,
        "coreRevision": inputs["coreRevision"], "catalogSha256": catalog_hash,
        "tenWinCorpus": {
            "sha256": corpus_hash, "generatedAt": corpus["generated_at"],
            "window": corpus["window"], "buildCount": sum(len(hero["builds"]) for hero in corpus["heroes"].values()),
        },
        "catalogSource": "game-cache-with-bundled-fallback",
        "encounterSource": "game-cache",
        "artworkSource": "unity-addressables-with-bundled-fallback",
        "addressablesCatalog": catalog["catalogHash"], "cards": len(catalog["cards"]),
        "excludedWithoutArt": catalog["excludedWithoutArt"],
        "gameDataSha256": catalog["gameDataSha256"], "translationSha256": catalog["translationSha256"],
    }
    manifest_data = json.dumps(manifest, indent=2).encode("utf-8")
    paths = {PANEL + file: panel / file for file in inputs["files"]}
    paths[PANEL + STAMP] = panel / STAMP
    build_entry = PANEL + "build.json"
    if build_entry in paths:
        raise ValueError("Panel already contains a build record")

    with tempfile.TemporaryDirectory(dir=output.parent) as temporary, ZipFile(args.source) as stock:
        stage = Path(temporary)
        target = stage / "catalog.ipa"
        info = plistlib.loads(stock.read(INFO))
        unity = plistlib.loads(stock.read(APP + "Frameworks/UnityFramework.framework/Info.plist"))
        if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"],
                unity["NSPrincipalClass"]) != ("com.playthebazaar.TheBazaar", "1.0.10", "13334", "UnityFramework"):
            raise ValueError("Unsupported game build")
        addressables_hash = stock.read(APP + "Data/Raw/aa/catalog.hash").decode().strip()
        if addressables_hash != catalog["catalogHash"]:
            raise ValueError("Catalog art came from a different IPA")
        if any(entry.startswith(PANEL) for entry in stock.namelist()):
            raise ValueError("Use the stock IPA as input")
        main = APP + info["CFBundleExecutable"]
        version = platform_version(load_commands(stock.read(main)))
        binary = build_host(args.sdk.resolve(), args.llvm.resolve(), stage, version, marker)
        replacements = {main: binary}
        print(f"Packaging {marker}", flush=True)
        with ZipFile(target, "w", allowZip64=True) as archive:
            archive.comment = stock.comment
            for original in stock.infolist():
                entry = copy.copy(original)
                entry._compresslevel = 1
                if entry.filename in replacements:
                    archive.writestr(entry, replacements[entry.filename], compresslevel=1)
                else:
                    with stock.open(original) as reader, archive.open(entry, "w") as writer:
                        shutil.copyfileobj(reader, writer, 4 * 1024 * 1024)
            for name, path in paths.items():
                archive.write(path, name, ZIP_DEFLATED, compresslevel=1)
            archive.writestr(build_entry, manifest_data, ZIP_DEFLATED)

        with ZipFile(target) as archive:
            if archive.namelist() != stock.namelist() + list(paths) + [build_entry] or archive.testzip():
                raise ValueError("IPA integrity check failed")
            for entry in stock.infolist():
                updated = archive.getinfo(entry.filename)
                if entry.filename not in replacements and (entry.CRC, entry.file_size) != (updated.CRC, updated.file_size):
                    raise ValueError(f"Stock resource was changed: {entry.filename}")
            for name, data in (replacements | {build_entry: manifest_data}).items():
                if archive.read(name) != data:
                    raise ValueError(f"Unexpected packed contents: {name}")
            for name, path in paths.items():
                with archive.open(name) as payload:
                    if hashlib.file_digest(payload, "sha256").hexdigest() != digest(path):
                        raise ValueError(f"Packaged resource differs from input: {name}")
        target.rename(output)
    manifest.update({"path": str(output), "bytes": output.stat().st_size, "sha256": digest(output)})
    output.with_suffix(".build.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(json.dumps(manifest, indent=2), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for argument in ("source", "output", "sdk", "llvm", "panel"):
        parser.add_argument(argument, type=Path)
    package(parser.parse_args())
