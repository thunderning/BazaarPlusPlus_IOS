"""Bind Core's single NFKC call to the browser Unicode implementation."""

import sys
from pathlib import Path

source, destination = map(Path, sys.argv[1:])
original = source.read_text(encoding="utf-8-sig")
call = "value!.Normalize(NormalizationForm.FormKC)"
if original.count(call) != 1:
    raise ValueError("The pinned Core search normalization call has changed.")
adapted = original.replace(call, "CatalogUnicode.Normalize(value!)")
destination.parent.mkdir(parents=True, exist_ok=True)
if not destination.exists() or destination.read_text(encoding="utf-8") != adapted:
    destination.write_text(adapted, encoding="utf-8")
