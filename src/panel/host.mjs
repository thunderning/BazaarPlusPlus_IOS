import { createHistoryPanel } from "./history-panel.mjs";
import { startCore } from "./core-runtime.mjs";
import { createCatalogPanel } from "./catalog-panel.mjs";
import { createEncounterClient } from "./encounter-client.mjs";
import { createTenWinPanel } from "./ten-win-panel.mjs";

const catalogRoot = document.getElementById("catalog-root");
const tenWinRoot = document.getElementById("ten-win-root");
const native = globalThis.webkit?.messageHandlers?.catalog;

let fullCatalog;
let slimCatalog;
let seedMeta;

const sharedCatalog = {
  getFull: () => fullCatalog,
  getAny: () => fullCatalog ?? slimCatalog,
  getSeedMeta: () => seedMeta,
  setSeedMeta: meta => { seedMeta = meta; },
  setFull: data => {
    fullCatalog = data;
    slimCatalog = undefined;
  },
  setSlim: data => {
    if (!fullCatalog) slimCatalog = data;
  },
  clear: () => {
    fullCatalog = undefined;
    slimCatalog = undefined;
    seedMeta = undefined;
  },
};

const getCore = () => startCore();
const encounterClient = createEncounterClient(() => getCore().then(result => result.core));
encounterClient.installGlobals(globalThis);

const catalogPanel = createCatalogPanel({
  root: catalogRoot,
  getCore,
  sharedCatalog,
  native,
  standalone: false,
});

const tenWinPanel = createTenWinPanel({
  root: tenWinRoot,
  getCore,
  sharedCatalog,
  native,
});

const historyRoot = document.getElementById("history-root");
const historyPanel = createHistoryPanel(historyRoot, native, sharedCatalog, getCore);
globalThis.dismissHistoryCard = historyPanel.dismissCard;
globalThis.openHistory = async ({ nativeClose = false, replayFocus } = {}) => {
  historyRoot.classList.toggle("native-close", nativeClose);
  catalogPanel.hide();
  catalogRoot.hidden = tenWinRoot.hidden = true;
  document.documentElement.className = "history-page";
  await historyPanel.open(replayFocus);
  // The host has already put the web view behind its opaque loading cover.
  if (nativeClose) await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
};

globalThis.ensureEncounters = () => encounterClient.ensureLoaded();

globalThis.openCatalog = async hero => {
  historyPanel.hide();
  tenWinRoot.hidden = true;
  document.documentElement.className = "catalog-page";
  catalogRoot.hidden = false;
  return catalogPanel.open(hero);
};

globalThis.openTenWin = async run => {
  historyPanel.hide();
  catalogPanel.hide();
  catalogRoot.hidden = true;
  document.documentElement.className = "ten-win-page";
  tenWinRoot.hidden = false;
  return tenWinPanel.open(run);
};

globalThis.hidePanels = () => {
  historyPanel.hide();
  catalogPanel.hide();
  catalogRoot.hidden = true;
  tenWinRoot.hidden = true;
};

globalThis.trimMemory = async (mode = "inRun") => {
  historyPanel.hide();
  catalogPanel.evict();
  tenWinPanel.evict();
  catalogRoot.hidden = true;
  tenWinRoot.hidden = true;
  sharedCatalog.clear();
  if (mode === "lobby") await encounterClient.clear();
};

// Warm only the shared .NET WASM runtime; data bundles load strictly on demand.
native?.postMessage({ action: "hostReady" });
void getCore().catch(() => {});
