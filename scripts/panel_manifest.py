"""Record and verify the files prepared for the catalog panel."""

import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STAMP = "panel-inputs.json"
PANEL_SOURCES = (
    "src/panel", "src/CatalogCore", "src/SharedCatalog",
    "scripts/prepare_panel.ps1", "scripts/export_catalog.py",
    "scripts/project_catalog.mjs", "scripts/adapt_wasm_search.py",
)


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def panel_hashes(panel):
    return {entry.relative_to(panel).as_posix(): digest(entry)
            for entry in sorted(panel.rglob("*")) if entry.is_file() and entry != panel / STAMP}


def committed_source():
    result = subprocess.check_output(["git", "-C", str(ROOT), "status", "--porcelain",
                                      "--untracked-files=no"], text=True)
    if result.strip():
        raise ValueError("Commit tracked changes before preparing or packaging the plugin")
    return subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()


def expected_core():
    return (ROOT / "src/CatalogCore/upstream-revision.txt").read_text(encoding="utf-8").strip()


def stamp(panel, core):
    if core != expected_core():
        raise ValueError("Unexpected upstream Core revision")
    data = {"sourceRevision": committed_source(), "coreRevision": core, "files": panel_hashes(panel)}
    (panel / STAMP).write_text(json.dumps(data, indent=2), encoding="utf-8")


def verify(panel, source_revision, *, reuse=False):
    data = json.loads((panel / STAMP).read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not isinstance(data.get("files"), dict):
        raise ValueError("Invalid panel input manifest")
    files = panel_hashes(panel)
    if reuse and "build.json" not in data["files"]:
        # The plugin builder adds this after the panel has been stamped.
        files.pop("build.json", None)
    panel_revision = data.get("sourceRevision") if reuse else source_revision
    if not isinstance(panel_revision, str) or len(panel_revision) != len(source_revision) or any(
        c not in "0123456789abcdef" for c in panel_revision
    ):
        raise ValueError("Invalid panel source revision")
    if data != {"sourceRevision": panel_revision, "coreRevision": expected_core(), "files": files}:
        raise ValueError("Panel assets or build revisions changed after preparation")
    if panel_revision != source_revision:
        comparison = subprocess.run(["git", "-C", str(ROOT), "diff", "--quiet", panel_revision,
                                     source_revision, "--", *PANEL_SOURCES], check=False)
        if comparison.returncode != 0:
            raise ValueError("Cannot reuse panel resources: panel sources differ or the recorded Git revision is unavailable")
    return data


if __name__ == "__main__":
    stamp(Path(sys.argv[1]), sys.argv[2])
