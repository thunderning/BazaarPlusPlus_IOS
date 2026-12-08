const tiers = ["Bronze", "Silver", "Gold", "Diamond", "Legendary"];
const timeAttributes = new Set(["FreezeAmount", "HasteAmount", "SlowAmount", "ChargeAmount", "CooldownMax"]);
const actionAttributes = {
  TActionPlayerDamage: "DamageAmount",
  TActionPlayerHeal: "HealAmount",
  TActionPlayerShieldApply: "ShieldApplyAmount",
  TActionPlayerPoisonApply: "PoisonApplyAmount",
  TActionPlayerBurnApply: "BurnApplyAmount",
  TActionPlayerRegenApply: "RegenApplyAmount",
  TActionPlayerTempoApply: "TempoApplyAmount",
  TActionPlayerRageApply: "RageApplyAmount",
  ...Object.fromEntries(["Freeze", "Charge", "Haste", "Slow", "Reload"].map(name => [`TActionCard${name}`, `${name}Amount`])),
};
const actionTargetAttributes = {
  TActionCardFlyingStart: "FlyingTargets",
  TActionCardFlyingStop: "FlyingTargets",
  TActionCardDisable: "DisableTargets",
  TActionCardUpgrade: "UpgradeTargets",
};
const destroyEffects = new Set([
  "TActionCardDestroy", "TActionCardRepair", "TActionCardTransformDestroyed",
  "TTriggerOnBeforeCardDestroyed", "TTriggerOnCardDestroyed", "TTriggerOnCardPerformedDestruction",
]);

function mechanics(card, hidden) {
  const names = new Set();
  function visit(effect, children) {
    const kind = effect?.$type;
    if (effect?.AttributeType === "Multicast" &&
        (kind === "TActionCardModifyAttribute" || kind === "TAuraActionCardModifyAttribute")) {
      names.add("Multicast");
    }
    if (destroyEffects.has(kind)) names.add("Destroy");
    for (const child of effect?.[children] ?? []) visit(child, children);
  }
  for (const tier of Object.values(card.Tiers)) {
    if (tier.Attributes?.Multicast > 1) names.add("Multicast");
    if (tier.Attributes?.DestroyImmunity > 0) names.add("Destroy");
    if (tier.Attributes?.Lifesteal > 0 && card.Type === "Item") hidden.add("Lifesteal");
    for (const [ids, section] of [["AbilityIds", "Abilities"], ["AuraIds", "Auras"]]) {
      for (const id of tier[ids] ?? []) {
        const effect = card[section]?.[id];
        visit(effect?.Action, "Actions");
        visit(effect?.Trigger, "Triggers");
      }
    }
  }
  return [...names].sort();
}

function staticValue(value, attributes) {
  if (value?.$type === "TFixedValue") return value.Value;
  if ((value?.$type !== "TReferenceValueCardAttribute" && value?.$type !== "TReferenceValueCardAttributeUnscaled") ||
      value.Target?.$type !== "TTargetCardSelf") return undefined;
  const number = attributes[value.AttributeType];
  if (number == null || !value.Modifier) return number;
  const { ModifyMode: mode, Value: modifier } = value.Modifier;
  const scalar = staticValue(modifier, attributes);
  if (scalar == null || (mode !== "Add" && mode !== "Multiply")) return undefined;
  const result = mode === "Add" ? number + scalar : number * scalar;
  if (!value.ShouldRound) return result;
  const floor = Math.floor(result);
  return result - floor === 0.5 && floor % 2 === 0 ? floor : Math.round(result);
}

function resolveReference(reference, attributes, card, enchantment) {
  const match = /^(ability|aura)\.([^.\s]+)(?:\.([^.\s]+))?$/.exec(reference);
  if (!match) return undefined;
  const [, kind, id, accessor = ""] = match;
  const section = kind === "ability" ? "Abilities" : "Auras";
  const action = (enchantment?.[section]?.[id] ?? card[section]?.[id])?.Action;
  const value = action?.Value ?? action?.ReferenceValue ?? action?.SpawnContext?.Limit;
  const attribute = actionAttributes[action?.$type] ?? action?.AttributeType;
  if (accessor === "mod") return staticValue(value?.Modifier?.Value, attributes);
  if (accessor === "targets" || accessor === "target") {
    const targetAttribute = actionTargetAttributes[action?.$type] ??
      (attribute?.endsWith("Amount") ? attribute.slice(0, -6) + "Targets" : "");
    return staticValue(action?.TargetCount, attributes) ?? attributes[targetAttribute];
  }
  if (accessor) return undefined;
  const number = value ? staticValue(value, attributes) : attributes[attribute];
  if (number == null) return undefined;
  return timeAttributes.has(attribute) ? number / 1000 : number;
}

function resolveValues(text, attributes, card, enchantment) {
  return text.replace(/\{((?:ability|aura)\.[^}]+)\}/g, (whole, expression) => {
    const terms = expression.split(/\s*\?\?\s*/);
    let fallback;
    for (const term of terms) {
      if (!/^(?:ability|aura)\.([^.\s]+)(?:\.([^.\s]+))?$/.test(term)) return whole;
      const resolved = resolveReference(term, attributes, card, enchantment);
      if (resolved == null) continue;
      if (resolved !== 0) return resolved;
      fallback ??= resolved;
    }
    return fallback ?? "?";
  });
}

const localized = (text, translations) => translations[text?.Key] || text?.Text || "";
const tooltips = (localization, translations) =>
  (localization?.Tooltips ?? []).map(entry => localized(entry?.Content, translations));

function sameEffects(a, b) {
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const key of keysA) {
    if (a[key] !== b[key]) return false;
  }
  return true;
}

function preview(card, localization, translations, enchantment) {
  let lines = tooltips(localization, translations);
  const description = localized(localization?.Description, translations);
  if (!lines.length && !enchantment && description) lines = [description];
  const attributes = {};
  const result = tiers.filter(tier => card.Tiers[tier]).map(tier => {
    const data = card.Tiers[tier];
    Object.assign(attributes, data.Attributes);
    const values = { ...attributes, ...enchantment?.Attributes };
    const indices = !enchantment && localization?.Tooltips?.length && data.TooltipIds
      ? data.TooltipIds : lines.keys();
    const effects = {};
    for (const index of indices) {
      if (typeof lines[index] === "string") effects[index] = resolveValues(lines[index], values, card, enchantment);
    }
    return enchantment
      ? { tier, effects }
      : { tier, cooldown: values.CooldownMax, ammo: values.AmmoMax, effects };
  });
  if (enchantment && result.length > 1) {
    const firstEffects = result[0].effects;
    if (result.every(entry => sameEffects(entry.effects, firstEffects))) {
      return [result[0]];
    }
  }
  return result;
}

export function extractSeedMeta(seed) {
  if (seed?.artByKey instanceof Map) return seed;
  const artByKey = new Map();
  for (const card of seed?.cards ?? []) {
    if (card.art && card.artKey) artByKey.set(card.artKey.toLowerCase(), card.art);
  }
  return {
    labels: seed?.labels ?? {},
    labelKeys: seed?.labelKeys ?? {},
    portraits: seed?.portraits ?? {},
    artByKey,
  };
}

export function stripCoreOnlyFields(card) {
  const enchantments = {};
  for (const [key, value] of Object.entries(card.enchantments ?? {})) {
    enchantments[key] = { preview: value.preview };
  }
  return {
    id: card.id,
    name: card.name,
    artKey: card.artKey,
    type: card.type,
    size: card.size,
    tier: card.tier,
    tags: card.tags,
    badge: card.badge,
    art: card.art,
    currentArt: card.currentArt,
    preview: card.preview,
    enchantments,
  };
}

export function projectTemplates(templates, translations) {
  const cards = [];
  const identities = {};
  for (const card of templates) {
    const id = card.Id.toLowerCase();
    const localization = card.Localization;
    const name = localized(localization?.Title, translations) || card.InternalName || "";
    if (card.$type !== "TCardItem" && card.$type !== "TCardSkill") {
      if (card.ArtKey && name) identities[id] = { name, artKey: card.ArtKey };
      continue;
    }
    if (!card.Tiers || !Object.keys(card.Tiers).length) continue;
    const hidden = new Set(card.HiddenTags ?? []);
    if (Object.keys(card.Quests ?? {}).length) hidden.add("Quest");
    const mechanicNames = mechanics(card, hidden);
    const damage = card.Tiers[card.StartingTier]?.Attributes?.DamageAmount;
    cards.push({
      id, name, english: localization?.Title?.Text ?? "", internalName: card.InternalName ?? "",
      artKey: card.ArtKey ?? "", type: card.Type, size: card.Size, tier: card.StartingTier,
      heroes: (card.Heroes ?? []).map(hero => hero === "Hero8" ? "TheDragons" : hero),
      tags: card.Tags ?? [], hidden: [...hidden].sort(), mechanics: mechanicNames,
      never: card.SpawningEligibility === "Never",
      description: localized(localization?.Description, translations),
      badge: damage > 0 ? String(damage) : "",
      searchDetails: [localization?.Description?.Text ?? "", ...tooltips(localization, translations),
        ...tooltips(localization, {})],
      preview: preview(card, localization, translations),
      enchantments: Object.fromEntries(Object.entries(card.Enchantments ?? {}).map(([key, enchantment]) => [
        key, { tags: enchantment.Tags ?? [], hidden: enchantment.HiddenTags ?? [],
          preview: preview(card, enchantment.Localization, translations, enchantment) },
      ])),
    });
  }
  return { cards, identities };
}

export function readCurrentCatalog(revision) {
  const headers = revision ? { "X-Catalog-Revision": revision } : {};
  return fetch("./current-catalog.json", { headers, cache: "no-store" });
}

export function catalogRevision(response) {
  return response.headers.get("ETag")?.replace(/^"|"$/g, "");
}

function resolveLabels(meta, translations) {
  const labels = { ...meta.labels };
  for (const [name, key] of Object.entries(meta.labelKeys)) {
    const translation = translations[key];
    if (translation && !translation.includes("<")) labels[name] = translation;
  }
  return labels;
}

export function liveCatalog(seedOrMeta, snapshot, revision) {
  const { cards, identities } = projectTemplates(snapshot.templates, snapshot.translations);
  if (!cards.some(card => !card.never && card.artKey)) throw new Error("游戏缓存没有可用卡牌");
  const meta = extractSeedMeta(seedOrMeta);
  const encodedRevision = encodeURIComponent(revision);
  for (const card of cards) {
    card.art = meta.artByKey.get(card.artKey.toLowerCase());
    card.currentArt = `current-art/${encodedRevision}/${encodeURIComponent(card.id)}`;
  }
  return { cards, identities, labels: resolveLabels(meta, snapshot.translations), portraits: meta.portraits };
}

export function projectTenWinCatalog(seedOrMeta, snapshot, revision) {
  const meta = extractSeedMeta(seedOrMeta);
  const translations = snapshot.translations ?? {};
  const cards = [];
  const identities = {};
  let hasEligibleArt = false;
  const encodedRevision = encodeURIComponent(revision);
  for (const card of snapshot.templates ?? []) {
    const id = card.Id.toLowerCase();
    const localization = card.Localization;
    const name = localized(localization?.Title, translations) || card.InternalName || "";
    if (card.$type !== "TCardItem" && card.$type !== "TCardSkill") {
      if (card.ArtKey && name) identities[id] = { name };
      continue;
    }
    if (!card.Tiers || !Object.keys(card.Tiers).length) continue;
    const artKey = card.ArtKey ?? "";
    if (card.SpawningEligibility !== "Never" && artKey) hasEligibleArt = true;
    cards.push({
      id,
      name,
      type: card.Type,
      size: card.Size,
      tier: card.StartingTier,
      art: meta.artByKey.get(artKey.toLowerCase()),
      currentArt: `current-art/${encodedRevision}/${encodeURIComponent(id)}`,
    });
  }
  if (!hasEligibleArt) throw new Error("游戏缓存没有可用卡牌");
  return { cards, identities, labels: resolveLabels(meta, translations) };
}
