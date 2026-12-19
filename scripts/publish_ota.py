"""Build a verified iOS patch and optionally publish it to the private transfer repo."""

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import zlib
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from zipfile import ZIP_DEFLATED, BadZipFile, ZipFile, ZipInfo

from panel_manifest import STAMP, digest, panel_hashes

REPO = "thunderning/bpp-ios-private-transfer"
BUNDLE = "BPPCatalog.bundle"
DYLIB = "BazaarPlusPlus.dylib"
DATA = {"catalog.json", "ten-win-builds.json"}
TREES = ("art/", "_framework/")


class DeployError(Exception):
    """Only use public, credential-free messages."""


def encode(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, indent=2).encode()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def trees(files):
    result = {}
    for prefix in TREES:
        subset = {k: v for k, v in files.items() if k.startswith(prefix)}
        if not subset:
            raise DeployError(f"No evidence for {prefix}, use --full")
        result[prefix] = {"count": len(subset), "sha256": sha(encode(subset))}
    return result


def evidence(stamp, build=None):
    files = stamp.get("files")
    if not isinstance(files, dict) or not DATA <= files.keys() or any(
        not isinstance(h, str) or not re.fullmatch("[0-9a-f]{64}", h) for h in files.values()
    ):
        raise DeployError("Incomplete panel hashes, use --full with a verified build")
    if build is not None and (
        stamp["sourceRevision"] != build["panelSourceRevision"]
        or stamp["coreRevision"] != build["coreRevision"]
        or files["catalog.json"] != build["catalogSha256"]
        or files["ten-win-builds.json"] != build["tenWinCorpus"]["sha256"]
    ):
        raise DeployError("Panel manifest does not match build.json")
    return files


def verify_full(record, files=None):
    path = Path(record["zipPath"])
    if (path.stat().st_size != record["zipBytes"] or digest(path) != record["zipSha256"]
            or path.name != f"BazaarPlusPlus-iOS-v{record['version']}-plugin.zip"):
        raise DeployError("Full ZIP does not match build record")
    with ZipFile(path) as archive:
        if archive.testzip():
            raise DeployError("Full ZIP CRC failed")
        if files is not None:
            verify_entries(archive, files)
        build = json.loads(archive.read(f"{BUNDLE}/build.json"))
        if build != record["bundleManifest"]:
            raise DeployError("Full ZIP build metadata mismatch")
        stamped = evidence(json.loads(archive.read(f"{BUNDLE}/{STAMP}")), build)
        if files is None:
            # An old ZIP anchors a baseline even when the plugin directory was reused.
            prefix = f"{BUNDLE}/"
            entries = [n for n in archive.namelist() if n.startswith(prefix)
                       and n not in (prefix + STAMP, prefix + "build.json")]
            if (sorted(entries) != sorted(prefix + n for n in stamped)
                    or any(sha(archive.read(prefix + n)) != h for n, h in stamped.items())):
                raise DeployError("Baseline ZIP does not match panel-inputs.json")
        return stamped


def baseline(path):
    try:
        base = read(path)
        if "bundleManifest" in base:
            # A build record may point to a directory reused by a later build.
            return verify_full(base)
        if "files" in base:
            return evidence(base)
        return evidence(read(path.with_name(STAMP)), base)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, BadZipFile) as exc:
        raise DeployError("Missing baseline evidence. Supply the previous panel-inputs.json or use --full") from exc


def check_changes(old, new, include_data):
    for prefix in TREES:
        before = {k for k in old if k.startswith(prefix)}
        after = {k for k in new if k.startswith(prefix)}
        changed = sum(old[k] != new[k] for k in before & after)
        if before != after or changed or not before:
            raise DeployError(f"{prefix} baseline missing or changed "
                              f"(+{len(after-before)} ~{changed} -{len(before-after)}), use --full")
    if not include_data and any(old[k] != new[k] for k in DATA):
        raise DeployError("Catalog or ten-win data changed, use --include-data or --full")


def inspect_plugin(record):
    root = Path(record["pluginDir"])
    panel = root / BUNDLE
    build = read(panel / "build.json")
    plugin = read(root / "plugin.json")
    if (build != record["bundleManifest"] or any(record[k] != v for k, v in plugin.items())
            or any(plugin[k] != build[k] for k in ("version", "build", "sourceRevision", "coreRevision"))
            or plugin["bundleManifest"] != build or plugin["dylib"] != DYLIB or plugin["bundle"] != BUNDLE
            or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", build["version"])
            or not re.fullmatch("[0-9a-f]{40}", build["sourceRevision"])):
        raise DeployError("Invalid or mismatched plugin metadata")
    if any(p.is_symlink() for p in root.rglob("*")):
        raise DeployError("Unexpected symlink in plugin")
    files = evidence(read(panel / STAMP), build)
    actual = panel_hashes(panel)
    build_hash = actual.pop("build.json")
    if actual != files or len(actual) + 2 != plugin["bundleFileCount"]:
        raise DeployError("Panel files (including art/ and _framework/) differ from panel-inputs.json. Rebuild first")
    if digest(root / DYLIB) != plugin["dylibSha256"] or (root / DYLIB).stat().st_size != plugin["dylibBytes"]:
        raise DeployError("Wrong dylib")
    hashes = {DYLIB: plugin["dylibSha256"], "plugin.json": digest(root / "plugin.json"),
              f"{BUNDLE}/build.json": build_hash, f"{BUNDLE}/{STAMP}": digest(panel / STAMP)}
    hashes.update({f"{BUNDLE}/{k}": v for k, v in files.items()})
    return files, hashes


def verify_entries(archive, hashes):
    if sorted(archive.namelist()) != sorted(hashes):
        raise DeployError("ZIP file list mismatch")
    for name, expected in hashes.items():
        if sha(archive.read(name)) != expected:
            raise DeployError("ZIP entry SHA-256 mismatch")


def make_patch(record, files, hashes, output, include_data):
    root = Path(record["pluginDir"])
    selected = hashes.copy()
    for name in files:
        if "/" in name and not name.startswith(TREES):
            raise DeployError("Unknown subdirectory, use --full")
        if "/" in name or (name in DATA and not include_data):
            del selected[f"{BUNDLE}/{name}"]
        elif name in (DYLIB, "plugin.json", "patch.json") or "\\" in name:
            raise DeployError("Ambiguous patch name")
    build = record["bundleManifest"]
    meta = {k: build[k] for k in ("version", "build", "sourceRevision", "coreRevision", "catalogSha256")}
    manifest = encode(dict(meta, files=selected, omitted=trees(files)))
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"BazaarPlusPlus-iOS-v{build['version']}-patch.zip"
    with tempfile.TemporaryDirectory(dir=output) as tmp:
        staged = Path(tmp) / target.name
        with ZipFile(staged, "w") as archive:
            for name in sorted(selected):
                archive.writestr(ZipInfo(name), (root / name).read_bytes(), ZIP_DEFLATED, 9)
            archive.writestr(ZipInfo("patch.json"), manifest, ZIP_DEFLATED, 9)
        with ZipFile(staged) as archive:
            if archive.testzip():
                raise DeployError("Patch CRC failed")
            verify_entries(archive, {**selected, "patch.json": sha(manifest)})
        staged.replace(target)
    if target.stat().st_size >= 2_000_000:
        print("Warning: patch exceeds normal 2 MB budget", file=sys.stderr)
    print(f"{len(selected)+1} entries")
    return target


def gh(*args, payload=None, missing=False):
    result = subprocess.run(["gh", *args], input=encode(payload) if payload else b"",
                            capture_output=True, timeout=300)
    if result.returncode:
        if missing and b"(HTTP 404)" in result.stderr:
            return None
        raise DeployError("gh failed. Check login, permissions and release state")
    if args[0] == "api":
        return json.loads(result.stdout)


def api(endpoint, *, payload=None, missing=False):
    flags = ("--method", "PUT", "--input", "-") if payload else ()
    return gh("api", "--hostname", "github.com", endpoint, *flags, payload=payload, missing=missing)


def asset_url(release, repo, path, checksum):
    assets = [a for a in release["assets"] if a["name"] == path.name]
    if len(assets) != 1:
        raise DeployError("Expected one exact release asset")
    asset = assets[0]
    number = asset["id"]
    expected = f"https://api.github.com/repos/{repo}/releases/assets/{number}"
    if (type(number) is not int or number <= 0 or asset["url"] != expected
            or asset["state"] != "uploaded" or asset["size"] != path.stat().st_size
            or asset.get("digest") != f"sha256:{checksum}"):
        raise DeployError("Asset URL, state, size or SHA-256 mismatch. Existing assets are never overwritten")
    return expected


def publish(repo, tag, paths, latest):
    root = f"repos/{repo}"
    if api(root)["private"] is not True:
        raise DeployError("Refusing public repository")
    contents = f"{root}/contents/latest.json"
    previous = api(contents, missing=True)
    endpoint = f"{root}/releases/tags/{tag}"
    release = api(endpoint, missing=True)
    flags = ("--repo", f"github.com/{repo}")
    if release is None:
        gh("release", "create", tag, *flags, "--title", tag, "--notes", "BPP iOS")
        release = api(endpoint)
    for path, checksum in paths.items():
        if not any(a["name"] == path.name for a in release["assets"]):
            gh("release", "upload", tag, *flags, str(path.resolve()))
            release = api(endpoint)
        url = asset_url(release, repo, path, checksum)
        if path.name == latest["assetName"]:
            latest["assetUrl"] = url
        if path.name.endswith("-plugin.zip"):
            latest["fullAssetUrl"] = url
    latest["publishedAt"] = datetime.now(timezone.utc).isoformat()
    payload = {"message": f"Publish {tag}", "content": base64.b64encode(encode(latest)).decode()}
    if previous is not None:
        payload["sha"] = previous["sha"]
    api(contents, payload=payload)


def bark_payload(latest, name):
    query = urlencode({"name": name, "input": "text", "text": latest["assetUrl"]}, quote_via=quote)
    mode = "增量" if latest["mode"] == "patch" else "全量"
    return {"title": f"BPP iOS v{latest['version']} ({latest['shortSha']})",
            "body": f"{mode} {latest['assetBytes']/1_000_000:.1f}MB · {latest['notes']}",
            "group": "BPP-iOS", "url": "shortcuts://run-shortcut?" + query}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def notify(latest, config):
    try:
        settings = {}
        if config is None:
            try:
                config = Path.home() / ".config/bpp-deploy/bark.env"
            except RuntimeError:
                pass
        if config is not None and config.exists():
            if os.name == "posix" and config.stat().st_mode & 0o077:
                print("Bark skipped. Run chmod 600 on bark.env")
                return
            for line in config.read_text(encoding="utf-8").splitlines():
                key, _, value = line.partition("=")
                settings[key.strip()] = value.strip().strip("'\"")
        url = os.getenv("BPP_BARK_URL", settings.get("BPP_BARK_URL"))
        if not url:
            print("Bark skipped. Configure ~/.config/bpp-deploy/bark.env (chmod 600)")
            return
        name = os.getenv("BPP_SHORTCUT_NAME", settings.get("BPP_SHORTCUT_NAME")) or "更新BPP"
        parts = urlsplit(url)
        if parts.scheme != "https" or not parts.hostname or parts.username or not parts.path.strip("/"):
            raise ValueError
        request = Request(url, data=encode(bark_payload(latest, name)),
                          headers={"Content-Type": "application/json"}, method="POST")
        with build_opener(NoRedirect()).open(request, timeout=15) as response:
            if json.load(response).get("code") != 200:
                raise ValueError
    except Exception:
        print("Published, but Bark failed. Check private configuration and network", file=sys.stderr)


def run(args):
    record = read(args.build)
    files, hashes = inspect_plugin(record)
    paths = {}
    if args.full or args.upload_full:
        full = Path(record["zipPath"])
        root = Path(record["pluginDir"])
        extra = {k: digest(root / k) for k in ("INSTALL.md", "LICENSE")}
        verify_full(record, {**hashes, **extra})
        paths[full] = record["zipSha256"]
    if args.full:
        primary = full
    else:
        if args.base_manifest:
            check_changes(baseline(args.base_manifest), files, args.include_data)
        elif not args.dry_run:
            raise DeployError("Patch publication requires --base-manifest or use --full")
        else:
            print("Warning: no baseline, compatibility unverified", file=sys.stderr)
        primary = make_patch(record, files, hashes, args.output, args.include_data)
        paths[primary] = digest(primary)
    short = record["sourceRevision"][:9]
    tag = f"v{record['version']}-{short}"
    latest = dict(version=record["version"], build=record["build"], shortSha=short,
                  mode="full" if args.full else "patch", notes=args.notes,
                  assetName=primary.name, assetBytes=primary.stat().st_size, assetSha256=paths[primary])
    print(f"{tag} {primary} {latest['assetBytes']} bytes SHA-256 {paths[primary]}")
    if args.dry_run:
        return
    publish(args.repo, tag, paths, latest)
    print("Published latest.json")
    if not args.no_bark:
        notify(latest, args.bark_env)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path, help="build_plugin.py *.build.json")
    parser.add_argument("--output", type=Path, default=Path("out/ota"))
    parser.add_argument("--base-manifest", type=Path)
    parser.add_argument("--include-data", action="store_true")
    parser.add_argument("--upload-full", action="store_true", help="also attach the verified plugin ZIP")
    parser.add_argument("--full", action="store_true", help="publish only the complete plugin ZIP")
    parser.add_argument("--repo", choices=[REPO], default=REPO)
    parser.add_argument("--notes", default="")
    parser.add_argument("--dry-run", action="store_true", help="local verification only")
    parser.add_argument("--no-bark", action="store_true")
    parser.add_argument("--bark-env", type=Path, default=None,
                        help="Bark config (default: ~/.config/bpp-deploy/bark.env)")
    args = parser.parse_args(argv)
    try:
        run(args)
    except DeployError as exc:
        print(exc, file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, AttributeError, KeyError, BadZipFile, zlib.error,
            subprocess.SubprocessError):
        print("OTA failed. Check build files, manifests and gh response", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
