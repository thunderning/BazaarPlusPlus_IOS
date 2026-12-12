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
          const cards = window.testCards ?? {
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
  const inspection = root.getByRole("region", { name: "卡牌详情" });
  const returnToBattle = root.getByRole("button", { name: "返回阵容" });
  async function checkPreview(name, tier, enchantment = "") {
    await inspection.getByRole("heading", { name, exact: true }).waitFor();
    await inspection.getByText(tier, { exact: true }).waitFor();
    if (enchantment) await inspection.getByText(enchantment, { exact: true }).waitFor();
    assert.equal(await root.getByRole("button", { name: "清除记录" }).isVisible(), false);
    await returnToBattle.click();
    assert.equal(await inspection.isVisible(), false);
  }
  await root.getByText("灼烧梭鱼").click();
  await inspection.waitFor();
  assert.match(await inspection.locator(".frame").getAttribute("src"), /frame-Bronze-Small.webp$/);
  assert.ok((await inspection.locator(".art").boundingBox()).height > 200);
  await inspection.getByText("造成3灼烧").waitFor();
  await inspection.getByText("造成剧毒，等量于此物品灼烧").waitFor();
  await inspection.getByText("冷却 3 秒").waitFor();
  await inspection.getByText("弹药 1").waitFor();
  await inspection.getByText(/图鉴参考.*实战/).waitFor();
  assert.equal(await inspection.getByText("毒素", { exact: true }).evaluate(node => node.style.color), "rgb(14, 190, 78)");
  await inspection.locator('img[src$="tooltip-Burn.webp"]').first().waitFor();
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  await page.screenshot({ path: join(output, "inspection-wide.png") });
  await checkPreview("灼烧梭鱼", "青铜", "毒素");
  await root.getByText("鹰之护符").nth(1).click();
  await inspection.getByText(/永久获得10%暴击率/).waitFor();
  await inspection.getByText(/冻结物品获得0.1冻结持续时间/).waitFor();
  assert.doesNotMatch(await inspection.innerText(), /永久获得(5|20)%暴击率/);
  await page.setViewportSize({ width: 393, height: 852 });
  await checkPreview("鹰之护符", "黄金", "寒冰");
  assert.ok(await root.getByText("枯萎之怒").isVisible(), "Rotation should preserve the inspected lineup");
  await page.setViewportSize({ width: 932, height: 430 });
  await root.getByText("枯萎之怒").click();
  await inspection.getByText(/己方物品获得9剧毒/).waitFor();
  assert.equal(await inspection.locator(".Skill").count(), 1);
  await inspection.locator(".art").click();
  assert.equal(await inspection.isVisible(), false);
  await root.getByText("耗尽装置").click();
  await inspection.getByText("暂无对应品阶的图鉴资料").waitFor();
  assert.doesNotMatch(await inspection.innerText(), /停止运转/);
  await returnToBattle.click();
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
  await inspection.getByText(/永久获得10%暴击率/).waitFor();
  assert.doesNotMatch(await inspection.innerText(), /附魔/);
  await checkPreview("鹰之护符", "黄金");
  await root.getByRole("button", { name: "返回列表" }).click();
  await first.waitFor();
  await page.screenshot({ path: join(output, "history-list.png") });
  await first.click();
  await root.getByText("枯萎之怒").waitFor();
  await page.screenshot({ path: join(output, "history-detail.png") });
  await root.getByText("冰淇淋车").click();
  await inspection.getByText("冷却 7 秒").waitFor();
  assert.match(await inspection.locator(".frame").getAttribute("src"), /frame-Diamond-Large.webp$/);
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  await page.screenshot({ path: join(output, "inspection-narrow.png") });
  await page.setViewportSize({ width: 393, height: 852 });
  const picture = await inspection.locator(".art").boundingBox();
  const text = await inspection.locator(".detail-body").boundingBox();
  assert.ok(picture.y + picture.height < text.y && text.x + text.width <= 393);
  await page.screenshot({ path: join(output, "inspection-portrait.png") });
  await returnToBattle.click();
  await page.setViewportSize({ width: 667, height: 320 });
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
  await page.evaluate(() => {
    window.testCards = { board: [
      { id: "004cb876-1ed2-4a4b-88d4-475cea76a03d", tier: "Diamond", enchantment: " restorative " },
      { id: "0022c409-c839-41e8-8022-65a407457dfe" },
      { id: "8f18974c-eef9-4e82-a2d2-7f4e7c67daf8", tier: "Bronze", size: "Small", enchantment: "Unknown" },
    ] };
  });
  const dooley = root.getByRole("button", { name: /杜利/ }).first();
  await root.getByRole("button", { name: "返回列表" }).click();
  await dooley.click();
  await root.getByText("航空胶水").click();
  await inspection.getByText(/该物品获得32治疗/).waitFor();
  assert.doesNotMatch(await inspection.innerText(), /获得(8|16|24)治疗/);
  assert.equal(await inspection.locator('img[src$="frame-Diamond-Small.webp"]').count(), 1);
  await returnToBattle.click();
  await root.getByText("鹰之护符").click();
  await inspection.getByText("品阶未知").waitFor();
  assert.equal(await inspection.locator(".image").count(), 1);
  assert.equal(await inspection.locator(".frame, .stats, .effect").count(), 0);
  await returnToBattle.click();
  await root.getByText("灼烧梭鱼").click();
  await inspection.getByText("暂无对应附魔说明").waitFor();
  await inspection.getByText("Unknown").waitFor();
  await page.evaluate(() => { delete window.testCards; });
  await page.evaluate(() => window.openCatalog("Vanessa"));
  assert.equal(await root.isVisible(), false);
  await page.locator("#catalog-root .card").first().waitFor({ timeout: 15000 });
  assert.equal(await page.locator("#catalog-root #close").textContent(), "返回");
  let resumeLive;
  async function inspectSharedCatalog(expected = "毒素") {
    await openUnderCover();
    assert.equal(await page.locator("#catalog-root, #ten-win-root").filter({ visible: true }).count(), 0);
    assert.deepEqual(await closeSlot(), smallSlot);
    await root.getByRole("button", { name: /杜利/ }).first().click();
    await root.getByText(/最后一次本方阵容/).waitFor();
    assert.deepEqual(await closeSlot(), smallSlot);
    const card = root.locator(".history-board .history-card").nth(2);
    await card.getByText("灼烧梭鱼", { exact: true }).waitFor();
    await card.click();
    assert.deepEqual(await closeSlot(), smallSlot);
    if (expected === "毒素") await inspection.getByText("造成3灼烧").waitFor();
    else {
      await inspection.getByText("正在读取图鉴…").waitFor();
      await returnToBattle.click();
      await root.locator(".history-board .history-card").nth(0).click();
      await inspection.getByText("未知卡牌").waitFor();
      resumeLive();
      await checkPreview("未知卡牌", "黄金");
      await card.click();
      await inspection.getByText("本地目录尾行").waitFor();
      await inspection.getByText("暂无卡图").waitFor();
      assert.equal(await inspection.count(), 1);
      assert.equal(await inspection.locator("script, img[src='bad']").count(), 0);
      assert.equal(await inspection.getByText("本地目录开头", { exact: true }).evaluate(el => el.style.color), "rgb(170, 187, 204)");
      const body = inspection.locator(".detail-body");
      assert.ok(await body.evaluate(el => el.scrollHeight > el.clientHeight && el.scrollWidth === el.clientWidth));
      await body.evaluate(el => { el.scrollTop = el.scrollHeight; });
      assert.ok(await body.evaluate(el => el.scrollTop > 0));
      assert.doesNotMatch(await inspection.innerText(), /造成3灼烧/);
    }
    await checkPreview("灼烧梭鱼", "青铜", expected);
  }
  await inspectSharedCatalog(); // Full catalog, latest snapshot without battles.
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openTenWin({ hero: "Vanessa", board: [], stash: [], shop: [] }));
  assert.equal(await page.locator("#ten-win-root").isVisible(), true);
  assert.equal(await page.locator("#ten-win-close").textContent(), "×");
  await inspectSharedCatalog(); // Slim ten-win catalog.

  // A failed second read must not discard names or artwork that ten-win already has.
  await page.evaluate(() => window.hidePanels());
  await page.route("**/catalog.json", route => route.abort());
  await openUnderCover();
  await dooley.click();
  await root.getByText("灼烧梭鱼").click();
  await inspection.getByText("暂无对应品阶的图鉴资料").waitFor();
  await checkPreview("灼烧梭鱼", "青铜", "毒素");
  await page.unroute("**/catalog.json");

  // A newer catalog can rename an enchantment and lack an older template.
  await page.evaluate(() => window.trimMemory("lobby"));
  const live = await page.evaluate(async () => {
    const seed = await (await fetch("catalog.json")).json();
    const row = seed.cards.find(card => card.name === "灼烧梭鱼");
    return {
      templates: [{ $type: "TCardItem", Id: row.id.toUpperCase(), InternalName: row.name, Type: row.type,
        Size: row.size, ArtKey: "fixture-missing-art", StartingTier: row.tier, Tiers: { Bronze: {} },
        Localization: { Tooltips: [
          { Content: { Text: '<color=#aabbcc>本地目录开头</color><img src="bad">' } },
          { Content: { Text: "较长的图鉴说明".repeat(65) } },
          { Content: { Text: "本地目录尾行" } },
        ] } }],
      translations: { [seed.labelKeys.Toxic]: "Venimeux" },
    };
  });
  const paused = new Promise(resolve => { resumeLive = resolve; });
  let liveRequests = 0;
  await page.route("**/current-catalog.json", async route => {
    if (++liveRequests === 2) await paused;
    await route.fulfill({ headers: { ETag: '"history-live"' }, json: live });
  });
  await page.evaluate(() => window.openTenWin({ hero: "Vanessa", board: [], stash: [], shop: [] }));
  await inspectSharedCatalog("Venimeux");
  assert.equal(liveRequests, 2, "Use one local snapshot across multiple taps");
  await root.locator(".history-board .history-card").nth(1).click();
  await inspection.getByText("0022c409-c839-41e8-8022-65a407457dfe").waitFor();
  assert.equal(await inspection.locator(".detail-body").evaluate(el => el.scrollTop), 0);
  await checkPreview("未知卡牌", "黄金", "寒冰");
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openHistory());
  assert.equal(await page.locator("#ten-win-root").isVisible(), false);
  await root.getByText("胜负未知").waitFor();
  await page.route("**/catalog.json", route => route.abort());
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openHistory());
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.locator(".history-board .history-card").nth(2).click();
  await inspection.getByText("8f18974c-eef9-4e82-a2d2-7f4e7c67daf8").waitFor();
  await checkPreview("未知卡牌", "青铜", "剧毒"); // Catalog default when no data are available.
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
