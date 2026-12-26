import { cardArt, createArtCache } from "./card-art.mjs";
import {
  catalogRevision,
  defaultEnchantmentLabels,
  extractSeedMeta,
  liveCatalog,
  readCurrentCatalog,
  stripCoreOnlyFields,
} from "./catalog-data.mjs";

const defaultLabels = {
  All: "全部英雄", Common: "通用", Vanessa: "瓦内莎", Pygmalien: "皮格马利恩", Dooley: "杜利",
  Mak: "麦克", Stelle: "斯黛尔", Jules: "朱尔斯", Karnok: "卡诺克", TheDragons: "双龙",
  Small: "小型", Medium: "中型", Large: "大型", Bronze: "青铜", Silver: "白银", Gold: "黄金",
  Diamond: "钻石", Legendary: "传说", Multicast: "多重施放", Destroy: "摧毁",
  Quest: "任务", QuestReference: "任务相关", FlyingReference: "飞行相关", HasteReference: "加速相关",
  CooldownReference: "冷却相关", SlowReference: "减速相关", FreezeReference: "冻结相关",
  DamageReference: "伤害相关", ShieldReference: "护盾相关", HealReference: "治疗相关",
  HealthReference: "生命值相关", BurnReference: "灼烧相关", PoisonReference: "剧毒相关",
  RegenReference: "生命再生相关", CritReference: "暴击相关", AmmoReference: "弹药相关",
  RageReference: "怒火相关", TempoReference: "节奏相关", EconomyReference: "经济相关", PotionReference: "药水相关",
  ...defaultEnchantmentLabels,
};

export function catalogLabels(overrides) {
  const labels = { ...defaultLabels };
  for (const [key, value] of Object.entries(overrides ?? {})) {
    if (value && value !== key) labels[key] = value;
  }
  return labels;
}

const heroGlyph = {
  All: "✥", Common: "✧", Vanessa: "⚓", Pygmalien: "◈", Dooley: "⚙", Mak: "✣",
  Stelle: "✦", Jules: "♨", Karnok: "◇", TheDragons: "♢",
};
const storageKey = "bazaar.catalog.hero";

const tooltipEffects = new Map([
  ["怒火", [null, "#ff4568"]], ["暴怒", [null, "#ff4568"]],
  ["武器", [null, "#9fabed"]], ["伤害", ["Damage", "#ff613d"]], ["灼烧", ["Burn", "#ff9b49"]],
  ["剧毒", ["Poison", "#43cd69"]], ["毒素", ["Poison", "#43cd69"]], ["治疗", ["Health", "#aff55a"]],
  ["生命再生量", ["Regen", "#8fe930"]], ["生命再生", ["Regen", "#8fe930"]],
  ["护盾", ["Shield", "#f5d021"]], ["冻结", ["Freeze", "#6cd9fa"]], ["减速", ["Slowness", "#cda06e"]],
  ["加速", ["Haste", "#45ead1"]], ["暴击率", ["CritChance", "#ff6953"]],
  ["价值", ["CurrencyGem", "#f5d021"]], ["充能", ["Charge", "#e8c773"]], ["摧毁", ["Destroy", "#f47c60"]],
  ["多重施放", ["Multicast", "#e2a8f3"]], ["吸血", ["Lifesteal", "#fe7ca5"]],
  ["冷却", ["Cooldown", "#e8c773"]], ["弹药", ["Ammo", "#e8c773"]],
]);
const tooltipPattern = new RegExp(`([+−-]?\\d+(?:\\.\\d+)?%?)?(${[...tooltipEffects.keys()].join("|")})`, "g");
const tooltipIcons = new Set(["Fusion", ...[...tooltipEffects.values()].map(([icon]) => icon).filter(Boolean)]);

function element(tag, className = "", text = "") {
  const node = document.createElement(tag);
  if (className) node.className = className;
  node.textContent = text;
  return node;
}

function button(text, handler, className = "plate", pressed) {
  const node = element("button", className, text);
  node.type = "button";
  if (pressed !== undefined) node.setAttribute("aria-pressed", String(pressed));
  node.addEventListener("click", handler);
  return node;
}

function identity(text, glyph, handler, className, selected, expanded, image) {
  const node = button("", handler, "plate " + className, selected);
  const portrait = element("span", "portrait", glyph);
  if (image) {
    const picture = element("img");
    picture.src = image;
    picture.alt = "";
    portrait.replaceChildren(picture);
  }
  node.append(portrait, element("span", "", text));
  if (expanded !== undefined) node.setAttribute("aria-expanded", String(expanded));
  return node;
}

function tooltipIcon(name) {
  const image = element("img", "tooltip-icon");
  image.src = `art/tooltip-${name}.webp`;
  image.alt = "";
  return image;
}

function appendEffectText(parent, text, inferIcons) {
  let cursor = 0;
  for (const match of text.matchAll(tooltipPattern)) {
    parent.append(text.slice(cursor, match.index));
    const [icon, color] = tooltipEffects.get(match[2]);
    const emphasis = element("strong", "effect-term");
    emphasis.style.color = color;
    if (match[2] === "怒火" || match[2] === "暴怒") emphasis.classList.add("rage");
    if (icon && inferIcons) emphasis.append(tooltipIcon(icon));
    emphasis.append(match[0]);
    parent.append(emphasis);
    cursor = match.index + match[0].length;
  }
  parent.append(text.slice(cursor));
}

// Render only supported TMP markup, and style keywords in the game's plain-text descriptions.
function rich(text, inferIcons) {
  // CardTooltipData already positions sprites, sometimes across color/nobr
  // boundaries from their keywords. Keep those positions and literal signs.
  const fragment = document.createDocumentFragment();
  const stack = [{ node: fragment }];
  for (const token of text.split(/(<[^>]+>)/g)) {
    const { node: parent, close } = stack.at(-1);
    const color = /^<color=(#[a-f\d]{6}|#[a-f\d]{8})>$/i.exec(token);
    const sprite = /^<sprite name="?([a-z]+)"?>$/i.exec(token);
    if (color || token === "<nobr>") {
      const span = element("span", color ? "" : "tier-values");
      if (color) span.style.color = color[1];
      parent.append(span);
      stack.push({ node: span, close: color ? "</color>" : "</nobr>" });
    } else if (token === close) {
      stack.pop();
    } else if (sprite && tooltipIcons.has(sprite[1])) {
      // Keep tier arrows in the text flow for copy and accessibility.
      parent.append(sprite[1] === "Fusion" ? element("span", "fusion", "››") : tooltipIcon(sprite[1]));
    } else if (!token.startsWith("<")) {
      appendEffectText(parent, token, inferIcons);
    }
  }
  return fragment;
}

export function effectLine(text, className = "effect", { inferIcons = true } = {}) {
  const line = element("p", className);
  line.append(rich(text, inferIcons));
  return line;
}

function detailSwitch(title, className, onChange) {
  const toggle = button(title, () => {
    const expanded = toggle.getAttribute("aria-expanded") !== "true";
    toggle.setAttribute("aria-expanded", String(expanded));
    onChange(expanded);
  }, `preview-toggle ${className}`);
  toggle.append(element("span", "switch"));
  toggle.setAttribute("aria-expanded", "false");
  return toggle;
}

export function showEffects(container, detail) {
  container.replaceChildren();
  if (detail.cooldown) container.append(effectLine(`冷却 ${detail.cooldown} 秒`, "stats"));
  if (detail.ammo) container.append(effectLine(`弹药 ${detail.ammo}`, "stats"));
  for (const text of detail.effects) container.append(effectLine(text));
  if (!detail.effects.length) container.append(effectLine("暂无效果说明"));
}

export function coreInput(input) {
  return JSON.stringify({
    cards: input.cards.map(({ id, name, english, internalName, artKey, type, size, tier, heroes,
      tags, hidden, mechanics, never, description, searchDetails, enchantments }) => ({
      id, name, english, internalName, artKey, type, size, tier, heroes, tags, hidden, mechanics,
      never, description, searchDetails,
      enchantments: Object.fromEntries(Object.entries(enchantments).map(([key, { tags, hidden }]) => [key, { tags, hidden }])),
    })),
    identities: input.identities,
  });
}

export function createCatalogPanel({
  root,
  closedBar = null,
  getCore,
  sharedCatalog = null,
  native = globalThis.webkit?.messageHandlers?.catalog,
  standalone = false,
}) {
  const $ = selector => root.querySelector(selector);
  const ui = {
    catalog: $("#catalog"),
    closed: closedBar,
    filters: $("#filters"),
    results: $("#results"),
    cards: $("#cards"),
    status: $("#status"),
    source: $("#catalog-source"),
    search: $("#search"),
    inspection: $("#inspection"),
    art: $(".inspection-art"),
    body: $(".detail-body"),
    items: $("#items"),
    skills: $("#skills"),
    cardName: $("#card-name"),
  };

  let labels = defaultLabels;
  const label = key => labels[key] ?? key;

  let core;
  let rows;
  let model;
  let portraits = {};
  let focusedCard;
  let searchTimer;
  let composing = false;
  let more = false;
  let selector = "";
  let seedMeta;
  let revision;
  let refreshing = false;
  let isOpen = false;
  let initialized = false;
  let initPromise;
  let pollId;
  let startupTiming = {};

  const artCache = createArtCache();
  const cardNodes = new Map();

  function syncGridColumns(width = ui.cards.clientWidth || ui.results.clientWidth) {
    if (width <= 0) return;
    const gap = parseFloat(getComputedStyle(ui.cards).columnGap) || 0;
    const columns = Math.floor((width + gap) / (88 + gap));
    ui.cards.style.setProperty("--item-columns", Math.min(10, Math.max(3, columns)));
    ui.cards.style.setProperty("--skill-columns", Math.min(7, Math.max(1, columns)));
  }

  const gridSize = new ResizeObserver(([entry]) => {
    if (entry.contentRect.width > 0) syncGridColumns(entry.contentRect.width);
  });
  gridSize.observe(ui.cards);

  function sourceStatus(message) {
    ui.source.textContent = message;
    ui.source.hidden = !message;
  }

  function setCatalog(input, keepFull = true) {
    labels = catalogLabels(input.labels);
    rows = new Map(input.cards.map(card => [card.id, stripCoreOnlyFields(card)]));
    portraits = input.portraits ?? seedMeta?.portraits ?? {};
    if (keepFull) {
      sharedCatalog?.setFull?.({
        rows,
        identities: input.identities,
        labels,
        portraits,
        revision,
        seedMeta,
      });
    }
  }

  async function readGameCatalog(initial) {
    const start = performance.now();
    const response = await readCurrentCatalog(revision);
    const database = response.headers.get("X-Catalog-Database-Ms");
    if (initial && database !== null) startupTiming.gameDatabaseMs = Number(database);
    if (response.status === 304) return { unchanged: true };
    if (response.status === 404 && !native) return { preview: true };
    if (!response.ok) throw new Error(`Game catalog unavailable (${response.status})`);
    const version = catalogRevision(response);
    if (!version) throw new Error("Missing game catalog revision");
    const snapshot = await response.json();
    if (initial) startupTiming.gameCatalogMs = performance.now() - start;
    return { version, snapshot };
  }

  async function refreshCatalog(initial = false, initialRead) {
    if (refreshing || (!initial && (!isOpen || ui.catalog.hidden || ui.inspection.open || composing))) return;
    refreshing = true;
    try {
      const { snapshot, version, unchanged, preview, error } = await (initialRead ?? readGameCatalog(initial));
      if (error) throw error;
      if (unchanged) sourceStatus("");
      if (preview || unchanged) return;
      if (!initial && (!isOpen || ui.catalog.hidden || ui.inspection.open || composing)) return;
      const projectStart = performance.now();
      const input = liveCatalog(seedMeta, snapshot, version);
      const serialized = coreInput(input);
      if (!initial) {
        if (searchTimer !== undefined) {
          clearTimeout(searchTimer);
          searchTimer = undefined;
          core.SyncSearch(ui.search.value);
        }
        model = JSON.parse(core.Refresh(serialized));
      }
      revision = version;
      setCatalog(input);
      if (initial) startupTiming.gameProjectionMs = performance.now() - projectStart;
      artCache.reset();
      sourceStatus("");
      if (!initial) {
        const resultsScroll = ui.results.scrollTop;
        const filtersScroll = ui.filters.scrollTop;
        render();
        ui.results.scrollTop = resultsScroll;
        ui.filters.scrollTop = filtersScroll;
      }
      native?.postMessage({ action: "snapshot", revision });
      return serialized;
    } catch (error) {
      sourceStatus(revision ? "游戏数据暂不可读，正在显示上次读到的图鉴。" : "等待游戏数据，正在显示包内图鉴。");
      console.warn(error);
    } finally {
      refreshing = false;
    }
  }

  function update(action, value = "", redrawFilters = true) {
    if (!core) return;
    const previous = model;
    if (action !== "search" && searchTimer !== undefined && !composing) {
      clearTimeout(searchTimer);
      searchTimer = undefined;
      if (action !== "reset") core.SyncSearch(ui.search.value);
    }
    model = JSON.parse(core.Update(action, value));
    render(redrawFilters || previous.sourceSelectorEnabled !== model.sourceSelectorEnabled);
  }

  function facet(action, name, selected) {
    return button(label(name), () => update(action, name), "plate", selected.includes(name));
  }

  function facetGroup(title, action, options, selected, mode) {
    const group = element("div", "facet");
    if (!options.length) return group;
    const heading = element("div", "facet-label");
    heading.append(element("h3", "", title), button(mode === "Any" ? "任一" : "全部",
      () => update(action + "Mode", mode === "Any" ? "All" : "Any"), "plate match-mode"));
    const chips = element("div", "facet-chips");
    for (const name of options) chips.append(facet(action, name, selected));
    group.append(heading, chips);
    return group;
  }

  function renderFilters() {
    const contents = [];
    const identityRow = element("div", "identities");
    const sourceLabel = model.tab === "Items" ? "商人" : "导师";
    const selectedSource = model.sources.find(source => source.key === model.source);
    const source = identity(selectedSource?.name ?? sourceLabel, "♜", () => chooseSelector("source"),
      "identity", undefined, selector === "source");
    source.disabled = !model.sourceSelectorEnabled;
    identityRow.append(identity(label(model.hero), heroGlyph[model.hero] ?? "✧", () => chooseSelector("hero"),
      "identity", undefined, selector === "hero", portraits[model.hero]), source);
    contents.push(identityRow);
    if (selector === "hero" || selector === "source") {
      const options = element("div", "options");
      if (selector === "hero") {
        for (const hero of ["Common", ...model.heroes.filter(hero => hero !== "Common"), "All"]) {
          const closeOption = () => chooseSelector("hero");
          const change = () => chooseIdentity(hero === "All" ? "allHeroes" : "hero", hero);
          options.append(identity(label(hero), heroGlyph[hero] ?? "✧",
            hero === model.hero ? closeOption : change, "option", hero === model.hero, undefined, portraits[hero]));
        }
      } else {
        if (selectedSource) options.append(button(`全部${sourceLabel}`, () => chooseIdentity("source", model.source)));
        for (const option of model.sources) options.append(identity(option.name, "♜",
          () => option.key === model.source ? chooseSelector("source") : chooseIdentity("source", option.key),
          "option", option.key === model.source));
      }
      contents.push(options);
    }
    if (model.sizes.length) {
      const sizes = element("div", "chips group");
      for (const size of model.sizes) sizes.append(facet("size", size, model.selectedSizes));
      contents.push(sizes);
    }
    const tiers = element("div", "chips group");
    const moreCount = model.selectedTags.length + model.selectedKeywords.length + Number(model.sort !== "Quality");
    for (const tier of model.tiers) tiers.append(facet("tier", tier, model.selectedTiers));
    const moreButton = button(moreCount ? `更多(${moreCount})` : "更多", () => {
      more = !more;
      renderFilters();
      if (more) $("#reset").scrollIntoView({ block: "nearest" });
      else ui.filters.scrollTop = 0;
    });
    moreButton.setAttribute("aria-expanded", String(more));
    tiers.append(moreButton);
    contents.push(tiers);
    if (more) {
      const advanced = element("div", "more group");
      const reset = button("重置筛选", () => {
        selector = "";
        update("reset");
      });
      reset.id = "reset";
      advanced.append(reset, button(model.sort === "Quality" ? "排序 · 品阶" : "排序 · 体型",
        () => update("sort", model.sort === "Quality" ? "Size" : "Quality")));
      advanced.append(facetGroup("关键词", "keyword", model.keywords, model.selectedKeywords, model.keywordMode));
      advanced.append(facetGroup("标签", "tag", model.tags, model.selectedTags, model.tagMode));
      contents.push(advanced);
    }
    ui.filters.replaceChildren(...contents);
  }

  function chooseSelector(name) {
    selector = selector === name ? "" : name;
    renderFilters();
  }

  function chooseIdentity(action, value) {
    selector = "";
    update(action, value);
  }

  function gridCard(row) {
    const existing = cardNodes.get(row.id);
    if (existing &&
        existing.revision === revision &&
        existing.artKey === row.artKey &&
        existing.name === row.name &&
        existing.size === row.size &&
        existing.tier === row.tier &&
        existing.badge === row.badge) {
      return existing.node;
    }
    const card = button("", () => inspect(rows.get(row.id), card), "card");
    card.append(cardArt(row, true, artCache), element("span", "", row.name));
    card.dataset.cardId = row.id;
    card.dataset.span = row.type === "Skill" ? "Small" : row.size;
    cardNodes.set(row.id, {
      node: card,
      revision,
      artKey: row.artKey,
      name: row.name,
      size: row.size,
      tier: row.tier,
      badge: row.badge,
    });
    return card;
  }

  function render(redrawFilters = true) {
    const items = model.tab === "Items";
    ui.items.textContent = items ? `物品(${model.ids.length})` : "物品";
    ui.skills.textContent = items ? "技能" : `技能(${model.ids.length})`;
    ui.items.setAttribute("aria-pressed", String(items));
    ui.skills.setAttribute("aria-pressed", String(!items));
    ui.search.placeholder = items ? "搜索物品" : "搜索技能";
    if (!composing && searchTimer === undefined) ui.search.value = model.query;
    if (redrawFilters) renderFilters();
    if (model.resetScroll) ui.results.scrollTop = 0;
    if (model.resetControlsScroll) ui.filters.scrollTop = 0;
    ui.status.hidden = model.ids.length > 0;
    ui.status.textContent = "没有符合条件的卡牌";
    ui.cards.dataset.tab = model.tab;
    ui.cards.replaceChildren(...model.ids.map(id => gridCard(rows.get(id))));
  }

  function inspect(row, cell) {
    const enchantments = Object.fromEntries(Object.entries(row.enchantments).map(([name, value]) => [name, value.preview]));
    const detail = JSON.parse(core.Detail(JSON.stringify({ preview: row.preview, enchantments })));
    focusedCard = cell;
    ui.cardName.textContent = row.name;
    const artNode = cardArt(row, false, artCache);
    ui.art.replaceChildren(artNode);
    const badges = element("div", "badges");
    for (const name of [...new Set([row.type === "Item" ? row.size : "技能", row.tier, ...row.tags])]) {
      badges.append(element("span", "", label(name)));
    }
    const effects = element("div", "item-effects");
    const item = row.type === "Item";
    ui.body.replaceChildren(badges, effects);
    showEffects(effects, item ? detail.starting : detail);
    if (item) {
      const status = element("p", "effect", ["Diamond", "Legendary"].includes(row.tier)
        ? "无下一品阶" : "暂无更高品阶资料");
      status.hidden = true;
      ui.body.append(detailSwitch("升级预览", "upgrade-toggle", enabled => {
        showEffects(effects, enabled ? detail : detail.starting);
        status.hidden = !enabled || detail.hasHigherTier;
      }), status);
    }
    if (item) {
      const list = element("div");
      list.hidden = true;
      const toggle = detailSwitch("附魔效果", "enchant-toggle", enabled => { list.hidden = !enabled; });
      for (const entry of detail.enchantments) {
        const line = element("div", "enchantment");
        const entryEffects = element("div");
        entryEffects.append(...entry.effects.map(text => effectLine(text)));
        const name = element("strong", "enchantment-name", label(entry.name));
        name.style.color = entry.color;
        line.append(name, entryEffects);
        list.append(line);
      }
      if (!detail.enchantments.length) list.append(effectLine("暂无可预览的附魔"));
      ui.body.append(toggle, list);
    }
    ui.inspection.showModal();
    ui.body.scrollTop = 0;
    const target = artNode.getBoundingClientRect();
    const start = cell.firstElementChild.getBoundingClientRect();
    if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
      const x = start.x + start.width / 2 - target.x - target.width / 2;
      const y = start.y + start.height / 2 - target.y - target.height / 2;
      artNode.animate([{ transform: `translate(${x}px,${y}px) scale(${start.height / target.height})` },
        { transform: "none" }], { duration: 180, easing: "ease-out" });
    }
  }

  function applyOpen(initialData, heroOverride) {
    if (ui.inspection.open) ui.inspection.close();
    isOpen = true;
    ui.catalog.hidden = false;
    if (ui.closed) ui.closed.hidden = true;
    selector = "";
    more = false;
    syncGridColumns();
    const hero = heroOverride ?? globalThis.catalogHero ?? localStorage.getItem(storageKey) ?? "";
    const start = performance.now();
    model = JSON.parse(initialData ? core.Open(initialData, hero) : core.Reopen());
    startupTiming.coreOpenMs = performance.now() - start;
    const renderStart = performance.now();
    render();
    startupTiming.renderMs = performance.now() - renderStart;
  }

  function reportReady(initial = false) {
    if (!native) return;
    const timing = startupTiming;
    const post = () => {
      native.postMessage({ action: "ready", panel: "catalog" });
      native.postMessage({ action: "timing", timing });
    };
    if (initial) requestAnimationFrame(() => requestAnimationFrame(post));
    else post();
  }

  function close() {
    isOpen = false;
    clearTimeout(searchTimer);
    searchTimer = undefined;
    ui.search.blur();
    composing = false;
    if (ui.inspection.open) ui.inspection.close();
    if (!native) ui.catalog.hidden = true;
    const hero = core && model ? core.Close() : "";
    if (native) native.postMessage({ action: "close", panel: "catalog", hero });
    else {
      if (hero) localStorage.setItem(storageKey, hero);
      if (ui.closed) ui.closed.hidden = false;
    }
  }

  function hide() {
    isOpen = false;
    clearTimeout(searchTimer);
    searchTimer = undefined;
    ui.search.blur();
    composing = false;
    if (ui.inspection.open) ui.inspection.close();
    if (standalone) ui.catalog.hidden = true;
  }

  function scheduleSearch() {
    clearTimeout(searchTimer);
    if (composing) return;
    searchTimer = setTimeout(() => {
      searchTimer = undefined;
      update("search", ui.search.value, false);
    }, 160);
  }

  ui.items.addEventListener("click", () => { selector = ""; update("tab", "Items"); });
  ui.skills.addEventListener("click", () => { selector = ""; update("tab", "Skills"); });
  ui.search.addEventListener("input", scheduleSearch);
  ui.search.addEventListener("compositionstart", () => {
    composing = true;
    clearTimeout(searchTimer);
    searchTimer = undefined;
  });
  ui.search.addEventListener("compositionend", () => { composing = false; scheduleSearch(); });
  $("#close").addEventListener("click", close);
  $("#back").addEventListener("click", () => ui.inspection.close());
  ui.inspection.addEventListener("click", event => {
    if (!event.target.closest(".description, .art")) ui.inspection.close();
  });
  ui.inspection.addEventListener("close", () => focusedCard?.focus({ preventScroll: true }));

  if (standalone) {
    document.addEventListener("keydown", event => {
      if (event.key === "Escape" && !ui.inspection.open && document.activeElement !== ui.search) close();
    });
  }

  async function init(heroOverride) {
    startupTiming = {};
    const start = performance.now();
    const gameRead = readGameCatalog(true).catch(error => ({ error }));
    let bundledHeaders;
    const [{ core: resolvedCore, coreInitMs }, response] = await Promise.all([
      getCore(),
      fetch("./catalog.json").then(res => { bundledHeaders = performance.now(); return res; }),
    ]);
    core = resolvedCore;
    startupTiming.coreInitMs = coreInitMs;
    if (!response.ok) throw new Error(`目录读取失败 (${response.status})`);
    const bodyStart = performance.now();
    const bundledText = await response.text();
    startupTiming.bundledCatalogMs = bundledHeaders - start + performance.now() - bodyStart;
    const bundled = JSON.parse(bundledText);
    seedMeta = extractSeedMeta(bundled);
    sharedCatalog?.setSeedMeta?.(seedMeta);
    let liveData = await refreshCatalog(true, gameRead);
    if (!liveData) {
      liveData = coreInput(bundled);
      setCatalog(bundled);
    }
    applyOpen(liveData, heroOverride);
    if (!pollId) {
      pollId = setInterval(() => {
        if (isOpen && !document.hidden) void refreshCatalog();
      }, 10000);
      document.addEventListener("visibilitychange", () => {
        if (isOpen && !document.hidden) void refreshCatalog();
      });
    }
    initialized = true;
    reportReady(true);
    return model.ids.length;
  }

  async function open(heroOverride) {
    if (initialized && core && model) {
      startupTiming = {};
      applyOpen(undefined, heroOverride);
      reportReady(false);
      void refreshCatalog();
      return model.ids.length;
    }
    if (!initPromise) {
      initPromise = init(heroOverride).catch(error => {
        initPromise = undefined;
        ui.status.hidden = false;
        ui.status.textContent = "图鉴加载失败，请返回后重试。";
        if (standalone && native) {
          requestAnimationFrame(() => requestAnimationFrame(() => native.postMessage({ action: "ready", panel: "catalog" })));
        }
        throw error;
      });
    }
    return initPromise;
  }

  function evict() {
    hide();
    initialized = false;
    initPromise = undefined;
    model = undefined;
    rows = undefined;
    revision = undefined;
    seedMeta = undefined;
    artCache.reset();
    cardNodes.clear();
    ui.cards.replaceChildren();
    ui.filters.replaceChildren();
    ui.art.replaceChildren();
    ui.body.replaceChildren();
    core?.ClearCatalog?.();
  }

  return {
    open,
    close,
    hide,
    evict,
    isInitialized: () => initialized,
    isOpen: () => isOpen,
  };
}
