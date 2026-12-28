"""Check the US App Store against the iOS compatibility ceiling."""

import argparse
import json
import re
import subprocess
import sys
from datetime import datetime
from http.client import HTTPException
from pathlib import Path
from urllib.request import urlopen

HEADER = Path(__file__).resolve().parents[1] / "src/ios/VersionCheckMath.h"
BUNDLE_ID = "com.playthebazaar.TheBazaar"
LOOKUP = f"https://itunes.apple.com/lookup?bundleId={BUNDLE_ID}&country=us"


def version_parts(version):
    # Match BPPVersionParse's four zero-padded uint32 components.
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]{1,10}(?:\.[0-9]{1,10}){1,3}", version):
        raise ValueError("expected 2-4 numeric version components")
    parts = tuple(map(int, version.split(".")))
    if max(parts) > 0xFFFFFFFF:
        raise ValueError("version component exceeds uint32")
    return parts + (0,) * (4 - len(parts))


def supported_max(header):
    matches = re.findall(r'^[ \t]*#[ \t]*define[ \t]+BPP_SUPPORTED_MAX_GAME_VERSION[ \t]+"([^"\n]+)"'
                         r'[ \t]*(?://.*)?$', header.read_text(encoding="utf-8"), re.MULTILINE)
    if len(matches) != 1:
        raise ValueError("expected one BPP_SUPPORTED_MAX_GAME_VERSION definition")
    version_parts(matches[0])
    return matches[0]


def lookup():
    with urlopen(LOOKUP, timeout=15) as response:
        data = json.load(response)
    results = data.get("results") if isinstance(data, dict) else None
    if not isinstance(results, list) or len(results) != 1 or not isinstance(results[0], dict):
        raise ValueError("expected one App Store result")
    app = results[0]
    if app.get("bundleId") != BUNDLE_ID:
        raise ValueError("unexpected App Store bundleId")
    return app.get("version"), app.get("currentVersionReleaseDate")


def gh(*args):
    try:
        return subprocess.run(["gh", "issue", *args], capture_output=True, encoding="utf-8",
                              check=True, timeout=60).stdout
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise RuntimeError(f"gh issue {args[0]} failed") from None


def list_issues(repo, *filters):
    raw = gh("list", "--repo", repo, "--state", "all", "--limit", "100",
             "--json", "number,title,state", *filters)
    try:
        issues = json.loads(raw)
    except (ValueError, RecursionError):
        raise RuntimeError("invalid gh issue list JSON") from None
    if not isinstance(issues, list):
        raise RuntimeError("invalid gh issue list results")
    for issue in issues:
        if not isinstance(issue, dict) or not isinstance(issue.get("title"), str):
            raise RuntimeError("invalid gh issue list entry")
    return [issue["title"] for issue in issues]


def track_issue(repo, version, maximum):
    title = f"[App Store] 适配游戏新版本 {version}"
    # Check recent issues directly, including those not yet indexed by search.
    issues = list_issues(repo)
    if title in issues:
        return "existing"
    if len(issues) == 100:
        issues = list_issues(repo, "--search", f'in:title "{title}"')
        if title in issues:
            return "existing"
    if len(issues) >= 100:
        raise RuntimeError("issue search incomplete, cannot rule out duplicates")
    body = f"""美区 App Store 已发布 {version}，当前支持上限为 {maximum}。

### 适配 Checklist
- [ ] 运行 `python -B scripts/check_il2cpp_compat.py <新版.ipa>` 并核对报告。
- [ ] 检查 `NativeReplay.m`、`RunMessageHooks.m`、`TooltipDock.m` 的兼容白名单。
- [ ] 真机验证通过后更新 `VersionCheckMath.h` 中的 `BPP_SUPPORTED_MAX_GAME_VERSION`。
"""
    gh("create", "--repo", repo, "--title", title, "--body", body)
    return "created"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--header", type=Path, default=HEADER)
    parser.add_argument("--store-version")
    parser.add_argument("--release-date")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--create-issue", action="store_true")
    parser.add_argument("--repo")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    if args.create_issue and not args.dry_run and not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo or ""):
        parser.error("--create-issue requires --repo owner/repo")

    try:
        maximum = supported_max(args.header)
    except (OSError, ValueError):
        print("Invalid or unreadable BPP_SUPPORTED_MAX_GAME_VERSION header", file=sys.stderr)
        return 1
    try:
        store, date = lookup() if args.store_version is None else (args.store_version, None)
        if args.release_date is not None:
            date = args.release_date
        if date is not None:
            datetime.fromisoformat(date)
        newer = version_parts(store) > version_parts(maximum)
    except (OSError, HTTPException):
        print("App Store lookup failed (network or HTTP error)", file=sys.stderr)
        return 1
    except (ValueError, TypeError, RecursionError):
        print("Invalid App Store response, bundleId, version or release date", file=sys.stderr)
        return 1

    issue = "skipped"
    if newer and args.create_issue and not args.dry_run:
        try:
            issue = track_issue(args.repo, store, maximum)
        except RuntimeError as error:
            print(error, file=sys.stderr)
            return 1
    if args.json:
        print(json.dumps({"storeVersion": store, "supportedMax": maximum, "releaseDate": date,
                          "updateAvailable": newer, "dryRun": args.dry_run, "issue": issue}))
    else:
        print(f"App Store {store}, supported max {maximum}, update available {newer}, issue {issue}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
