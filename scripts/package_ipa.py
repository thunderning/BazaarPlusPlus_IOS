"""Build the standalone plugin and inject it into a clean stock IPA (compat wrapper)."""

import argparse
import json
import tempfile
from pathlib import Path

from build_plugin import build_plugin
from inject_ipa import inject_ipa


def package(args):
    output = args.output.resolve()
    if output.exists():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        plugin_record = build_plugin(args.sdk, args.llvm, args.panel, Path(temporary))
        record = inject_ipa(args.source, Path(plugin_record["pluginDir"]), output)
    print(json.dumps(record, indent=2), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for argument in ("source", "output", "sdk", "llvm", "panel"):
        parser.add_argument(argument, type=Path)
    package(parser.parse_args())
