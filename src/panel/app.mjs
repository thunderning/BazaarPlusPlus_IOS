import { startCore } from "./core-runtime.mjs";
import { createCatalogPanel } from "./catalog-panel.mjs";

const panel = createCatalogPanel({
  root: document,
  closedBar: document.getElementById("closed"),
  getCore: startCore,
  standalone: true,
});

globalThis.__catalogReady = true;
globalThis.reopenCatalog = () => {
  void panel.open();
};
document.getElementById("open")?.addEventListener("click", () => {
  if (panel.isInitialized()) globalThis.reopenCatalog();
});

try {
  const count = await panel.open();
  console.info("BazaarPlusPlus shared Core catalog active", count);
} catch (error) {
  console.error(error);
}
