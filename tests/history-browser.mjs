// Run against a prepared host.html with playwright-core on the Node module path.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { join } from "node:path";
const { chromium } = createRequire(import.meta.url)("playwright-core");
const [url, executablePath, output] = process.argv.slice(2);
const browser = await chromium.launch({ executablePath });
try {
  const page = await browser.newPage({ viewport: { width: 932, height: 430 } });
  page.setDefaultTimeout(3000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  await page.addInitScript(() => {
    window.runs = [];
    window.webkit = { messageHandlers: {
      catalog: { postMessage(msg) { if (msg.action === "close") window.hidePanels(); } },
      history: { async postMessage({ action, id }) {
        if (window.failure) throw Error("read failed");
        if (action === "list") {
          if (window.holdList) await new Promise(resolve => { window.resumeList = resolve; });
          return { runs: window.runs };
        }
        if (action === "clear") {
          window.runs = [];
          return true;
        }
        if (action === "detail") {
          if (window.hold && id === "0") await new Promise(resolve => { window.resume = resolve; });
          const small = { id: "0022c409-c839-41e8-8022-65a407457dfe", size: "Small", tier: "Gold" };
          const cards = {
            board: [{ ...small, slot: 0 }, { ...small, slot: 1, enchantment: "Icy" },
              { id: "8f18974c-eef9-4e82-a2d2-7f4e7c67daf8", size: "Small", tier: "Bronze", slot: 2, enchantment: "Toxic" },
              { id: "012658f4-b289-4f10-917c-a9a1f3f9ca03", size: "Large", tier: "Diamond", slot: 4 },
              { id: "021639c0-4a9c-49d8-8254-6376994823e2", size: "Medium", tier: "Bronze", slot: 7 }],
            skills: [{ id: "0012231c-bc8a-4367-a652-378440652e11", tier: "Gold" }],
          };
          const { day, time } = window.runs.find(run => run.id === id);
          return { latest: { time, cards }, battles: id === "1" ? [] : [
            { day: day - 1, time: time - 300000, result: "unknown", cards: {} },
            { day, time, result: "win", cards },
          ] };
        }
        throw Error("unexpected request");
      } },
    } };
  });
  await page.goto(url);
  const root = page.locator("#history-root");
  const close = root.locator("#history-close");
  const openUnderCover = () => page.evaluate(() => window.openHistory({ nativeClose: true }));
  await page.evaluate(() => { window.holdList = true; });
  const cold = openUnderCover();
  await root.getByText("正在读取本机记录…").waitFor();
  const closeSlot = () => close.evaluate(element => {
    const { x, y, width, height } = element.getBoundingClientRect();
    return { x, y, width, height, visibility: getComputedStyle(element).visibility };
  });
  const pending = await closeSlot();
  await page.evaluate(() => { window.holdList = false; window.resumeList(); });
  await cold;
  const ready = await closeSlot();
  assert.deepEqual({ pending, ready }, {
    pending: { x: 876, y: 8, width: 44, height: 44, visibility: "hidden" },
    ready: { x: 876, y: 8, width: 44, height: 44, visibility: "hidden" },
  }, "UIKit owns the history close slot from loading until dismissal");
  await page.evaluate(() => window.hidePanels());
  const frames = await page.evaluate(async () => {
    let ticks = 0;
    const count = () => { if (++ticks < 2) requestAnimationFrame(count); };
    requestAnimationFrame(count);
    await window.openHistory({ nativeClose: true });
    return ticks;
  });
  assert.equal(frames, 2, "Keep the native cover through two frames of the prepared page");
  assert.deepEqual(await closeSlot(), ready);
  // Exercise the WebKit-facing CSS contract with synthetic iPhone insets.
  const cdp = await page.context().newCDPSession(page);
  for (const [width, height, top, right, bottom, left] of [
    [932, 430, 0, 59, 21, 59], [667, 320, 0, 0, 0, 0], [393, 852, 59, 0, 34, 0],
  ]) {
    await page.setViewportSize({ width, height });
    await cdp.send("Emulation.setSafeAreaInsetsOverride", { insets: { top, right, bottom, left } });
    const x = width - Math.max(12, right) - 44;
    const y = Math.max(8, top);
    assert.deepEqual(await closeSlot(), { x, y, width: 44, height: 44, visibility: "hidden" });
    assert.equal(await page.evaluate(([x, y]) => !!document.elementFromPoint(x, y)?.closest("button"),
      [x + 22, y + 22]), false);
  }
  await cdp.send("Emulation.setSafeAreaInsetsOverride", { insets: {} });
  await cdp.detach();
  await page.setViewportSize({ width: 932, height: 430 });
  await page.evaluate(() => window.hidePanels());
  await page.evaluate(() => window.openHistory());
  await root.getByText("暂无本机对局").waitFor();
  await root.getByRole("button", { name: "关闭" }).click();
  assert.equal(await root.isVisible(), false);
  await page.evaluate(() => {
    window.runs = Array.from({ length: 8 }, (_, i) => ({
      id: String(i), time: 1783803000000 - i * 3600000, hero: i % 2 ? "Dooley" : "Vanessa",
      day: 12 - i, finished: i !== 1, wins: 10 - i, losses: 2, count: i === 1 ? 0 : 2,
    }));
    return window.openHistory();
  });
  await root.getByText("1–6 / 8").waitFor();
  await root.getByRole("button", { name: "较早" }).click();
  await root.getByText("7–8 / 8").waitFor();
  await root.getByLabel("英雄筛选").selectOption("Dooley");
  await root.getByText("1–4 / 4").waitFor();
  await root.getByText("未确认结束").first().waitFor();
  await root.getByLabel("英雄筛选").selectOption("");
  await root.getByText("对手数据未采集").waitFor();
  await root.getByText("枯萎之怒").waitFor();
  assert.equal(await root.getByText("鹰之护符").count(), 2);
  await root.getByText("灼烧梭鱼").click();
  assert.equal(await root.locator(".history-inspect").textContent(), "灼烧梭鱼 · 青铜 · 毒素");
  await root.getByText("鹰之护符").nth(1).click();
  assert.equal(await root.locator(".history-inspect").textContent(), "鹰之护符 · 黄金 · 寒冰");
  await page.screenshot({ path: join(output, "history.png") });
  await root.getByRole("button", { name: /第 11 天.*未确认/ }).last().click();
  await root.getByText("棋盘未采集").waitFor();
  await root.getByText("技能未采集").waitFor();
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.getByText(/最后一次本方阵容/).waitFor();
  await page.setViewportSize({ width: 667, height: 320 });
  const first = root.getByRole("button", { name: /瓦内莎/ }).first();
  await first.click();
  await root.getByText("鹰之护符").first().click();
  await root.getByText("鹰之护符 · 黄金").waitFor();
  await root.getByRole("button", { name: "返回列表" }).click();
  await first.waitFor();
  await page.screenshot({ path: join(output, "history-list.png") });
  await first.click();
  await root.getByText("枯萎之怒").waitFor();
  await page.screenshot({ path: join(output, "history-detail.png") });
  await root.getByRole("button", { name: "返回列表" }).click();
  await page.evaluate(() => { window.hold = true; });
  await first.click();
  await root.getByRole("button", { name: "返回列表" }).click();
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.getByText(/最后一次本方阵容/).waitFor();
  await page.evaluate(() => { window.resume(); });
  await root.getByText(/最后一次本方阵容/).waitFor();
  await root.getByRole("button", { name: "返回列表" }).click();
  await root.getByRole("button", { name: "清除记录" }).click();
  await root.getByRole("button", { name: "取消" }).click();
  await first.waitFor();
  await root.getByRole("button", { name: "清除记录" }).click();
  await root.getByRole("button", { name: "确认清除" }).click();
  await root.getByText("暂无本机对局").waitFor();
  await page.evaluate(() => { window.failure = true; });
  await openUnderCover();
  const smallSlot = await closeSlot();
  assert.deepEqual(smallSlot, { ...ready, x: 611 });
  await page.evaluate(() => { window.failure = false; });
  await root.getByRole("button", { name: "重试" }).click();
  await root.getByText("暂无本机对局").waitFor();
  assert.deepEqual(await closeSlot(), smallSlot);
  await page.evaluate(() => {
    window.hold = false;
    window.runs = [{ id: "1", time: 1783803000000, day: 5, hero: "Dooley", finished: true }];
    return window.openHistory();
  });
  await root.getByText("胜负未知").waitFor();
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.getByText(/杜利 · 第 5 天/).waitFor();
  await page.evaluate(() => window.openCatalog("Vanessa"));
  assert.equal(await root.isVisible(), false);
  await page.locator("#catalog-root .card").first().waitFor({ timeout: 15000 });
  assert.equal(await page.locator("#catalog-root #close").textContent(), "返回");
  async function inspectSharedCatalog(expected = "毒素") {
    await openUnderCover();
    assert.equal(await page.locator("#catalog-root, #ten-win-root").filter({ visible: true }).count(), 0);
    assert.deepEqual(await closeSlot(), smallSlot);
    await root.getByRole("button", { name: /杜利/ }).first().click();
    await root.getByText(/最后一次本方阵容/).waitFor();
    assert.deepEqual(await closeSlot(), smallSlot);
    const card = root.locator(".history-board .history-card").nth(2);
    assert.equal(await card.textContent(), "灼烧梭鱼");
    await card.click();
    assert.equal(await root.locator(".history-inspect").textContent(), `灼烧梭鱼 · 青铜 · ${expected}`);
  }
  await inspectSharedCatalog(); // Full catalog, latest snapshot without battles.
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openTenWin({ hero: "Vanessa", board: [], stash: [], shop: [] }));
  assert.equal(await page.locator("#ten-win-root").isVisible(), true);
  assert.equal(await page.locator("#ten-win-close").textContent(), "×");
  await inspectSharedCatalog(); // Slim ten-win catalog.

  // A newer catalog can rename an enchantment and lack an older template.
  await page.evaluate(() => window.trimMemory("lobby"));
  const live = await page.evaluate(async () => {
    const seed = await (await fetch("catalog.json")).json();
    const row = seed.cards.find(card => card.name === "灼烧梭鱼");
    return {
      templates: [{ $type: "TCardItem", Id: row.id.toUpperCase(), InternalName: row.name, Type: row.type,
        Size: row.size, ArtKey: row.artKey, StartingTier: row.tier, Tiers: { Bronze: {} } }],
      translations: { [seed.labelKeys.Toxic]: "Venimeux" },
    };
  });
  await page.route("**/current-catalog.json", route => route.fulfill({
    headers: { ETag: '"history-live"' }, json: live,
  }));
  await page.evaluate(() => window.openTenWin({ hero: "Vanessa", board: [], stash: [], shop: [] }));
  await inspectSharedCatalog("Venimeux");
  await root.locator(".history-board .history-card").nth(1).click();
  assert.equal(await root.locator(".history-inspect").textContent(),
    "0022c409-c839-41e8-8022-65a407457dfe · 黄金 · 寒冰");
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openHistory());
  assert.equal(await page.locator("#ten-win-root").isVisible(), false);
  await root.getByText("胜负未知").waitFor();
  await page.route("**/catalog.json", route => route.abort());
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openHistory());
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.locator(".history-board .history-card").nth(2).click();
  assert.equal(await root.locator(".history-inspect").textContent(),
    "8f18974c-eef9-4e82-a2d2-7f4e7c67daf8 · 青铜 · 剧毒"); // Catalog default when no data are available.
  // Reload the actual host document, then dismiss during a pending history read.
  await page.reload();
  await page.evaluate(() => { window.holdList = true; });
  const delayed = openUnderCover();
  await root.getByText("正在读取本机记录…").waitFor();
  assert.deepEqual(await closeSlot(), smallSlot);
  await page.evaluate(() => { window.hidePanels(); window.holdList = false; window.resumeList(); });
  await delayed;
  assert.equal(await root.isVisible(), false);
  await openUnderCover();
  assert.deepEqual(await closeSlot(), smallSlot);
  assert.deepEqual(errors, []);
  console.log("History browser tests passed");
} finally {
  await browser.close();
}
