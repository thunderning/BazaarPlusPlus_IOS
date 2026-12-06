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
  ...Object.fromEntries(["Freeze", "Charge", "Haste", "Slow"].map(name => [`TActionCard${name}`, `${name}Amount`])),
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

function resolveValues(text, attributes, card, enchantment) {
  return text.replace(/\{(ability|aura)\.([^}]+)\}/g, (_, kind, token) => {
    const section = kind === "ability" ? "Abilities" : "Auras";
    const dot = token.indexOf(".");
    const id = dot < 0 ? token : token.slice(0, dot);
    const accessor = dot < 0 ? "" : token.slice(dot + 1);
    const action = (enchantment?.[section]?.[id] ?? card[section]?.[id])?.Action;
    const value = action?.Value ?? action?.ReferenceValue;
    const attribute = actionAttributes[action?.$type] ?? action?.AttributeType;
    if (accessor === "mod") return staticValue(value?.Modifier?.Value, attributes) ?? "?";
    if (accessor === "targets") {
      const targetAttribute = attribute?.endsWith("Amount") ? attribute.slice(0, -6) + "Targets" : "";
      return staticValue(action?.TargetCount, attributes) ?? attributes[targetAttribute] ?? "?";
    }
    if (accessor) return "?";
    const number = value ? staticValue(value, attributes) : attributes[attribute];
    if (number == null) return "?";
    return timeAttributes.has(attribute) ? number / 1000 : number;
  });
}

const localized = (text, translations) => translations[text?.Key] || text?.Text || "";
const tooltips = (localization, translations) =>
  (localization?.Tooltips ?? []).map(entry => localized(entry?.Content, translations));

function preview(card, localization, translations, enchantment) {
  let lines = tooltips(localization, translations);
  const description = localized(localization?.Description, translations);
  if (!lines.length && !enchantment && description) lines = [description];
  const attributes = {};
  return tiers.filter(tier => card.Tiers[tier]).map(tier => {
    const data = card.Tiers[tier];
    Object.assign(attributes, data.Attributes);
    const values = { ...attributes, ...enchantment?.Attributes };
    const indices = !enchantment && localization?.Tooltips?.length && data.TooltipIds
      ? data.TooltipIds : lines.keys();
    const effects = {};
    for (const index of indices) {
      if (typeof lines[index] === "string") effects[index] = resolveValues(lines[index], values, card, enchantment);
    }
    return { tier, cooldown: values.CooldownMax, ammo: values.AmmoMax, effects };
  });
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

export function liveCatalog(seed, snapshot, revision) {
  const { cards, identities } = projectTemplates(snapshot.templates, snapshot.translations);
  if (!cards.some(card => !card.never && card.artKey)) throw new Error("游戏缓存没有可用卡牌");
  const labels = { ...seed.labels };
  for (const [name, key] of Object.entries(seed.labelKeys ?? {})) {
    const translation = snapshot.translations[key];
    if (translation && !translation.includes("<")) labels[name] = translation;
  }
  const art = new Map(seed.cards.filter(card => card.art).map(card => [card.artKey.toLowerCase(), card.art]));
  for (const card of cards) {
    card.art = art.get(card.artKey.toLowerCase());
    card.currentArt = `current-art/${encodeURIComponent(revision)}/${encodeURIComponent(card.id)}`;
  }
  return { cards, identities, labels, portraits: seed.portraits };
}
