"""Inject a standalone BazaarPlusPlus iOS plugin package into a clean decrypted The Bazaar IPA."""

import argparse
import copy
import hashlib
import json
import plistlib
import shutil
import tempfile
from contextlib import contextmanager
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

from macho_inject import inject_load_dylib, parse_macho

DYLIB_REL_PATH = "Frameworks/BazaarPlusPlus.dylib"
DYLIB_INSTALL_NAME = "@rpath/BazaarPlusPlus.dylib"
BUNDLE_DIR_NAME = "BPPCatalog.bundle"


def file_sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


@contextmanager
def open_plugin_source(plugin_path):
    """Yield a directory containing BazaarPlusPlus.dylib and BPPCatalog.bundle."""
    plugin_path = plugin_path.resolve()
    if plugin_path.is_dir():
        if (plugin_path / "BazaarPlusPlus.dylib").is_file() and (plugin_path / BUNDLE_DIR_NAME).is_dir():
            yield plugin_path
            return
        nested = [p for p in plugin_path.iterdir()
                  if p.is_dir() and (p / "BazaarPlusPlus.dylib").is_file() and (p / BUNDLE_DIR_NAME).is_dir()]
        if len(nested) == 1:
            yield nested[0]
            return
        raise FileNotFoundError(f"未在目录中找到 BazaarPlusPlus.dylib 与 {BUNDLE_DIR_NAME}: {plugin_path}")

    if plugin_path.is_file() and plugin_path.suffix.lower() == ".zip":
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with ZipFile(plugin_path) as archive:
                archive.extractall(root)
            if (root / "BazaarPlusPlus.dylib").is_file() and (root / BUNDLE_DIR_NAME).is_dir():
                yield root
                return
            nested = [p for p in root.iterdir()
                      if p.is_dir() and (p / "BazaarPlusPlus.dylib").is_file() and (p / BUNDLE_DIR_NAME).is_dir()]
            if len(nested) == 1:
                yield nested[0]
                return
            raise FileNotFoundError(f"ZIP 插件包缺少 BazaarPlusPlus.dylib 或 {BUNDLE_DIR_NAME}: {plugin_path}")

    raise FileNotFoundError(f"不支持的插件路径: {plugin_path}")


def detect_app_prefix(namelist):
    candidates = sorted({
        entry[:entry.index("Info.plist")]
        for entry in namelist
        if entry.startswith("Payload/") and entry.endswith(".app/Info.plist") and entry.count("/") == 2
    })
    if len(candidates) != 1:
        raise ValueError(f"无法定位唯一的 Payload/*.app 目录: {candidates}")
    return candidates[0]


def inject_ipa(stock_ipa, plugin_source, output_ipa=None, allow_any_bundle_id=False):
    stock_ipa = Path(stock_ipa).resolve()
    if not stock_ipa.is_file():
        raise FileNotFoundError(stock_ipa)

    with open_plugin_source(Path(plugin_source)) as plugin_dir:
        meta_path = plugin_dir / "plugin.json"
        plugin_meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.is_file() else {}
        version = plugin_meta.get("version", "custom")
        if output_ipa is None:
            output_ipa = stock_ipa.with_name(f"{stock_ipa.stem}-BPP-v{version}.ipa")
        else:
            output_ipa = Path(output_ipa).resolve()
        if output_ipa.exists():
            raise FileExistsError(output_ipa)
        output_ipa.parent.mkdir(parents=True, exist_ok=True)

        dylib_path = plugin_dir / "BazaarPlusPlus.dylib"
        bundle_dir = plugin_dir / BUNDLE_DIR_NAME
        if not (bundle_dir / "host.html").is_file():
            raise FileNotFoundError(bundle_dir / "host.html")

        with ZipFile(stock_ipa) as stock:
            names = stock.namelist()
            app_prefix = detect_app_prefix(names)
            info = plistlib.loads(stock.read(app_prefix + "Info.plist"))
            bundle_id = info.get("CFBundleIdentifier")
            if not allow_any_bundle_id and bundle_id != "com.playthebazaar.TheBazaar":
                raise ValueError(f"不支持的 Bundle ID: {bundle_id!r}（预期 com.playthebazaar.TheBazaar）")

            unity_plist_path = app_prefix + "Frameworks/UnityFramework.framework/Info.plist"
            if unity_plist_path not in names:
                raise ValueError(f"原 IPA 缺少 {unity_plist_path}")
            unity_info = plistlib.loads(stock.read(unity_plist_path))
            if unity_info.get("NSPrincipalClass") != "UnityFramework":
                raise ValueError("UnityFramework.framework Info.plist 异常")

            for forbidden in (app_prefix + "BPPCatalog/", app_prefix + BUNDLE_DIR_NAME + "/", app_prefix + DYLIB_REL_PATH):
                if any(entry == forbidden or entry.startswith(forbidden) for entry in names):
                    raise ValueError(f"输入 IPA 已包含插件文件（{forbidden}），请提供干净的原版脱壳 IPA。")

            main_rel = app_prefix + info["CFBundleExecutable"]
            patched_main = inject_load_dylib(
                stock.read(main_rel),
                dylib_path=DYLIB_INSTALL_NAME,
                ensure_rpath="@executable_path/Frameworks",
                identifier=bundle_id or "com.playthebazaar.TheBazaar",
            )

            added_files = {app_prefix + DYLIB_REL_PATH: dylib_path}
            for item in sorted(bundle_dir.rglob("*")):
                if item.is_file():
                    rel = item.relative_to(bundle_dir).as_posix()
                    added_files[f"{app_prefix}{BUNDLE_DIR_NAME}/{rel}"] = item

            with tempfile.TemporaryDirectory(dir=output_ipa.parent) as temporary:
                stage_ipa = Path(temporary) / "injected.ipa"
                with ZipFile(stage_ipa, "w", allowZip64=True) as archive:
                    archive.comment = stock.comment
                    for original in stock.infolist():
                        entry = copy.copy(original)
                        entry._compresslevel = 1
                        if entry.filename == main_rel:
                            archive.writestr(entry, patched_main, compresslevel=1)
                        else:
                            with stock.open(original) as reader, archive.open(entry, "w") as writer:
                                shutil.copyfileobj(reader, writer, 4 * 1024 * 1024)
                    for archive_name, local_path in added_files.items():
                        archive.write(local_path, archive_name, ZIP_DEFLATED, compresslevel=1)

                with ZipFile(stage_ipa) as archive:
                    expected_names = names + list(added_files)
                    if archive.namelist() != expected_names or archive.testzip():
                        raise ValueError("输出 IPA ZIP 完整性校验失败")
                    for original in stock.infolist():
                        if original.filename == main_rel:
                            continue
                        updated = archive.getinfo(original.filename)
                        if (original.CRC, original.file_size) != (updated.CRC, updated.file_size):
                            raise ValueError(f"原版资源被意外修改: {original.filename}")
                    verified_main = archive.read(main_rel)
                    if verified_main != patched_main:
                        raise ValueError("注入后的主程序与预期不一致")
                    main_info = parse_macho(verified_main)
                    if DYLIB_INSTALL_NAME not in main_info["dylibs"] or not main_info["code_signature"]:
                        raise ValueError("注入后的主程序缺少 dylib 加载命令或代码签名")
                    for archive_name, local_path in added_files.items():
                        with archive.open(archive_name) as payload:
                            if hashlib.file_digest(payload, "sha256").hexdigest() != file_sha256(local_path):
                                raise ValueError(f"写入文件校验失败: {archive_name}")

                stage_ipa.rename(output_ipa)

            record = {
                "gameBundleId": bundle_id,
                "gameVersion": f"{info.get('CFBundleShortVersionString', '?')} ({info.get('CFBundleVersion', '?')})",
                "pluginVersion": version,
                "pluginBuild": plugin_meta.get("build"),
                "injectedDylib": app_prefix + DYLIB_REL_PATH,
                "injectedBundle": app_prefix + BUNDLE_DIR_NAME,
                "bundleFileCount": len(added_files) - 1,
                "sourceIpa": str(stock_ipa),
                "path": str(output_ipa),
                "bytes": output_ipa.stat().st_size,
                "sha256": file_sha256(output_ipa),
            }
            output_ipa.with_suffix(".build.json").write_text(json.dumps(record, indent=2), encoding="utf-8")
            return record


def resolve_default_plugin():
    here = Path(__file__).resolve().parent
    if (here / "BazaarPlusPlus.dylib").is_file() and (here / BUNDLE_DIR_NAME).is_dir():
        return here
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock_ipa", type=Path, help="干净的原版脱壳 .ipa 路径")
    parser.add_argument("plugin", nargs="?", type=Path, default=None,
                        help="插件目录或 .zip（若脚本位于插件包同目录可省略）")
    parser.add_argument("output", nargs="?", type=Path, default=None,
                        help="输出 .ipa 路径（默认输出到原 IPA 同目录）")
    parser.add_argument("--allow-any-bundle-id", action="store_true",
                        help="允许非 com.playthebazaar.TheBazaar 的 Bundle ID")
    args = parser.parse_args()

    plugin = args.plugin or resolve_default_plugin()
    if plugin is None:
        parser.error("请提供插件目录或 .zip 路径（脚本当前目录未找到 BazaarPlusPlus.dylib + BPPCatalog.bundle）")

    record = inject_ipa(args.stock_ipa, plugin, args.output, allow_any_bundle_id=args.allow_any_bundle_id)
    print(json.dumps(record, indent=2), flush=True)


if __name__ == "__main__":
    main()
