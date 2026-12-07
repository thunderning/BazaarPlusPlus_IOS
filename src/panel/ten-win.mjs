import { cardArt } from "./card-art.mjs";
import { catalogRevision, liveCatalog, readCurrentCatalog } from "./catalog-data.mjs";

const $ = id => document.getElementById(id);
const native = globalThis.webkit?.messageHandlers.catalog;
let run = globalThis.tenWinRun ?? { hero: null, board: [], stash: [], shop: [] };
let lastRunJson = JSON.stringify(run);
const regions = { board: "棋盘", stash: "仓库", shop: "商店" };
const regionOrder = Object.keys(regions);
const heroes = {
  Vanessa: "瓦内莎", Pygmalien: "皮格马利翁", Dooley: "杜利", Mak: "麦克",
  Stelle: "斯黛尔", Jules: "朱尔斯", Karnok: "卡诺克", TheDragons: "双龙", Hero8: "双龙",
};
const selected = new Set();
const missingLiveArt = new Set();
const tiers = ["", "Bronze", "Silver", "Gold", "Diamond", "Legendary"];
const sizes = ["", "Small", "Medium", "Large"];
let catalog, rows, core, corpus;
let region = "board";
let matches = [];
let rank = 0;
let includeTiny = true;

function make(tag, className, text) {
  const element = document.createElement(tag);
  element.className = className;
  if (text) element.textContent = text;
  return element;
}

function itemCard(card, candidate) {
  const definition = rows.get(card.id);
  const name = definition?.name ?? catalog.identities[card.id]?.name ?? "未知物品";
  const size = card.size ?? definition?.size ?? "Small";
  const requestedTier = card.tier ?? definition?.tier;
  const tier = tiers.includes(requestedTier) && requestedTier ? requestedTier : "Bronze";
  const hit = selected.has(card.id);
  const element = make(candidate ? "button" : "div", "ten-win-card");
  element.style.setProperty("--span", Math.max(1, sizes.indexOf(size)));
  if (candidate) {
    element.type = "button";
    element.setAttribute("aria-pressed", String(hit));
    element.setAttribute("aria-label", card.enchantment ? `${name}，${catalog.labels[card.enchantment] ?? card.enchantment}` : name);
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
  if (card.enchantment) label.append(" ", make("small", "card-enchantment", catalog.labels[card.enchantment] ?? card.enchantment));
  element.append(cardArt({ ...definition, badge: undefined, type: "Item", size, tier, name }, true, missingLiveArt),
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
  for (const button of $("candidates").querySelectorAll("button"))
    button.setAttribute("aria-pressed", String(selected.has(button.dataset.item)));
  $("region-selection").hidden = selected.size === 0;
  $("region-selection").textContent = `共选 ${selected.size} 件`;
}

function renderInventory() {
  const entries = run[region];
  $("region-label").textContent = `${regions[region]} (${entries.length})`;
  $("inventory").setAttribute("aria-label", regions[region]);
  $("candidates").hidden = entries.length === 0;
  renderCards($("candidates"), entries, true, region !== "shop");
  $("empty-region").hidden = entries.length > 0;
  $("empty-region").textContent = run.unavailable?.includes(region)
    ? `暂时无法读取${regions[region]}` : `${regions[region]}没有物品`;
  renderSelection();
}

function renderBuild() {
  const current = matches[rank];
  $("rank").textContent = `${current ? rank + 1 : 0} / ${matches.length}`;
  $("previous").disabled = matches.length < 2;
  $("next").disabled = matches.length < 2;
  $("guidance").hidden = Boolean(current);
  $("build").hidden = !current;
  $("build").replaceChildren();
  $("stats").replaceChildren();
  if (!current) {
    $("guidance").textContent = !run.hero ? "进入对局后可查看十胜推荐。"
      : selected.size ? "阵容库中没有匹配的阵容。" : "从棋盘、仓库或商店点选物品，查看十胜阵容。";
    return;
  }
  const { stats, cards } = JSON.parse(core.ViewTenWin(rank));
  renderCards($("build"), cards.map(card => ({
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
    $("stats").append(metric);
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

async function read(resource) {
  const response = await fetch(resource);
  if (!response.ok) throw new Error(`Unable to load ${resource} (${response.status})`);
  return response;
}

async function refreshLibrary() {
  const button = $("refresh-library");
  button.disabled = true;
  $("library-status").textContent = "正在更新…";
  try {
    const data = await (await read("./remote-ten-win.json")).text();
    const updated = core.RefreshTenWin(data);
    if (updated) {
      corpus = JSON.parse(updated);
      match();
      native?.postMessage({ action: "cacheTenWin", corpus: data });
    }
    $("library-status").textContent = updated ? "阵容库已更新" : "阵容库已是最新";
  } catch {
    $("library-status").textContent = "更新失败，可重试";
  } finally {
    button.disabled = false;
  }
}

async function loadCatalog() {
  const current = readCurrentCatalog().catch(() => null);
  const bundled = await (await read("./catalog.json")).json();
  try {
    const response = await current;
    const revision = response?.ok && catalogRevision(response);
    return revision ? liveCatalog(bundled, await response.json(), revision) : bundled;
  } catch {
    return bundled;
  }
}

$("previous").addEventListener("click", () => browse(-1));
$("next").addEventListener("click", () => browse(1));
$("include-tiny").addEventListener("click", event => {
  includeTiny = !includeTiny;
  event.currentTarget.setAttribute("aria-pressed", String(includeTiny));
  match();
});
$("refresh-library").addEventListener("click", refreshLibrary);
$("cycle-region").addEventListener("click", () => {
  region = regionOrder[(regionOrder.indexOf(region) + 1) % regionOrder.length];
  renderInventory();
});
function updateTitle() {
  $("title").textContent = run.hero ? `${heroes[run.hero] ?? run.hero} · 十胜推荐` : "十胜推荐";
}

function notifyReady() {
  if (!native) return;
  requestAnimationFrame(() => requestAnimationFrame(() => {
    native.postMessage({ action: "ready" });
  }));
}

globalThis.reopenTenWin = nextRun => {
  if (!core) throw new Error("Ten-win core is not ready");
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
};

updateTitle();

try {
  let runtime, data, cached;
  [runtime, data, catalog, cached] = await Promise.all([
    import("./_framework/dotnet.js").then(({ dotnet }) => dotnet.create()),
    read("./ten-win-builds.json").then(response => response.text()), loadCatalog(),
    native ? read("./cached-ten-win.json").then(response => response.text()).catch(() => null) : null,
  ]);
  rows = new Map(catalog.cards.map(card => [card.id, card]));
  runtime.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
  const assembly = runtime.getConfig().mainAssemblyName;
  const exports = await runtime.getAssemblyExports(assembly);
  await runtime.runMain(assembly, []);
  core = exports.BazaarCatalog.Program;
  const templateSizes = Object.fromEntries(catalog.cards.filter(card => card.type === "Item")
    .map(card => [card.id, card.size]));
  corpus = JSON.parse(core.OpenTenWin(data, JSON.stringify(run), JSON.stringify(templateSizes)));
  if (cached) {
    try {
      const updated = core.RefreshTenWin(cached);
      if (updated) corpus = JSON.parse(updated);
    } catch {
      // A stale-format cache can be left behind by another build.
    }
  }
  $("library-status").textContent = "阵容库已就绪";
  $("cycle-region").disabled = false;
  $("include-tiny").disabled = false;
  $("refresh-library").disabled = false;
  renderInventory();
  match();
  notifyReady();
} catch (error) {
  $("library-status").textContent = "阵容库未加载";
  $("guidance").textContent = "十胜推荐加载失败，请关闭后重试。";
  notifyReady();
  console.error(error);
}
