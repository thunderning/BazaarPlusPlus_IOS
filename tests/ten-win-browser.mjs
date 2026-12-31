// node tests/ten-win-browser.mjs <prepared panel base URL> <Chromium executable>
import assert from "node:assert/strict";
import { createRequire } from "node:module";
const { chromium } = createRequire(import.meta.url)("playwright-core");
const [base, executablePath] = process.argv.slice(2);
const corpus = await (await fetch(new URL("ten-win-builds.json", base))).json();
const ids = [...new Set(corpus.heroes.Vanessa.builds[0][0])].map(i => corpus.cards[i]);
const run = { hero: "Vanessa", board: [{ id: ids[0], slot: 1 }],
  stash: [{ id: ids[1], slot: 4 }], shop: [{ id: ids[2] }] };
const browser = await chromium.launch({ executablePath });
try {
  for (const host of [false, true]) {
    const page = await browser.newPage({ viewport: { width: host ? 932 : 568, height: host ? 430 : 320 }, hasTouch: true });
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.addInitScript(run => { window.tenWinRun = run; }, run);
    await page.goto(new URL(host ? "host.html" : "ten-win.html", base).href);
    const open = state => page.evaluate(state => (window.openTenWin ?? window.reopenTenWin)(state), state);
    if (host) await open(run);
    const tabs = page.locator("#region-tabs button");
    await page.locator('#region-board[aria-selected="true"]').waitFor();
    assert.deepEqual(await tabs.allTextContents(), ["棋盘 (1)", "仓库 (1)", "商店 (1)"]);
    const card = page.locator("#candidates button");
    const selected = () => page.locator('#region-tabs [aria-selected="true"]').allTextContents();
    const rank = () => page.locator("#rank").textContent();
    await card.tap();
    await page.locator("#build .ten-win-card").first().waitFor();
    if (await page.locator("#next").isEnabled()) await page.locator("#next").tap();
    const before = await rank();
    for (const i of [1, 2, 0]) {
      const tab = tabs.nth(i);
      const box = await tab.boundingBox();
      assert(box.width >= 44 && box.height >= 44 && box.x + box.width <= page.viewportSize().width);
      await tab.tap();
      assert.deepEqual(await selected(), [await tab.textContent()]);
      assert.equal(await rank(), before);
      assert.equal(await card.getAttribute("data-item"), ids[i]);
      assert.equal(await card.getAttribute("aria-pressed"), String(i === 0));
      assert.equal(await page.locator("#candidates").evaluate(el => el.classList.contains("positioned")), i !== 2);
    }
    await tabs.nth(1).tap();
    await card.tap();
    assert.equal(await page.locator("#region-selection").textContent(), "共选 2 件");
    await tabs.nth(2).tap();
    await open({ ...run, shop: [] });
    assert.deepEqual(await selected(), ["商店 (0)"]);
    assert.equal(await page.locator("#empty-region").innerText(), "商店没有物品");
    await open({ ...run, shop: [], unavailable: ["shop"] });
    assert.equal(await page.locator("#empty-region").innerText(), "暂时无法读取商店");
    await open({ ...run, hero: "Dooley" });
    assert.deepEqual(await selected(), ["棋盘 (1)"]);
    assert.equal(await card.getAttribute("aria-pressed"), "false");
    assert.deepEqual(errors, []);
    console.log(host ? "host tabs passed" : "standalone tabs passed");
    await page.close();
  }
} finally {
  await browser.close();
}
