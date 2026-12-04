"""Project cached game templates and extract matching art from iOS 1.0.10."""

import hashlib
import json
import re
import sqlite3
import struct
import sys
import warnings
from collections import Counter, defaultdict
from pathlib import Path, PurePosixPath
from zipfile import ZipFile

import UnityPy
from PIL import Image, ImageDraw

APP = "Payload/TheBazaar.app/"
ADDRESSABLES = APP + "Data/Raw/aa/"
TIERS = ("Bronze", "Silver", "Gold", "Diamond", "Legendary")
HEROES = {"Hero8": "TheDragons"}
HERO_SKINS = {
    "van": "Vanessa", "pyg": "Pygmalien", "doo": "Dooley", "mak": "Mak",
    "ste": "Stelle", "jul": "Jules", "kar": "Karnok", "dra": "TheDragons",
}
TIME = {"FreezeAmount", "HasteAmount", "SlowAmount", "ChargeAmount", "CooldownMax"}
ACTION_ATTRIBUTES = {
    "TActionPlayerDamage": "DamageAmount",
    "TActionPlayerHeal": "HealAmount",
    "TActionPlayerShieldApply": "ShieldApplyAmount",
    "TActionPlayerPoisonApply": "PoisonApplyAmount",
    "TActionPlayerBurnApply": "BurnApplyAmount",
    "TActionPlayerRegenApply": "RegenApplyAmount",
    "TActionPlayerTempoApply": "TempoApplyAmount",
    **{f"TActionCard{name}": f"{name}Amount" for name in ("Freeze", "Charge", "Haste", "Slow")},
}


def database(path, select):
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as conn:
        yield from conn.execute(select)


def localized(text, translations):
    text = text or {}
    original = text.get("Text") or ""
    return translations.get(text.get("Key")) or original


def effect_texts(localization, translations):
    return [localized(entry["Content"], translations) for entry in localization.get("Tooltips") or []]


def mechanics(card, hidden):
    names = set()

    def inspect(effect, children):
        kind = effect.get("$type")
        if effect.get("AttributeType") == "Multicast" and kind in (
            "TActionCardModifyAttribute", "TAuraActionCardModifyAttribute"
        ):
            names.add("Multicast")
        if kind in (
            "TActionCardDestroy", "TActionCardRepair", "TActionCardTransformDestroyed",
            "TTriggerOnBeforeCardDestroyed", "TTriggerOnCardDestroyed", "TTriggerOnCardPerformedDestruction",
        ):
            names.add("Destroy")
        for child in effect.get(children) or []:
            inspect(child, children)

    for tier in card["Tiers"].values():
        attributes = tier.get("Attributes") or {}
        if attributes.get("Multicast", 0) > 1:
            names.add("Multicast")
        if attributes.get("DestroyImmunity", 0) > 0:
            names.add("Destroy")
        if attributes.get("Lifesteal", 0) > 0 and card["Type"] == "Item":
            hidden.add("Lifesteal")
        for ids, section in (("AbilityIds", "Abilities"), ("AuraIds", "Auras")):
            for effect_id in tier.get(ids) or []:
                effect = (card.get(section) or {}).get(effect_id) or {}
                inspect(effect.get("Action") or {}, "Actions")
                inspect(effect.get("Trigger") or {}, "Triggers")
    return sorted(names)


def static_value(value, attributes):
    if value.get("$type") == "TFixedValue":
        return value.get("Value")
    if (value.get("$type") not in ("TReferenceValueCardAttribute", "TReferenceValueCardAttributeUnscaled")
            or (value.get("Target") or {}).get("$type") != "TTargetCardSelf"):
        return None
    number = attributes.get(value.get("AttributeType"))
    if number is None:
        return None
    modifier = value.get("Modifier") or {}
    if not modifier:
        return number
    scalar = static_value(modifier.get("Value") or {}, attributes)
    mode = modifier.get("ModifyMode")
    if scalar is None or mode not in ("Add", "Multiply"):
        return None
    result = number + scalar if mode == "Add" else number * scalar
    return round(result) if value.get("ShouldRound") else result


def resolve_values(text, attributes, card, enchantment):
    def substitute(match):
        section = {"ability": "Abilities", "aura": "Auras"}[match[1]]
        effect_id, _, accessor = match[2].partition(".")
        effect = (enchantment.get(section) or {}).get(effect_id) or (card.get(section) or {}).get(effect_id) or {}
        action = effect.get("Action") or {}
        value = action.get("Value") or action.get("ReferenceValue") or {}
        attribute = ACTION_ATTRIBUTES.get(action.get("$type")) or action.get("AttributeType")
        if accessor == "mod":
            number = static_value((value.get("Modifier") or {}).get("Value") or {}, attributes)
            attribute = None
        elif accessor == "targets":
            number = static_value(action.get("TargetCount") or {}, attributes)
            if number is None and attribute and attribute.endswith("Amount"):
                number = attributes.get(attribute.removesuffix("Amount") + "Targets")
            attribute = None
        elif accessor:
            number = None
        elif value:
            number = static_value(value, attributes)
        else:
            number = attributes.get(attribute)
        if number is None:
            return "?"
        return f"{number / 1000 if attribute in TIME else number:g}"

    return re.sub(r"\{(ability|aura)\.([^}]+)\}", substitute, text)


def preview(card, localization, translations, enchantment=None):
    effects = effect_texts(localization, translations)
    if not effects and not enchantment:
        description = localized(localization.get("Description"), translations)
        effects = [description] if description else []
    attributes = {}
    output = []
    for tier in TIERS:
        if tier not in card["Tiers"]:
            continue
        data = card["Tiers"][tier]
        attributes.update(data.get("Attributes") or {})
        values = attributes | ((enchantment or {}).get("Attributes") or {})
        indices = data.get("TooltipIds")
        if enchantment is not None or indices is None or not localization.get("Tooltips"):
            indices = range(len(effects))
        output.append({
            "tier": tier, "cooldown": values.get("CooldownMax"), "ammo": values.get("AmmoMax"),
            "effects": {str(i): resolve_values(effects[i], values, card, enchantment or {})
                        for i in indices if 0 <= i < len(effects)},
        })
    return output


def catalog_rows(cache):
    translations = dict(database(cache / "translations/zh-CN.bytes", "SELECT hash, text FROM translation"))
    rows = []
    identities = {}
    for (raw,) in database(cache / "GameData.db", "SELECT Data FROM cards"):
        card = json.loads(raw)
        localization = card.get("Localization") or {}
        title = localization.get("Title") or {}
        name = localized(title, translations) or card.get("InternalName") or ""
        if card.get("$type") not in ("TCardItem", "TCardSkill"):
            if card.get("ArtKey") and name:
                identities[card["Id"].lower()] = {"name": name, "artKey": card["ArtKey"]}
            continue
        if not card.get("Tiers"):
            continue
        description = localization.get("Description") or {}
        hidden = set(card.get("HiddenTags") or [])
        if card.get("Quests"):
            hidden.add("Quest")
        mechanics_names = mechanics(card, hidden)
        enchantments = card.get("Enchantments") or {}
        rows.append({
            "id": card["Id"].lower(), "name": name, "english": title.get("Text") or "",
            "internalName": card.get("InternalName") or "", "artKey": card.get("ArtKey") or "",
            "type": card["Type"], "size": card["Size"], "tier": card["StartingTier"],
            "heroes": [HEROES.get(hero, hero) for hero in card.get("Heroes") or []],
            "tags": card.get("Tags") or [], "hidden": sorted(hidden), "mechanics": mechanics_names,
            "never": card.get("SpawningEligibility") == "Never",
            "description": localized(description, translations),
            "badge": next((str(value) for key, value in
                           (card["Tiers"].get(card["StartingTier"], {}).get("Attributes") or {}).items()
                           if key == "DamageAmount" and value > 0), ""),
            "searchDetails": [description.get("Text") or ""] + effect_texts(localization, translations)
                             + effect_texts(localization, {}),
            "preview": preview(card, localization, translations),
            "enchantments": {
                key: {
                    "tags": enchantment.get("Tags") or [],
                    "hidden": enchantment.get("HiddenTags") or [],
                    "preview": preview(card, enchantment.get("Localization") or {}, translations, enchantment),
                }
                for key, enchantment in enchantments.items()
            },
        })
    labels = {}
    for tag in {tag for row in rows for tag in row["tags"] + row["hidden"]}:
        value = translations.get(hashlib.md5(tag.encode()).hexdigest())
        if value and "<" not in value:
            labels[tag] = value
    return rows, identities, labels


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


def extract_art(ipa, rows, identities, output):
    art = output / "art"
    art.mkdir(exist_ok=True)
    by_card_id = {row["id"]: row for row in rows if not row["never"]}
    by_icon = defaultdict(list)
    for row in by_card_id.values():
        if row["type"] == "Skill":
            by_icon[PurePosixPath(row["artKey"]).stem.casefold()].append(row)

    def save(image, name, side=480):
        image.thumbnail((side, side))
        image.save(art / (name + ".webp"), "WEBP", quality=88, method=2)
        return f"art/{name}.webp"

    def frame_art(image):
        # The first UV island in the small-card atlas is the front-facing 2D frame.
        image = image.crop((0, 0, image.width // 2, image.height)).convert("RGBA")
        alpha = Image.new("L", image.size)
        draw = ImageDraw.Draw(alpha)

        def points(vertices):
            return [(round(x * image.width), round(y * image.height)) for x, y in vertices]

        draw.polygon(points(((0.02, .043), (.09, .006), (.89, .006), (.98, .042),
                             (.98, .948), (.9, .99), (.09, .99), (.02, .948))), fill=255)
        draw.polygon(points(((.058, .086), (.12, .056), (.86, .056), (.935, .086),
                             (.935, .893), (.87, .921), (.12, .921), (.058, .893))), fill=0)
        image.putalpha(alpha)
        return image

    matched = set()
    with ZipFile(ipa) as source:
        main = source.open(APP + "Data/data.unity3d")
        with main:
            header = main.read(100)
        UnityPy.config.FALLBACK_UNITY_VERSION = re.search(rb"\d{4}\.\d+\.\d+[a-z]\d+", header)[0].decode()
        catalog = source.read(ADDRESSABLES + "catalog.bin")
        materials = material_names(catalog)
        assets = card_asset_names(catalog)
        by_asset = defaultdict(list)
        for row in by_card_id.values():
            if row["type"] == "Item" and row["artKey"].lower() in assets:
                by_asset[assets[row["artKey"].lower()]].append(row)
        environment = UnityPy.Environment()
        bundles = {}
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
                for key, pointer in container:
                    frame = re.fullmatch(r"Card_Frame_(Bronze|Silver|Gold|Diamond|Legendary)_S\.png",
                                         PurePosixPath(key).name)
                    if frame and pointer.type.name in ("Texture2D", "Sprite"):
                        save(frame_art(pointer.read().image), "frame-" + frame[1])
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


def main(ipa, cache, output):
    warnings.filterwarnings("ignore", category=UnityPy.config.UnityVersionFallbackWarning)
    output.mkdir(parents=True, exist_ok=True)
    rows, identities, labels = catalog_rows(cache)
    target_catalog_hash, portraits = extract_art(ipa, rows, identities, output)
    counts = Counter((row["type"], "art" in row) for row in rows if not row["never"])
    print(f"Cache rows by type and art resolution: {dict(counts)}")
    print(f"iOS addressables catalog: {target_catalog_hash}")
    def digest(path):
        with path.open("rb") as source:
            return hashlib.file_digest(source, "sha256").hexdigest()

    (output / "catalog.json").write_text(
        json.dumps({"cards": [row for row in rows if "art" in row], "identities": identities,
                    "labels": labels, "catalogHash": target_catalog_hash,
                    "portraits": portraits,
                    "gameDataSha256": digest(cache / "GameData.db"),
                    "translationSha256": digest(cache / "translations/zh-CN.bytes"),
                    "excludedWithoutArt": {kind: counts[kind, False] for kind in ("Item", "Skill")}},
                   ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )


if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:]))
