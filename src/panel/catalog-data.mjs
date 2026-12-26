export const defaultEnchantmentLabels = {
  Golden: "黄金", Heavy: "沉重", Icy: "冰霜", Turbo: "加速", Shielded: "护盾", Restorative: "回复",
  Toxic: "剧毒", Fiery: "炽焰", Shiny: "闪亮", Deadly: "致命", Radiant: "辉耀", Obsidian: "黑曜",
  Mossy: "长青", Ethereal: "空灵", Mystical: "神秘", Tiny: "微型",
};

// Snapshots store EEnchantmentType names. The catalog also labels unrelated tags.
const enchantmentKeys = new Map(Object.keys(defaultEnchantmentLabels).map(key => [key.toLowerCase(), key]));

export function enchantmentLabel(value, labels) {
  const name = String(value ?? "").trim();
  if (!name || name === "None") return "";
  const key = enchantmentKeys.get(name.toLowerCase());
  return key ? labels?.[key] || defaultEnchantmentLabels[key] : name;
}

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
const modifyAttributeActions = new Set([
  "TActionCardModifyAttribute",
  "TAuraActionCardModifyAttribute",
]);
const attributeUnits = {
  DamageAmount: { en: "Damage", zh: "伤害", zhAliases: ["伤害"] },
  BurnApplyAmount: { en: "Burn", zh: "灼烧", zhAliases: ["灼烧"] },
  PoisonApplyAmount: { en: "Poison", zh: "剧毒", zhAliases: ["剧毒", "毒素"] },
  ShieldApplyAmount: { en: "Shield", zh: "护盾", zhAliases: ["护盾"] },
  HealAmount: { en: "Heal", zh: "治疗", zhAliases: ["治疗"] },
  RegenApplyAmount: { en: "Regen", zh: "生命再生", zhAliases: ["生命再生量", "生命再生"] },
  CritChance: { en: "% Crit Chance", zh: "%暴击率", zhAliases: ["%暴击率", "暴击率", "暴击"] },
  SellPrice: { en: "Value", zh: "价值", zhAliases: ["出售价值", "价值"] },
  BuyPrice: { en: "Value", zh: "价值", zhAliases: ["购买价值", "价值"] },
  AmmoMax: { en: "Ammo", zh: "弹药", zhAliases: ["最大弹药", "弹药"] },
  Multicast: { en: "Multicast", zh: "多重释放", zhAliases: ["多重释放", "多重施放"] },
  Lifesteal: { en: "Lifesteal", zh: "吸血", zhAliases: ["吸血"] },
  RageApplyAmount: { en: "Rage", zh: "怒火", zhAliases: ["怒火"] },
  TempoApplyAmount: { en: "Tempo", zh: "节奏", zhAliases: ["节奏"] },
};
const cjkPattern = /[\u2e80-\u9fff]/;
const zhSkipAfterPattern = /^[%％倍秒次件个张点根枚发瓶颗之乘]/;
const enSkipAfterWords = new Set(["times", "second", "seconds", "bonus", "xp"]);
const destroyEffects = new Set([
  "TActionCardDestroy", "TActionCardDisable", "TActionCardRepair", "TActionCardTransformDestroyed",
  "TTriggerOnCardDisabled", "TTriggerOnBeforeCardDestroyed", "TTriggerOnCardDestroyed", "TTriggerOnCardPerformedDestruction",
]);

function positiveAura(action, attribute) {
  return action?.$type === "TAuraActionCardModifyAttribute" && action.AttributeType === attribute &&
    action.Operation === "Add" && action.Value?.$type === "TFixedValue" && action.Value.Value > 0;
}

// Collect into a temporary list: one required enchantment invalidates the entire path.
function collectBaseIds(condition, ids) {
  switch (condition?.$type) {
    case "TCardConditionalHasEnchantment": return !!condition.IsNot;
    case "TCardConditionalId":
      if (!condition.IsNot && condition.Id) ids.push(condition.Id.toLowerCase());
      break;
    case "TCardConditionalAnd":
      return (condition.Conditions ?? []).every(child => collectBaseIds(child, ids));
  }
  return true;
}

function noteMulticastIds(templates) {
  const ids = new Set();
  for (const note of templates) {
    if (note.$type !== "TCardMusicNoteSocketEffect") continue;
    for (const tier of Object.values(note.Tiers ?? {})) {
      for (const key of tier?.AuraIds ?? []) {
        const aura = note.Auras?.[key];
        if (!positiveAura(aura?.Action, "Multicast")) continue;
        const path = [];
        if (!collectBaseIds(aura.Action.Target?.Conditions, path)) continue;
        if ((aura.Prerequisites ?? []).every(p => p?.$type !== "TPrerequisiteCardCount" ||
            collectBaseIds(p.Subject?.Conditions, path))) {
          for (const id of path) ids.add(id);
        }
      }
    }
  }
  return ids;
}

function mechanics(card, hidden, noteMulticast) {
  const names = new Set();
  if (noteMulticast) names.add("Multicast");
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
    if (!tier) continue;
    if (tier.Attributes?.Multicast > 1) names.add("Multicast");
    if (tier.Attributes?.DestroyImmunity > 0) names.add("Destroy");
    if (tier.Attributes?.Lifesteal > 0 && card.Type === "Item") hidden.add("Lifesteal");
    for (const [ids, section] of [["AbilityIds", "Abilities"], ["AuraIds", "Auras"]]) {
      for (const id of tier[ids] ?? []) {
        const effect = card[section]?.[id];
        if (section === "Auras" && positiveAura(effect?.Action, "DestroyImmunity")) names.add("Destroy");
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
  if (!value.ShouldRound) return Math.round(result * 100) / 100;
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
  const unit = modifyAttributeActions.has(action?.$type) ? attributeUnits[action?.AttributeType] : undefined;
  if (accessor === "mod") {
    const number = staticValue(value?.Modifier?.Value, attributes);
    return number == null ? undefined : { value: number, unit };
  }
  if (accessor === "targets" || accessor === "target") {
    const targetAttribute = actionTargetAttributes[action?.$type] ??
      (attribute?.endsWith("Amount") ? attribute.slice(0, -6) + "Targets" : "");
    const number = staticValue(action?.TargetCount, attributes) ?? attributes[targetAttribute];
    return number == null ? undefined : { value: number };
  }
  if (accessor) return undefined;
  const number = value ? staticValue(value, attributes) : attributes[attribute];
  if (number == null) return undefined;
  // Add/subtract modifies a duration in milliseconds. Factors and percentages are scalars.
  const flatDuration = attribute === "FlatCooldownReduction" && modifyAttributeActions.has(action?.$type) &&
    (action.Operation === "Add" || action.Operation === "Subtract");
  return { value: flatDuration || timeAttributes.has(attribute) ? number / 1000 : number, unit };
}

function hasExplicitUnit(text, offset, length, unit, isZh) {
  const before = text.slice(0, offset);
  const after = text.slice(offset + length).trimStart();
  if (before.lastIndexOf("[") > before.lastIndexOf("]")) return true;
  if (isZh) {
    if (zhSkipAfterPattern.test(after)) return true;
    for (const alias of unit.zhAliases) {
      if (after.startsWith(alias)) return true;
      const beforeUnit = new RegExp(`${alias}(?:永久|临时)?(?:提升|提高|增加|减少|降低|\\+)?\\s*$`);
      if (beforeUnit.test(before)) return true;
    }
    return false;
  }
  if (after.startsWith("%")) return true;
  const enWord = unit.en.replace(/^%\s*/, "").split(/\s+/)[0].toLowerCase();
  const nextWord = /^([A-Za-z]+)/.exec(after)?.[1]?.toLowerCase();
  if (nextWord && (nextWord === enWord || enSkipAfterWords.has(nextWord))) return true;
  const prevWord = /([A-Za-z]+)\s*[+-]?\s*$/.exec(before)?.[1]?.toLowerCase();
  return prevWord === enWord;
}

function formatResolved(resolved, text, offset, length, isZh) {
  const { value, unit } = resolved;
  if (!unit || hasExplicitUnit(text, offset, length, unit, isZh)) return String(value);
  if (isZh) return `${value}${unit.zh}`;
  return unit.en.startsWith("%") ? `${value}${unit.en}` : `${value} ${unit.en}`;
}

function resolveValues(text, attributes, card, enchantment, { keepUnresolved = false } = {}) {
  const isZh = cjkPattern.test(text);
  return text.replace(/\{((?:ability|aura)\.[^}]+)\}/g, (whole, expression, offset) => {
    const terms = expression.split(/\s*\?\?\s*/);
    let fallback;
    for (const term of terms) {
      if (!/^(?:ability|aura)\.([^.\s]+)(?:\.([^.\s]+))?$/.test(term)) return whole;
      const resolved = resolveReference(term, attributes, card, enchantment);
      if (resolved == null) continue;
      if (resolved.value !== 0) return formatResolved(resolved, text, offset, whole.length, isZh);
      fallback ??= resolved;
    }
    if (fallback != null) return formatResolved(fallback, text, offset, whole.length, isZh);
    return keepUnresolved ? whole : "?";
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
  const noteIds = noteMulticastIds(templates);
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
    const mechanicNames = mechanics(card, hidden, noteIds.has(id));
    const startingAttributes = card.Tiers[card.StartingTier]?.Attributes ?? {};
    const damage = startingAttributes.DamageAmount;
    const searchTooltips = [
      ...tooltips(localization, translations),
      ...tooltips(localization, {}),
    ].map(line => resolveValues(line, startingAttributes, card, undefined, { keepUnresolved: true }));
    cards.push({
      id, name, english: localization?.Title?.Text ?? "", internalName: card.InternalName ?? "",
      artKey: card.ArtKey ?? "", type: card.Type, size: card.Size, tier: card.StartingTier,
      heroes: (card.Heroes ?? []).map(hero => hero === "Hero8" ? "TheDragons" : hero),
      tags: card.Tags ?? [], hidden: [...hidden].sort(), mechanics: mechanicNames,
      never: card.SpawningEligibility === "Never",
      description: localized(localization?.Description, translations),
      badge: damage > 0 ? String(damage) : "",
      searchDetails: [localization?.Description?.Text ?? "", ...searchTooltips],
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
