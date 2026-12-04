"""Record and verify the files prepared for the catalog panel."""

import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STAMP = "panel-inputs.json"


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
        raise ValueError("Commit tracked catalog changes before preparing a test IPA")
    return subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()


def expected_core():
    return (ROOT / "src/CatalogCore/upstream-revision.txt").read_text(encoding="utf-8").strip()


def stamp(panel, core):
    if core != expected_core():
        raise ValueError("Unexpected upstream Core revision")
    data = {"sourceRevision": committed_source(), "coreRevision": core, "files": panel_hashes(panel)}
    (panel / STAMP).write_text(json.dumps(data, indent=2), encoding="utf-8")


def verify(panel):
    data = json.loads((panel / STAMP).read_text(encoding="utf-8"))
    if data != {"sourceRevision": committed_source(), "coreRevision": expected_core(),
                "files": panel_hashes(panel)}:
        raise ValueError("Panel assets or build revisions changed after preparation")
    return data


if __name__ == "__main__":
    stamp(Path(sys.argv[1]), sys.argv[2])
