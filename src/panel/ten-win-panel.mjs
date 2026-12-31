import { cardArt, createArtCache } from "./card-art.mjs";
import {
  catalogRevision,
  extractSeedMeta,
  projectTenWinCatalog,
  readCurrentCatalog,
} from "./catalog-data.mjs";

const regions = { board: "棋盘", stash: "仓库", shop: "商店" };
const regionOrder = Object.keys(regions);

export function regionTabs(run, active, lang) {
  const english = /^en(?:-|$)/i.test(lang);
  return regionOrder.map(id => ({
    id,
    name: english ? id[0].toUpperCase() + id.slice(1) : regions[id],
    entries: run[id] ?? [],
    selected: id === active,
  }));
}

export const heroes = {
  Vanessa: "瓦内莎", Pygmalien: "皮格马利翁", Dooley: "杜利", Mak: "麦克",
  Stelle: "斯黛尔", Jules: "朱尔斯", Karnok: "卡诺克", TheDragons: "双龙", Hero8: "双龙",
};
const tiers = ["", "Bronze", "Silver", "Gold", "Diamond", "Legendary"];
const sizes = ["", "Small", "Medium", "Large"];

function make(tag, className, text) {
  const element = document.createElement(tag);
  element.className = className;
  if (text) element.textContent = text;
  return element;
}

function corpusStamp(text) {
  if (!text) return null;
  const gen = /"generated_at"\s*:\s*"([^"]+)"/.exec(text)?.[1];
  const end = /"window"\s*:\s*\{[^}]*"end"\s*:\s*"([^"]+)"/.exec(text.slice(-1024))?.[1]
    ?? /"window"\s*:\s*\{[^}]*"end"\s*:\s*"([^"]+)"/.exec(text)?.[1];
  if (!gen || !end) return null;
  const genMs = Date.parse(gen);
  const endMs = Date.parse(end);
  return Number.isFinite(genMs) && Number.isFinite(endMs) ? { genMs, endMs } : null;
}

function slimBundledCatalog(bundled) {
  const meta = extractSeedMeta(bundled);
  const cards = (bundled.cards ?? []).map(card => ({
    id: card.id,
    name: card.name,
    type: card.type,
    size: card.size,
    tier: card.tier,
    art: card.art,
  }));
  return {
    cards,
    identities: bundled.identities ?? {},
    labels: bundled.labels ?? {},
    meta,
  };
}

async function read(resource) {
  const response = await fetch(resource);
  if (!response.ok) throw new Error(`Unable to load ${resource} (${response.status})`);
  return response;
}

export function createTenWinPanel({
  root,
  getCore,
  sharedCatalog = null,
  native = globalThis.webkit?.messageHandlers?.catalog,
  standalone = false,
}) {
  const $ = id => root.querySelector(`#${id}`);
  const closeButton = root.querySelector("#ten-win-close") ?? $("close");
  const titleEl = $("title");
  const includeTinyEl = $("include-tiny");
  const previousEl = $("previous");
  const nextEl = $("next");
  const tabsEl = $("region-tabs");
  const refreshLibraryEl = $("refresh-library");
  const libraryStatusEl = $("library-status");
  const guidanceEl = $("guidance");
  const buildEl = $("build");
  const statsEl = $("stats");
  const candidatesEl = $("candidates");
  const emptyRegionEl = $("empty-region");
  const rankEl = $("rank");
  const regionSelectionEl = $("region-selection");
  const inventoryEl = $("inventory");

  let run = globalThis.tenWinRun ?? { hero: null, board: [], stash: [], shop: [] };
  let lastRunJson = JSON.stringify(run);
  const selected = new Set();
  const artCache = createArtCache();

  let labels = {};
  let identities = {};
  let rows;
  let core;
  let corpus;
  let region = "board";
  let matches = [];
  let rank = 0;
  let includeTiny = true;
  let initialized = false;
  let initPromise;

  function updateTitle() {
    titleEl.textContent = run.hero ? `${heroes[run.hero] ?? run.hero} · 十胜推荐` : "十胜推荐";
  }

  function itemCard(card, candidate) {
    const definition = rows.get(card.id);
    const name = definition?.name ?? identities[card.id]?.name ?? "未知物品";
    const size = card.size ?? definition?.size ?? "Small";
    const requestedTier = card.tier ?? definition?.tier;
    const tier = tiers.includes(requestedTier) && requestedTier ? requestedTier : "Bronze";
    const hit = selected.has(card.id);
    const element = make(candidate ? "button" : "div", "ten-win-card");
    element.style.setProperty("--span", Math.max(1, sizes.indexOf(size)));
    if (candidate) {
      element.type = "button";
      element.setAttribute("aria-pressed", String(hit));
      element.setAttribute("aria-label", card.enchantment ? `${name}，${labels[card.enchantment] ?? card.enchantment}` : name);
      element.dataset.item = card.id;
      element.disabled = !core;
      element.addEventListener("click", () => {
        if (!selected.delete(card.id)) selected.add(card.id);
        renderSelection();
        match();
      });
    } else {
      element.classList.toggle("hit", hit);
      if (hit) element.setAttribute("aria-label", `${name}，命中`);
    }
    const label = make("span", "card-name", name);
    if (card.enchantment) label.append(" ", make("small", "card-enchantment", labels[card.enchantment] ?? card.enchantment));
    element.append(cardArt({ ...definition, badge: undefined, type: "Item", size, tier, name }, true, artCache),
      label, make("span", "ten-win-tag", candidate ? "候选" : "命中"));
    return element;
  }

  function renderCards(target, cards, candidate, preserveSlots) {
    target.classList.toggle("positioned", preserveSlots);
    const occupied = new Set();
    const elements = cards.map(card => {
      const element = itemCard(card, candidate);
      const span = Number(element.style.getPropertyValue("--span"));
      if (preserveSlots && Number.isInteger(card.slot) && card.slot >= 0 && card.slot + span <= 10) {
        const slots = Array.from({ length: span }, (_, index) => card.slot + index);
        if (!slots.some(slot => occupied.has(slot))) {
          element.style.setProperty("--card-column", card.slot + 1);
          for (const slot of slots) occupied.add(slot);
        }
      }
      return element;
    });
    target.replaceChildren(...elements);
    target.parentElement.scrollLeft = 0;
  }

  function renderSelection() {
    for (const button of candidatesEl.querySelectorAll("button"))
      button.setAttribute("aria-pressed", String(selected.has(button.dataset.item)));
    regionSelectionEl.hidden = selected.size === 0;
    regionSelectionEl.textContent = `共选 ${selected.size} 件`;
  }

  function renderInventory() {
    const tabs = regionTabs(run, region, document.documentElement.lang);
    for (const { id, name, entries, selected } of tabs) {
      const tab = tabButtons.get(id);
      tab.querySelector("span").textContent = name;
      tab.querySelector("small").textContent = ` (${entries.length})`;
      tab.classList.toggle("empty", !entries.length);
      tab.setAttribute("aria-selected", String(selected));
      tab.tabIndex = selected ? 0 : -1;
    }
    const { entries } = tabs.find(tab => tab.selected);
    inventoryEl.setAttribute("aria-labelledby", tabButtons.get(region).id);
    candidatesEl.hidden = entries.length === 0;
    renderCards(candidatesEl, entries, true, region !== "shop");
    emptyRegionEl.hidden = entries.length > 0;
    emptyRegionEl.textContent = run.unavailable?.includes(region)
      ? `暂时无法读取${regions[region]}` : `${regions[region]}没有物品`;
    renderSelection();
  }

  function renderBuild() {
    const current = matches[rank];
    rankEl.textContent = `${current ? rank + 1 : 0} / ${matches.length}`;
    previousEl.disabled = matches.length < 2;
    nextEl.disabled = matches.length < 2;
    guidanceEl.hidden = Boolean(current);
    buildEl.hidden = !current;
    buildEl.replaceChildren();
    statsEl.replaceChildren();
    if (!current) {
      guidanceEl.textContent = !run.hero ? "进入对局后可查看十胜推荐。"
        : selected.size ? "阵容库中没有匹配的阵容。" : "从棋盘、仓库或商店点选物品，查看十胜阵容。";
      return;
    }
    const { stats, cards } = JSON.parse(core.ViewTenWin(rank));
    renderCards(buildEl, cards.map(card => ({
      id: card.templateId, size: sizes[card.size], tier: tiers[card.tier],
      slot: card.slot, enchantment: card.enchantName,
    })), false, true);
    const values = {
      "十胜率": stats.tenWinRateBps == null ? "—" : `${stats.tenWinRateBps / 100}%`,
      "十胜 / 总局": `${stats.tenWinRunCount} / ${stats.completedRunCount}`,
      "终局天数 P75": stats.p75TenWinFinalDay == null ? "—" : `D${stats.p75TenWinFinalDay}`,
      "命中候选": `${current.hits} / ${selected.size}`,
    };
    for (const [name, value] of Object.entries(values)) {
      const metric = make("div", "ten-win-stat", name);
      metric.append(make("strong", "", value));
      statsEl.append(metric);
    }
  }

  function match() {
    rank = 0;
    const ids = [...selected];
    matches = JSON.parse(core.MatchTenWin(JSON.stringify(ids), includeTiny));
    renderBuild();
    native?.postMessage({ action: "tenWinQuery", query: { selected: ids, matches, corpus, region, includeTiny } });
  }

  function browse(step) {
    rank = (rank + step + matches.length) % matches.length;
    renderBuild();
  }

  async function refreshLibrary() {
    refreshLibraryEl.disabled = true;
    libraryStatusEl.textContent = "正在更新…";
    try {
      const data = await (await read("./remote-ten-win.json")).text();
      const updated = core.RefreshTenWin(data);
      if (updated) {
        corpus = JSON.parse(updated);
        match();
        native?.postMessage({ action: "cacheTenWin", corpus: data });
      }
      libraryStatusEl.textContent = updated ? "阵容库已更新" : "阵容库已是最新";
    } catch {
      libraryStatusEl.textContent = "更新失败，可重试";
    } finally {
      refreshLibraryEl.disabled = false;
    }
  }

  async function loadCatalog() {
    const existing = sharedCatalog?.getAny?.();
    if (existing) return existing;
    const current = readCurrentCatalog().catch(() => null);
    let seedMeta = sharedCatalog?.getSeedMeta?.();
    let bundledSlim;
    if (!seedMeta) {
      const bundled = await (await read("./catalog.json")).json();
      bundledSlim = slimBundledCatalog(bundled);
      seedMeta = bundledSlim.meta;
      sharedCatalog?.setSeedMeta?.(seedMeta);
    }
    try {
      const response = await current;
      const revision = response?.ok && catalogRevision(response);
      if (revision) {
        const slim = projectTenWinCatalog(seedMeta, await response.json(), revision);
        const result = {
          rows: new Map(slim.cards.map(card => [card.id, card])),
          identities: slim.identities,
          labels: slim.labels,
          revision,
        };
        sharedCatalog?.setSlim?.(result);
        return result;
      }
    } catch {
      // Fall back to slim bundled catalog when live cache is missing or unreadable.
    }
    if (!bundledSlim) {
      const bundled = await (await read("./catalog.json")).json();
      bundledSlim = slimBundledCatalog(bundled);
    }
    const fallback = {
      rows: new Map(bundledSlim.cards.map(card => [card.id, card])),
      identities: bundledSlim.identities,
      labels: bundledSlim.labels,
      revision: undefined,
    };
    sharedCatalog?.setSlim?.(fallback);
    return fallback;
  }

  function applyRunState(nextRun) {
    const incoming = nextRun ?? { hero: null, board: [], stash: [], shop: [] };
    const nextJson = JSON.stringify(incoming);
    if (nextJson === lastRunJson) return;
    const heroChanged = incoming.hero !== run.hero;
    run = incoming;
    lastRunJson = nextJson;
    updateTitle();
    if (heroChanged) {
      selected.clear();
      region = "board";
    } else {
      const liveIds = new Set([
        ...(run.board ?? []).map(card => card.id),
        ...(run.stash ?? []).map(card => card.id),
        ...(run.shop ?? []).map(card => card.id),
      ]);
      for (const id of [...selected]) {
        if (!liveIds.has(id)) selected.delete(id);
      }
    }
    core.UpdateTenWinSnapshot(nextJson);
    renderInventory();
    match();
  }

  function notifyReady() {
    if (!native) return;
    requestAnimationFrame(() => requestAnimationFrame(() => {
      native.postMessage({ action: "ready", panel: "tenWin" });
    }));
  }

  function close() {
    native?.postMessage({ action: "close", panel: "tenWin" });
  }

  previousEl.addEventListener("click", () => browse(-1));
  nextEl.addEventListener("click", () => browse(1));
  includeTinyEl.addEventListener("click", event => {
    includeTiny = !includeTiny;
    event.currentTarget.setAttribute("aria-pressed", String(includeTiny));
    match();
  });
  refreshLibraryEl.addEventListener("click", refreshLibrary);
  const tabButtons = new Map();
  for (const id of regionOrder) {
    const tab = make("button", "ten-win-plate");
    tab.type = "button";
    tab.id = `region-${id}`;
    tab.disabled = true;
    tab.setAttribute("role", "tab");
    tab.setAttribute("aria-controls", "inventory");
    tab.append(make("span", "", regions[id]), make("small", ""));
    tab.addEventListener("click", () => {
      if (region === id) return;
      region = id;
      renderInventory();
    });
    tabButtons.set(id, tab);
    tabsEl.append(tab);
  }
  tabsEl.addEventListener("keydown", event => {
    const index = regionOrder.indexOf(region);
    const next = { ArrowRight: index + 1, ArrowLeft: index - 1, Home: 0, End: -1 }[event.key];
    if (next == null) return;
    event.preventDefault();
    const tab = tabButtons.get(regionOrder[(next + regionOrder.length) % regionOrder.length]);
    tab.focus();
    tab.click();
  });
  closeButton?.addEventListener("click", close);

  updateTitle();

  async function init(initialRun) {
    if (initialRun) {
      run = initialRun;
      lastRunJson = JSON.stringify(run);
      updateTitle();
    }
    const [{ core: resolvedCore }, data, dir, cached] = await Promise.all([
      getCore(),
      read("./ten-win-builds.json").then(response => response.text()),
      loadCatalog(),
      native ? read("./cached-ten-win.json").then(response => response.text()).catch(() => null) : null,
    ]);
    core = resolvedCore;
    rows = dir.rows;
    identities = dir.identities;
    labels = dir.labels;

    const templateSizes = {};
    for (const [id, card] of rows) {
      if (card.type === "Item") templateSizes[id] = card.size;
    }
    const snapshotJson = JSON.stringify(run);
    const sizesJson = JSON.stringify(templateSizes);

    const dataStamp = corpusStamp(data);
    const cachedStamp = corpusStamp(cached);
    const preferCached = Boolean(
      cached && cachedStamp && dataStamp &&
      cachedStamp.endMs >= dataStamp.endMs &&
      cachedStamp.genMs > dataStamp.genMs,
    );

    if (preferCached) {
      try {
        corpus = JSON.parse(core.OpenTenWin(cached, snapshotJson, sizesJson));
      } catch {
        corpus = JSON.parse(core.OpenTenWin(data, snapshotJson, sizesJson));
      }
    } else {
      corpus = JSON.parse(core.OpenTenWin(data, snapshotJson, sizesJson));
    }

    libraryStatusEl.textContent = "阵容库已就绪";
    for (const tab of tabButtons.values()) tab.disabled = false;
    includeTinyEl.disabled = false;
    refreshLibraryEl.disabled = false;
    renderInventory();
    match();
    initialized = true;
    notifyReady();
  }

  async function open(nextRun) {
    if (initialized && core) {
      const existing = sharedCatalog?.getFull?.();
      if (existing) {
        rows = existing.rows;
        identities = existing.identities;
        labels = existing.labels;
      }
      applyRunState(nextRun);
      notifyReady();
      return;
    }
    if (!initPromise) {
      initPromise = init(nextRun).catch(error => {
        initPromise = undefined;
        guidanceEl.textContent = "十胜推荐加载失败，请返回后重试。";
        if (standalone) notifyReady();
        throw error;
      });
    }
    await initPromise;
  }

  function evict() {
    initialized = false;
    selected.clear();
    region = "board";
    initPromise = undefined;
    corpus = undefined;
    matches = [];
    rank = 0;
    rows = undefined;
    identities = {};
    labels = {};
    artCache.reset();
    buildEl.replaceChildren();
    candidatesEl.replaceChildren();
    statsEl.replaceChildren();
    for (const tab of tabButtons.values()) tab.disabled = true;
    includeTinyEl.disabled = true;
    refreshLibraryEl.disabled = true;
    previousEl.disabled = true;
    nextEl.disabled = true;
    core?.ClearTenWin?.();
  }

  return {
    open,
    close,
    evict,
    isInitialized: () => initialized,
  };
}
