"""Build the standalone arm64 BazaarPlusPlus.dylib + BPPCatalog.bundle plugin package."""

import argparse
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from xml.parsers.expat import ExpatError
from zipfile import ZIP_DEFLATED, ZipFile

from macho_inject import verify_dylib
from panel_manifest import STAMP, committed_source, digest, verify

ROOT = Path(__file__).resolve().parents[1]
DYLIB_INSTALL_NAME = "@rpath/BazaarPlusPlus.dylib"
DEFAULT_SDK_VERSION = "26.2.0"

C_SOURCES = ("HapticsPolicy.c", "NativePresentation.c", "NetworkLatencyMath.c", "VersionCheckMath.c", "AudioBankPolicy.c", "RankDisplayMath.c", "CollectionFilterMath.c", "UnityRuntimeCache.c", "GameFrameSchedule.c", "PowerGovernorMath.c", "TooltipDockMath.c", "OverlayLayoutMath.c", "HistoryState.c", "HistoryStore.c", "NativeReplayStore.c", "NativeReplayGate.c", "NativeReplayIdentity.c", "BundleV6MsgPack.c")
OBJC_SOURCES = (
    "NetworkLatency.m", "NetworkLatencyView.m",
    "Launcher.m",
    "Haptics.m", "HapticsObserver.m", "NotoFallback.m",
    "PluginBundle.m",
    "CoreWebHost.m",
    "CatalogServer.m",
    "GameCatalog.m",
    "CatalogArtwork.m",
    "DebugLog.m",
    "DiagnosticExport.m",
    "VersionCheck.m",
    "SessionHealth.m",
    "UnityRuntime.m",
    "GameFrameCoordinator.m",
    "AudioBankSupervisor.m",
    "GameEncounters.m",
    "QoL.m",
    "RankDisplay.m",
    "CollectionFilter.m",
    "RunMessageHooks.m",
    "RunSkillImpact.m",
    "RunSkillStore.m",
    "DisplayTuning.m",
    "TooltipExtras.m",
    "TooltipDock.m",
    "History.m",
    "BundleV6.m",
    "EndOfRunScreenshot.m",
    "BundleOutbox.m",
    "BundleUploader.m",
    "NativeReplay.m",
    "NativeReplayEngine.m",
    "NativeReplayOverlay.m",
    "NativeReplayPreflight.m",
    "NativeReplayCleanup.m",
    "NativeReplayCodec.m",
    "HistoryValues.m",
    "HistoryArchive.m",
    "HistoryServices.m",
    "HistoryProbe.m",
    "HistoryMenu.m",
    "ItemPreviewView.m",
    "CombatStatus.m",
    "CombatClockView.m",
)

INSTALL_GUIDE = """# BazaarPlusPlus iOS 插件包 v{version} 安装说明

本插件包**不包含《The Bazaar》游戏本体**，可与任意干净脱壳版《The Bazaar》IPA 配合使用，也支持游戏小更新后直接沿用。

## 方式一：LiveContainer 独立插件模式（推荐）

无需每次重打包游戏 IPA，游戏更新脱壳包后可直接替换游戏且保留插件与存档：

1. 在手机侧载安装 **LiveContainer**（推荐配合 SideStore 免电脑续签）。
2. 将干净脱壳版《The Bazaar》`.ipa` 导入 LiveContainer。
3. 在 LiveContainer 的 **Tweaks** 页面新建文件夹（例如 `BazaarPlusPlus`），将本包内的两个条目一并放入该文件夹：
   - `BazaarPlusPlus.dylib`
   - `BPPCatalog.bundle`
4. 在 Apps 列表长按《The Bazaar》→ **Settings** → **Tweak Folder** 选择刚才创建的 `BazaarPlusPlus` 文件夹，启动游戏即可。

## 方式二：签名器直接注入

- **Sideloadly / ESign / Feather**：打开干净脱壳游戏 IPA，同时添加本包内的 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` 后签名安装。
- **TrollFools**：在支持的 iOS 设备上选择游戏，同时注入上述两个条目。

## 方式三：桌面注入工具

从同一 GitHub Release 另行下载 `BazaarPlusPlus-iOS-v{version}-injector.zip`。解压工具包后，按其中的 `README.md` 选择本插件 ZIP 或解压后的插件目录。
"""


def read_plugin_version():
    version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?", version):
        raise ValueError(f"Invalid VERSION format: {version!r}")
    return version


def resolve_sdk_version(sdk, explicit=None):
    if explicit is not None:
        return explicit
    for filename, load in (("SDKSettings.json", json.load), ("SDKSettings.plist", plistlib.load)):
        try:
            with (sdk / filename).open("rb") as settings:
                data = load(settings)
        except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
            continue
        version = data.get("Version") if isinstance(data, dict) else None
        if isinstance(version, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version):
            return version
    return DEFAULT_SDK_VERSION


@dataclass(frozen=True)
class Toolchain:
    clang: Path
    linker: Path
    codesign: Path | None = None


def resolve_toolchain(bin_dir, *, platform=None):
    platform = sys.platform if platform is None else platform

    def find_tool(name):
        candidates = (bin_dir / name, bin_dir / f"{name}.exe")
        if platform == "win32":
            candidates = candidates[::-1]
        return next((path for path in candidates if path.is_file()), None)

    clang = find_tool("clang")
    linker = find_tool("ld64.lld")
    if clang is None:
        raise FileNotFoundError(f"clang not found in {bin_dir}")
    if linker is not None:
        return Toolchain(clang, linker)
    if platform == "darwin":
        linker = bin_dir / "ld"
        if linker.is_file():
            return Toolchain(clang, linker, Path("/usr/bin/codesign"))
        raise FileNotFoundError(f"ld64.lld or Xcode ld not found in {bin_dir}")
    raise FileNotFoundError(f"ld64.lld not found in {bin_dir}")


def compile_command(clang, sdk, min_ios, *, objective_c=False):
    command = [str(clang), "--no-default-config", "-target", f"arm64-apple-ios{min_ios}",
               "-isysroot", str(sdk)]
    subframeworks = sdk / "System/Library/SubFrameworks"
    if objective_c and subframeworks.is_dir():
        command.extend(["-iframework", str(subframeworks)])
    return command


def link_dylib(tools, sdk, out, min_ios, sdk_version, objects):
    command = [
        str(tools.linker), "-dylib", "-arch", "arm64", "-platform_version", "ios", min_ios, sdk_version,
        "-syslibroot", str(sdk), "-install_name", DYLIB_INSTALL_NAME, "-headerpad_max_install_names",
        "-framework", "Foundation", "-framework", "UIKit", "-framework", "WebKit",
        "-framework", "QuartzCore", "-framework", "CoreGraphics", "-framework", "ImageIO",
        "-framework", "CoreHaptics", "-framework", "AVFoundation", "-framework", "Network", "-framework", "Security",
        "-lSystem", "-lobjc", "-lsqlite3", "-lz",
    ]
    if tools.codesign is None:
        command.append("-adhoc_codesign")
    subprocess.run([*command, "-o", str(out), *map(str, objects)], check=True)
    if tools.codesign is not None:
        subprocess.run([str(tools.codesign), "--force", "--sign", "-", str(out)], check=True)
        subprocess.run([str(tools.codesign), "--verify", "--strict", str(out)], check=True)


def build_dylib(sdk, llvm, stage, min_ios, sdk_version, marker):
    tools = resolve_toolchain(llvm)
    sdk_version = resolve_sdk_version(sdk, sdk_version)
    objects = []
    for filename in C_SOURCES:
        obj = stage / (filename + ".o")
        subprocess.run([
            *compile_command(tools.clang, sdk, min_ios),
            "-std=c11", "-Os", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-parameter", "-c", str(ROOT / "src/ios" / filename),
            "-o", str(obj),
        ], check=True)
        objects.append(obj)
    for filename in OBJC_SOURCES:
        obj = stage / (filename + ".o")
        subprocess.run([
            *compile_command(tools.clang, sdk, min_ios, objective_c=True),
            "-fobjc-arc", "-fblocks", "-Os", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-parameter", f'-DBPP_PLUGIN_VERSION="{read_plugin_version()}"', f'-DBPP_BUILD_MARKER="{marker}"', "-c", str(ROOT / "src/ios" / filename),
            "-o", str(obj),
        ], check=True)
        objects.append(obj)

    out = stage / "BazaarPlusPlus.dylib"
    link_dylib(tools, sdk, out, min_ios, sdk_version, objects)
    binary = out.read_bytes()
    verify_dylib(binary, expected_install_name=DYLIB_INSTALL_NAME, expected_marker=marker)
    return binary


def validate_panel(panel, source_revision, *, reuse=False):
    framework = panel / "_framework"
    for required in (
        panel / "index.html", panel / "app.mjs", panel / "catalog-panel.mjs", panel / "catalog-close.js",
        panel / "catalog.json", panel / "catalog-shortcut.png",
        panel / "host.html", panel / "host.mjs", panel / "core-runtime.mjs",
        panel / "encounter-core.html", panel / "encounter-core.mjs", panel / "encounter-client.mjs",
        panel / "card-art.mjs", panel / "history-panel.mjs", panel / "history.css",
        panel / "battle-result-badges.png", panel / "run-state-badges.png",
        panel / "history-menu.png", panel / "BazaarPlusPlus-LICENSE.txt",
        panel / "ten-win.html", panel / "ten-win.mjs", panel / "ten-win-panel.mjs", panel / "ten-win.css",
        panel / "ten-win-shortcut.png", panel / "ten-win-close.js",
        panel / "art/control-normal.png", panel / "art/control-selected.png",
        panel / "ten-win-builds.json", framework / "dotnet.js",
    ):
        if not required.is_file():
            raise FileNotFoundError(required)
    if not any(framework.glob("BazaarPlusPlus.Core*")) or not any(framework.glob("CatalogCore*")):
        raise ValueError("Shared Core and iOS bridge must both be present")
    catalog_path = panel / "catalog.json"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    for card in catalog["cards"]:
        if not (panel / card["art"]).is_file():
            raise FileNotFoundError(card["art"])
    inputs = verify(panel, source_revision, reuse=reuse)
    corpus_path = panel / "ten-win-builds.json"
    corpus = json.loads(corpus_path.read_text(encoding="utf-8"))
    if (corpus["kind"], corpus["schema_version"]) != ("ten_win_builds", 2):
        raise ValueError("Unsupported ten-win corpus")
    return inputs, catalog, corpus


def build_plugin(sdk, llvm, panel, output_dir, min_ios="15.0.0", sdk_version=None, *, reuse_panel=False):
    version = read_plugin_version()
    panel = panel.resolve()
    sdk = sdk.resolve()
    llvm = llvm.resolve()
    output_dir = output_dir.resolve()
    if not (sdk / "System/Library/Frameworks/UIKit.framework/Headers/UIKit.h").is_file():
        raise FileNotFoundError(f"iPhoneOS SDK with UIKit headers not found: {sdk}")
    sdk_version = resolve_sdk_version(sdk, sdk_version)

    source_revision = committed_source()
    inputs, catalog, corpus = validate_panel(panel, source_revision, reuse=reuse_panel)
    catalog_hash = inputs["files"]["catalog.json"]
    corpus_hash = inputs["files"]["ten-win-builds.json"]
    marker = f"bpp-ios-{version}-{source_revision[:9]}-{catalog_hash[:9]}-{corpus_hash[:9]}"
    if not re.fullmatch(r"[a-z0-9.-]+", marker):
        raise ValueError(f"Invalid build marker: {marker}")

    plugin_name = f"BazaarPlusPlus-iOS-v{version}-plugin"
    plugin_dir = output_dir / plugin_name
    zip_path = output_dir / f"{plugin_name}.zip"
    build_json_path = output_dir / f"{plugin_name}.build.json"
    output_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(dir=output_dir) as temporary:
        stage = Path(temporary)
        dylib_bytes = build_dylib(sdk, llvm, stage, min_ios, sdk_version, marker)

        staged_plugin = stage / plugin_name
        staged_plugin.mkdir(parents=True)
        dylib_out = staged_plugin / "BazaarPlusPlus.dylib"
        dylib_out.write_bytes(dylib_bytes)

        bundle_dir = staged_plugin / "BPPCatalog.bundle"
        bundle_dir.mkdir()
        for rel in inputs["files"]:
            src = panel / rel
            dst = bundle_dir / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
        shutil.copy2(panel / STAMP, bundle_dir / STAMP)

        bundle_manifest = {
            "version": version,
            "build": marker,
            "sourceRevision": source_revision,
            "panelSourceRevision": inputs["sourceRevision"],
            "coreRevision": inputs["coreRevision"],
            "catalogSha256": catalog_hash,
            "tenWinCorpus": {
                "sha256": corpus_hash,
                "generatedAt": corpus["generated_at"],
                "window": corpus["window"],
                "buildCount": sum(len(hero["builds"]) for hero in corpus["heroes"].values()),
            },
            "catalogSource": "game-cache-with-bundled-fallback",
            "encounterSource": "game-cache",
            "artworkSource": "unity-addressables-with-bundled-fallback",
            "addressablesCatalog": catalog["catalogHash"],
            "cards": len(catalog["cards"]),
            "excludedWithoutArt": catalog["excludedWithoutArt"],
            "gameDataSha256": catalog["gameDataSha256"],
            "translationSha256": catalog["translationSha256"],
        }
        (bundle_dir / "build.json").write_text(json.dumps(bundle_manifest, indent=2), encoding="utf-8")

        shutil.copy2(ROOT / "LICENSE", staged_plugin / "LICENSE")
        (staged_plugin / "INSTALL.md").write_text(INSTALL_GUIDE.format(version=version), encoding="utf-8")

        dylib_sha256 = digest(dylib_out)
        bundle_files = {
            p.relative_to(bundle_dir).as_posix(): digest(p)
            for p in sorted(bundle_dir.rglob("*")) if p.is_file()
        }
        plugin_meta = {
            "name": "BazaarPlusPlus",
            "version": version,
            "build": marker,
            "minIOS": min_ios,
            "sdkVersion": sdk_version,
            "dylib": "BazaarPlusPlus.dylib",
            "dylibInstallName": DYLIB_INSTALL_NAME,
            "dylibBytes": len(dylib_bytes),
            "dylibSha256": dylib_sha256,
            "bundle": "BPPCatalog.bundle",
            "bundleFileCount": len(bundle_files),
            "sourceRevision": source_revision,
            "coreRevision": inputs["coreRevision"],
            "bundleManifest": bundle_manifest,
        }
        (staged_plugin / "plugin.json").write_text(json.dumps(plugin_meta, indent=2), encoding="utf-8")

        staged_zip = stage / f"{plugin_name}.zip"
        with ZipFile(staged_zip, "w", ZIP_DEFLATED, compresslevel=6) as archive:
            for file_path in sorted(staged_plugin.rglob("*")):
                if file_path.is_file():
                    archive.write(file_path, file_path.relative_to(staged_plugin).as_posix())
        with ZipFile(staged_zip) as archive:
            if archive.testzip():
                raise ValueError("Plugin ZIP integrity check failed")

        if plugin_dir.exists():
            shutil.rmtree(plugin_dir)
        shutil.move(str(staged_plugin), str(plugin_dir))
        staged_zip.replace(zip_path)

    build_record = {
        **plugin_meta,
        "pluginDir": str(plugin_dir),
        "zipPath": str(zip_path),
        "zipBytes": zip_path.stat().st_size,
        "zipSha256": digest(zip_path),
    }
    build_json_path.write_text(json.dumps(build_record, indent=2), encoding="utf-8")
    return build_record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sdk", type=Path)
    parser.add_argument("llvm", type=Path)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("--min-ios", default="15.0.0")
    parser.add_argument("--sdk-version", help="Override the SDK version read from SDKSettings")
    parser.add_argument("--reuse-panel", action="store_true",
                        help="Reuse a prepared panel or released BPPCatalog.bundle if its panel sources still match")
    args = parser.parse_args()
    try:
        record = build_plugin(args.sdk, args.llvm, args.panel, args.output_dir,
                              min_ios=args.min_ios, sdk_version=args.sdk_version, reuse_panel=args.reuse_panel)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Plugin build failed: {error}\n")
    print(json.dumps(record, indent=2), flush=True)


if __name__ == "__main__":
    main()
