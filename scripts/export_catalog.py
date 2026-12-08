"""Project cached game templates and extract matching art from iOS 1.0.10."""

import hashlib
import io
import json
import re
import sqlite3
import struct
import subprocess
import sys
import warnings
from collections import Counter, defaultdict
from pathlib import Path, PurePosixPath
from zipfile import ZipFile

import UnityPy
from PIL import Image, ImageDraw, ImageFilter

APP = "Payload/TheBazaar.app/"
ADDRESSABLES = APP + "Data/Raw/aa/"
HERO_SKINS = {
    "van": "Vanessa", "pyg": "Pygmalien", "doo": "Dooley", "mak": "Mak",
    "ste": "Stelle", "jul": "Jules", "kar": "Karnok", "dra": "TheDragons",
}
TOOLTIP_ICONS = {
    "Ammo", "Burn", "Charge", "Cooldown", "CritChance", "CurrencyGem", "Damage", "Destroy", "Freeze",
    "Fusion", "Haste", "Health", "Lifesteal", "Multicast", "Poison", "Regen", "Shield", "Slowness",
}
DOCK_ART = "bazaarplusplus-mod/src/BazaarPlusPlus/Resources/DockButtons"
TOUCH_PLATES = "bazaarplusplus-mod/src/BazaarPlusPlus/Resources/HistoryPanel"


def database(path, select):
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as conn:
        yield from conn.execute(select)


def catalog_rows(cache):
    translations = dict(database(cache / "translations/zh-CN.bytes", "SELECT hash, text FROM translation"))
    templates = [json.loads(raw) for (raw,) in database(cache / "GameData.db", "SELECT Data FROM cards")]
    result = subprocess.run(
        ["node", str(Path(__file__).with_name("project_catalog.mjs"))],
        input=json.dumps({"templates": templates, "translations": translations}, ensure_ascii=False),
        capture_output=True, encoding="utf-8", check=True,
    )
    return json.loads(result.stdout)


def material_names(catalog):
    """Decode the iOS catalog's GUID keys that reference material locations."""
    by_guid = defaultdict(set)
    for match in re.finditer(rb"\x20\x00\x00\x00([0-9a-f]{32})", catalog):
        array_size, location = struct.unpack_from("<II", catalog, match.start() - 8)
        if array_size != 4 or not 8 <= location <= len(catalog) - 32:
            continue
        offset = struct.unpack_from("<I", catalog, location - 8)[0]
        if not 4 <= offset < len(catalog):
            continue
        length = struct.unpack_from("<I", catalog, offset - 4)[0]
        if not 4 <= length <= 200:
            continue
        candidate = catalog[offset:offset + length]
        if candidate.endswith(b".mat") and candidate.isascii():
            by_guid[match[1].decode()].add(candidate.decode().casefold())
    return {guid: next(iter(names)) for guid, names in by_guid.items() if len(names) == 1}


def card_asset_names(catalog):
    by_guid = defaultdict(set)
    for match in re.finditer(rb"\x20\x00\x00\x00([0-9a-f]{32})", catalog):
        start = match.end() + 4
        if start >= len(catalog):
            continue
        length = struct.unpack_from("<I", catalog, match.end())[0]
        name = catalog[start:start + length]
        if 0 < length <= 180:
            encoding = "utf-16-le" if b"\0" in name else "utf-8"
            decoded = name.decode(encoding, errors="replace").casefold()
            if decoded.endswith("_carddata.asset"):
                by_guid[match[1].decode()].add(decoded)
    return {guid: next(iter(names)) for guid, names in by_guid.items() if len(names) == 1}


def frame_opening(image):
    # Flood the transparent opening only. The opaque frame separates it from the exterior.
    opening = image.getchannel("A").point(lambda value: 0 if value < 128 else 255)
    ImageDraw.floodfill(opening, (image.width // 2, image.height // 2), 128)
    opening = opening.point(lambda value: 255 if value == 128 else 0)
    bounds = opening.getbbox()
    if not bounds or bounds[0] == 0 or bounds[1] == 0 or bounds[2] == image.width or bounds[3] == image.height:
        raise ValueError("Native card frame opening meets its outer edge")
    # Extend the fill slightly under the opaque edge so resampling does not expose a seam.
    mask = Image.new("RGBA", image.size)
    mask.putalpha(opening.filter(ImageFilter.MaxFilter(5)))
    return mask


def extract_frames(container, save):
    sizes = {"S": "Small", "M": "Medium", "L": "Large"}
    extracted = set()
    for key, pointer in container:
        frame = re.fullmatch(r"CardFrame2D_(Bronze|Silver|Gold|Diamond|Legendary)_([SML])_PV?\.prefab",
                             PurePosixPath(key).name)
        if not frame or pointer.type.name != "GameObject":
            continue
        for entry in pointer.read().m_Component:
            component = entry.component
            if component.type.name != "MonoBehaviour":
                continue
            sprite = component.read_typetree().get("m_Sprite")
            if sprite and sprite["m_FileID"] == 0:
                image = component.assetsfile.objects[sprite["m_PathID"]].read().image
                name = f"frame-{frame[1]}-{sizes[frame[2]]}"
                save(image, name)
                save(frame_opening(image), f"{name}-opening")
                extracted.add(frame.groups())
                break
    if len(extracted) != 15:
        raise ValueError(f"Expected 15 native item frames, found {len(extracted)}")


def export_shortcut(source, upstream, output):
    environment = UnityPy.Environment()
    suffixes = ("/ui_sprite_atlas_assets_all.bundle", "_btn_round.bundle")
    for name in source.namelist():
        if name.endswith(suffixes):
            environment.load_file(source.read(name), name=PurePosixPath(name).name)
    sprites = {obj.peek_name(): obj for obj in environment.objects if obj.type.name == "Sprite"}
    size = (128, 128)
    frame_raw = sprites["Btn_Rnd_Frame_TUI"].read().image.convert("RGBA")
    scale = min(size[0] / frame_raw.width, size[1] / frame_raw.height)
    frame_scaled = frame_raw.resize(
        (round(frame_raw.width * scale), round(frame_raw.height * scale)),
        Image.Resampling.LANCZOS,
    )
    frame = Image.new("RGBA", size)
    frame.alpha_composite(
        frame_scaled,
        ((size[0] - frame_scaled.width) // 2, (size[1] - frame_scaled.height) // 2),
    )
    opening = frame.getchannel("A").point(lambda value: 0 if value < 128 else 255)
    ImageDraw.floodfill(opening, (size[0] // 2, size[1] // 2), 128)
    opening = opening.point(lambda value: 255 if value == 128 else 0)
    bounds = opening.getbbox()
    if not bounds or bounds[0] == 0 or bounds[1] == 0 or bounds[2] == size[0] or bounds[3] == size[1]:
        raise ValueError("Native round button frame opening meets its outer edge")
    diameter = max(bounds[2] - bounds[0], bounds[3] - bounds[1]) + 6
    cx = (bounds[0] + bounds[2]) / 2
    cy = (bounds[1] + bounds[3]) / 2
    center = sprites["Btn_Rnd_Center_Trans_Active_TUI"].read().image.convert("RGBA").resize(
        (diameter, diameter), Image.Resampling.LANCZOS
    )
    button = Image.new("RGBA", size)
    button.alpha_composite(center, (round(cx - diameter / 2), round(cy - diameter / 2)))
    button.alpha_composite(frame)
    for shortcut, name in (("catalog", "collection-panel"), ("ten-win", "ten-win-builds")):
        icon = subprocess.check_output(["git", "-C", str(upstream), "show", f"HEAD:{DOCK_ART}/{name}-icon.png"])
        glyph = Image.open(io.BytesIO(icon)).convert("RGBA")
        glyph.thumbnail((80, 80), Image.Resampling.LANCZOS)
        composite = button.copy()
        composite.alpha_composite(glyph, (round(cx - glyph.width / 2), round(cy - glyph.height / 2)))
        composite.save(output / f"{shortcut}-shortcut.png")


def extract_art(ipa, rows, identities, output, upstream):
    art = output / "art"
    art.mkdir(exist_ok=True)
    for plate in ("control-normal.png", "control-selected.png"):
        # Read the blobs used by Android TouchPlates, including in sparse checkouts.
        (art / plate).write_bytes(subprocess.check_output(
            ["git", "-C", str(upstream), "show", f"HEAD:{TOUCH_PLATES}/{plate}"]
        ))
    by_card_id = {row["id"]: row for row in rows if not row["never"]}
    by_icon = defaultdict(list)
    for row in by_card_id.values():
        if row["type"] == "Skill":
            by_icon[PurePosixPath(row["artKey"]).stem.casefold()].append(row)

    def save(image, name, side=480):
        image.thumbnail((side, side))
        image.save(art / (name + ".webp"), "WEBP", quality=88, method=2)
        return f"art/{name}.webp"

    matched = set()
    with ZipFile(ipa) as source:
        main = source.open(APP + "Data/data.unity3d")
        with main:
            header = main.read(100)
        UnityPy.config.FALLBACK_UNITY_VERSION = re.search(rb"\d{4}\.\d+\.\d+[a-z]\d+", header)[0].decode()
        export_shortcut(source, upstream, output)
        catalog = source.read(ADDRESSABLES + "catalog.bin")
        materials = material_names(catalog)
        assets = card_asset_names(catalog)
        by_asset = defaultdict(list)
        for row in by_card_id.values():
            if row["type"] == "Item" and row["artKey"].lower() in assets:
                by_asset[assets[row["artKey"].lower()]].append(row)
        environment = UnityPy.Environment()
        bundles = {}
        icon_bundle = next(name for name in source.namelist() if PurePosixPath(name).name == "fonts_assets_all.bundle")
        icons = UnityPy.load(source.read(icon_bundle))
        found_icons = set()
        for pointer in icons.objects:
            if pointer.type.name == "Sprite" and (name := pointer.peek_name()) in TOOLTIP_ICONS:
                save(pointer.read().image, f"tooltip-{name}", 96)
                found_icons.add(name)
        if found_icons != TOOLTIP_ICONS:
            raise ValueError(f"Missing tooltip sprites: {TOOLTIP_ICONS - found_icons}")
        for name in source.namelist():
            base = PurePosixPath(name).name
            if re.fullmatch(r"(card_(?!vfx_)[\w]+|skills|cardframes|[\w]*achievements[\w]*)_assets_all\.bundle", base):
                bundles[base] = environment.load_file(source.read(name), name=base)
        missing_dependencies = Counter()
        portraits = {}
        for pointer in environment.objects:
            if pointer.type.name != "Texture2D":
                continue
            for row in by_icon.get((pointer.peek_name() or "").casefold(), []):
                if row["id"] not in matched:
                    row["art"] = save(pointer.read().image, row["id"], 256)
                    matched.add(row["id"])
        for base, bundle in bundles.items():
            container = list(bundle.container.items())
            if base.startswith("cardframes_"):
                extract_frames(container, save)
            elif base.startswith("card_"):
                local_materials = {PurePosixPath(key).name.casefold(): pointer
                                   for key, pointer in container if pointer.type.name == "Material"}
                for key, pointer in container:
                    if not key.casefold().endswith("_carddata.asset") or pointer.type.name != "MonoBehaviour":
                        continue
                    data = pointer.deref().read_typetree()
                    card_id = data.get("cardGUID", "").lower()
                    candidates = by_asset[PurePosixPath(key).name.casefold()]
                    if not candidates and card_id in by_card_id and by_card_id[card_id]["artKey"].lower() not in assets:
                        candidates = [by_card_id[card_id]]
                    unmatched = [row for row in candidates if row["id"] not in matched]
                    if not unmatched:
                        continue
                    reference = (data.get("cardMaterialReference") or {}).get("m_AssetGUID", "").lower()
                    material = local_materials.get(materials.get(reference))
                    if material is None:
                        continue
                    texture = dict(material.read().m_SavedProperties.m_TexEnvs).get("_MainTex")
                    if texture is None or not texture.m_Texture:
                        continue
                    try:
                        # Item shaders use the alpha channel as a material mask.
                        image = texture.m_Texture.read().image.convert("RGB")
                    except FileNotFoundError as error:
                        missing_dependencies[str(error).split()[1]] += 1
                        continue
                    for row in unmatched:
                        row["art"] = save(image, row["id"])
                        matched.add(row["id"])
        for code, hero in HERO_SKINS.items():
            suffix = f"skin_{code}_01_assets_all.bundle"
            pack = next((name for name in source.namelist() if name.endswith("/" + suffix)), None)
            if pack:
                skin = UnityPy.load(source.read(pack))
                for key, pointer in skin.container.items():
                    if key.lower().endswith(f"skin_{code}_01a_portrait.png") and pointer.type.name == "Texture2D":
                        portraits[hero] = save(pointer.read().image, f"hero-{hero}", 144)
                        break
        print(f"Unresolved art dependencies: {dict(missing_dependencies)}")
        for identity in identities.values():
            identity.pop("artKey", None)
        return source.read(ADDRESSABLES + "catalog.hash").decode().strip(), portraits


def main(ipa, cache, output, upstream):
    warnings.filterwarnings("ignore", category=UnityPy.config.UnityVersionFallbackWarning)
    output.mkdir(parents=True, exist_ok=True)
    projection = catalog_rows(cache)
    rows, identities = projection["cards"], projection["identities"]
    target_catalog_hash, portraits = extract_art(ipa, rows, identities, output, upstream)
    counts = Counter((row["type"], "art" in row) for row in rows if not row["never"])
    print(f"Cache rows by type and art resolution: {dict(counts)}")
    print(f"iOS addressables catalog: {target_catalog_hash}")
    def digest(path):
        with path.open("rb") as source:
            return hashlib.file_digest(source, "sha256").hexdigest()

    (output / "catalog.json").write_text(
        json.dumps({"cards": [row for row in rows if "art" in row], "identities": identities,
                    "labels": projection["labels"], "labelKeys": projection["labelKeys"],
                    "catalogHash": target_catalog_hash,
                    "portraits": portraits,
                    "gameDataSha256": digest(cache / "GameData.db"),
                    "translationSha256": digest(cache / "translations/zh-CN.bytes"),
                    "excludedWithoutArt": {kind: counts[kind, False] for kind in ("Item", "Skill")}},
                   ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )


if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:]))
