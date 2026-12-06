import { dotnet } from "./_framework/dotnet.js";
import { cardArt } from "./card-art.mjs";
import { catalogRevision, liveCatalog, readCurrentCatalog } from "./catalog-data.mjs";

const $ = id => document.getElementById(id);
const native = globalThis.webkit?.messageHandlers.catalog;
const run = globalThis.tenWinRun ?? { hero: null, board: [], stash: [], shop: [] };
const regions = { board: "棋盘", stash: "仓库", shop: "商店" };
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
  const element = make(candidate ? "button" : "div", `ten-win-card ${size.toLowerCase()}`);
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
  if (card.enchantment) label.append(make("small", "card-enchantment", catalog.labels[card.enchantment] ?? card.enchantment));
  element.append(cardArt({ ...definition, badge: undefined, type: "Item", size, tier, name }, true, missingLiveArt), label);
  return element;
}

function renderCards(target, cards, candidate, preserveSlots) {
  let nextSlot = 0;
  const elements = cards.map(card => {
    const element = itemCard(card, candidate);
    if (preserveSlots && Number.isInteger(card.slot) && card.slot >= nextSlot && card.slot < 10) {
      const gap = card.slot - nextSlot;
      const size = card.size ?? rows.get(card.id)?.size;
      element.style.setProperty("--empty-slots", gap);
      nextSlot = card.slot + Math.max(1, sizes.indexOf(size));
    }
    return element;
  });
  target.replaceChildren(...elements);
  target.parentElement.scrollLeft = 0;
}

function renderSelection() {
  for (const button of $("candidates").querySelectorAll("button"))
    button.setAttribute("aria-pressed", String(selected.has(button.dataset.item)));
  for (const button of document.querySelectorAll(".ten-win-tabs button")) {
    const key = button.dataset.region;
    const count = run[key].length;
    const picked = run[key].filter(card => selected.has(card.id)).length;
    button.textContent = picked ? `${regions[key]} ${picked}/${count}` : `${regions[key]} (${count})`;
  }
}

function renderInventory() {
  for (const button of document.querySelectorAll(".ten-win-tabs button"))
    button.setAttribute("aria-pressed", String(button.dataset.region === region));
  const entries = run[region];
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
    "手选命中": `${current.hits} / ${selected.size}`,
    "十胜率": stats.tenWinRateBps == null ? "—" : `${stats.tenWinRateBps / 100}%`,
    "十胜 / 总局": `${stats.tenWinRunCount} / ${stats.completedRunCount}`,
    "终局天数 P75": stats.p75TenWinFinalDay == null ? "—" : `D${stats.p75TenWinFinalDay}`,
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
  matches = JSON.parse(core.MatchTenWin(JSON.stringify(ids)));
  renderBuild();
  native?.postMessage({ action: "tenWinQuery", query: { selected: ids, matches, corpus, region } });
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

$("close").addEventListener("click", () => native?.postMessage({ action: "close" }));
document.addEventListener("keydown", event => { if (event.key === "Escape") $("close").click(); });
$("previous").addEventListener("click", () => browse(-1));
$("next").addEventListener("click", () => browse(1));
if (run.hero) $("title").textContent = `${heroes[run.hero] ?? run.hero} · 十胜推荐`;

try {
  let runtime, data;
  [runtime, data, catalog] = await Promise.all([
    dotnet.create(), read("./ten-win-builds.json").then(response => response.text()), loadCatalog(),
  ]);
  rows = new Map(catalog.cards.map(card => [card.id, card]));
  runtime.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
  const assembly = runtime.getConfig().mainAssemblyName;
  const exports = await runtime.getAssemblyExports(assembly);
  await runtime.runMain(assembly, []);
  corpus = JSON.parse(exports.BazaarCatalog.Program.OpenTenWin(data, JSON.stringify(run)));
  core = exports.BazaarCatalog.Program;
  for (const key of Object.keys(regions)) {
    const button = make("button", "plate");
    button.type = "button";
    button.dataset.region = key;
    button.addEventListener("click", () => {
      region = key;
      renderInventory();
    });
    document.querySelector(".ten-win-tabs").append(button);
  }
  renderInventory();
  match();
} catch (error) {
  $("guidance").textContent = "十胜推荐加载失败，请关闭后重试。";
  console.error(error);
} finally {
  native?.postMessage({ action: "ready" });
}
