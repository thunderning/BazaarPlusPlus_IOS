// Run against a prepared host.html with playwright-core on the Node module path.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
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
    window.runs = []; window.favorites = {};
    window.webkit = { messageHandlers: {
      catalog: { postMessage(msg) { if (msg.action === "close") window.hidePanels(); } },
      history: { async postMessage({ action, id, offset, limit, hero, index, note, enabled, code, refresh }) {
        if (window.failure) throw Error("read failed");
        if (action === "closeLayout") { window.layout=arguments[0].layout; return true; }
        if (action === "cancelTooltip") { window.cancelled = true; return {}; }
        if (action === "tooltip") {
          window.lastTooltip = arguments[0];
          const text = window.nativeText;
          if (window.holdTooltip) await new Promise(resolve => { window.releaseTooltip = resolve; });
          if (text === undefined) throw Error("unavailable");
          return text;
        }
        if (action === "nativePlay") {
          window.playRequests = [...(window.playRequests || []), arguments[0]];
          if (window.denyPlayback) return {started:false,reason:"无法确认对局同步状态 · scene=HeroSelectScene state=? trans=false run=false hdl=? sync=? wait=false"};
          return {started:true};
        }
        if (action === "nativePlayCheck") {
          const {run,battle} = arguments[0];
          const available = window.payloads?.includes(run + ":" + battle);
          const reason = window.playBlock || (available ? "" : "暂无回放素材");
          return {allowed:!reason, reason};
        }
        if (action === "probeStatus" && window.probeError) throw Error("unavailable");
        if (action === "probeStatus" && window.holdProbe) {
          await new Promise(resolve => { window.resumeProbe = resolve; });
          return { active: true };
        }
        if (action === "probeStart") window.testing = true;
        if (action === "probeStop" || action === "probeClear") window.testing = false;
        if (action.startsWith("probe")) return {active:!!window.testing};
        if (action === "bazaarDbSite") return window.site = true;
        if (action === "bazaarDbMarkLinked") return {bazaarDbLinked:true};
        if (action === "bazaarDbRedeem") {
          window.code = code;
          return window.outcome;
        }
        if (action === "uploadChoice") window.choice = enabled;
        if (action === "services" || action === "uploadChoice") return { signedIn:!!window.signed, enabled: !!window.choice, available:false, queue:{pending:0,failed:0,done:0,sending:false} };
        if (action === "ghosts") {
          if (window.syncing) window.syncing = ++window.syncCalls < 3;
          const all = window.ghosts || [];
          if (window.pauseGhost) await new Promise(resolve => { window.resumeGhost = resolve; });
          return { signedIn:!!window.ghosts, error:refresh, syncing:window.syncing, available: !!window.ghosts, rows: all.slice(offset,offset+6), total: all.length };
        }
        const key = id + ":" + index;
        if (action === "favorites") {
          const rows = Object.values(window.favorites).reverse();
          return {runs: structuredClone(rows.slice(offset, offset+limit)), total: rows.length, heroes: []};
        }
        if (action === "favorite") {
          const run = window.runs.find(row => row.id === id);
          const data = await this.postMessage({action:"detail", id, offset:0, limit:100});
          window.favorites[key] = {id, index, added:1783803600000, hero:run.hero, battle:data.battles.at(-1-index), note:""};
          return {};
        }
        if (action === "remove") {
          const battle = window.favorites[key]?.battle?.id;
          delete window.favorites[key];
          if (window.payloads && !window.runs.some(run => run.id === id))
            window.payloads = window.payloads.filter(payload => payload !== id + ":" + battle);
          return {};
        }
        if (action === "note") { window.favorites[key].note = note.trim(); return {note:note.trim()}; }
        if (action === "delete") { window.runs = window.runs.filter(row => row.id !== id); return {}; }
        if (action === "list") {
          if (window.holdList) await new Promise(resolve => { window.resumeList = resolve; });
          const rows = window.runs.filter(run => !hero || hero === run.hero);
          if (hero && hero === window.pauseHero) await new Promise(resolve => { window.releaseHero = resolve; });
          return { runs: rows.slice(offset, offset + limit), total: rows.length,
            heroes: [...new Set(window.runs.map(run => run.hero))] };
        }
        if (action === "clear") {
          if (window.payloads) {
            const protectedKeys = Object.values(window.favorites).map(row => row.id + ":" + row.battle.id);
            window.payloads = window.payloads.filter(payload => protectedKeys.includes(payload));
          }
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
          if (window.replayFixture) {
            const battles = Array.from({length:12}, (_, i) => ({
              id:"B"+i, index:11-i, day:i+1, hour:3, time, result:"win", cards,
            }));
            return {total:battles.length, battles:battles.slice(offset,offset+limit)};
          }
          if (window.turret) {
            const board = [{ id:"c984adcc-6a42-4b0b-a964-fd64fd2fdaa7", tier:"Bronze", size:"Medium",
              instanceId:"turret", attributes:{CooldownMax:7000} }];
            return { total:1, battles:[{id:"sample", index:0, day, hour:2, time, result:"loss",
              cards:{board,skills:[]}, trace:{frames:89,events:45},
              opponent:{hero:"Common",rank:"Silver",division:2,rating:1234,cards:{board:[],skills:[]}},
              duringCombat:{time:time+1000,cards:{board,skills:[]},opponent:window.noPlayer ? undefined : {hero:"Mak",cards:{board}}} }] };
          }
          if (window.duel) {
            const pair = (damage, poison, attributes) => ({
              board: cards.board.map((c, index) => ({ ...c, instanceId: "X" + index,
                attributes: index === 0 ? { DamageAmount: damage } : index === 2 ? attributes : {} })),
              skills: [{ ...cards.skills[0], instanceId: "S" + poison, attributes: { PoisonApplyAmount: poison } }],
            });
            // Dense small item on a 932x430 phone. Synthetic stats, including zeroes and raw fields.
            const opponent = { name: "夜航", hero: "Mak", rankSource:"simOpponent", rank: "Silver", division: 1, rating:1200, cards: pair(81,17) };
            opponent.cards.board[3] = {
              id: "d5110378-323c-4af3-93e5-dca3451b3ea8", size: "Small", tier: "Silver", slot: 4,
              state: "Alive", instanceId: "different",
              attributes: { DamageAmount: 32, BurnApplyAmount: 6, Multicast: 1, CritChance: 0, AmmoMax: 2,
                Ammo: 1, CooldownMax: 9000, Haste: 0, Slow: 0, Freeze: 0, FlatCooldownReduction: 0,
                PercentCooldownReduction: 0, Heated: 0, Chilled: 0, Flying: 0, Lifesteal: 0, BuyPrice: 7 },
            };
            opponent.cards.board[1].instanceId = "x1"; // Other frame has X1. Same slot and template.
            opponent.cards.board[1].attributes = { DamageAmount: -7, AmmoMax: 0 };
            opponent.cards.board[1].state = "<img src=bad>";
            if (window.late) return { replayBlock: window.block, total: 1, battles: [{ trace:window.traceSample, index: 0, favorite: !!window.favorites[id + ":0"], note: window.favorites[id + ":0"]?.note, day, hour: 3, time, result: "win",
              opponent: { hero: "Mak", name:"opening", rankSource:"simOpponent", rank:"Legendary", division:0 }, cards, duringCombat: { time: time + 1000, opponent:{...opponent,rating:0}, cards } }] };
            return { total: 1, battles: [{ id:"battle", index:0, day, hour: 3, time, result: "win",
              opponent: window.missingOpeningOpponent ? undefined : opponent, cards: pair(21,13),
              duringCombat: { time: time + 1500, cards: pair(34,15,{ BuyPrice: 19 }),
                opponent: { ...opponent, cards: pair(95,22,{ CooldownMax: 2500, Haste: 1700, BurnApplyAmount: 99 }) } },
            }] };
          }
          const battles = id === "1" ? [] : [
            ...Array.from({ length: 6 }, (_, i) => ({ day: i + 1, time, result: "loss", cards: {} })),
            { day: day - 1, time: time - 300000, result: "unknown", cards: {} },
            { day, time, result: "win", cards },
          ];
          return { latest: { time, cards }, total: battles.length, battles: battles.reverse().slice(offset, offset + limit) };
        }
        throw Error("unexpected request");
      } },
    } };
  });
  await page.goto(url);
  const root = page.locator("#history-root");
  const close = root.locator("#history-close");
  // Run the actual UIKit bridge expression in the bundled host.
  const host = readFileSync(new URL("../src/ios/CoreWebHost.m", import.meta.url), "utf8");
  const nativeBack = async () => {
    const script = host.match(/evaluateJavaScript:@"(globalThis\.dismissHistoryCard\(\))"/)?.[1];
    assert.ok(script, "UIKit must let the live history document consume × first");
    return page.evaluate(script);
  };
  const skills = root.getByRole("button",{name:"技能",exact:true});
  async function checkBattleControls() {
    assert.equal(await root.locator(".phase-switch").count(), 0);
    assert.equal(await root.getByRole("button", { name: /^(开场|战斗中)$/ }).count(), 0);
    assert.ok(await root.locator(".history-actions").isVisible());
  }
  async function openSkills(index) {
    await skills.click();
    await root.locator(".skill-group").nth(index).click();
    await root.locator(".skill-entry").first().waitFor();
  }
  async function dismissInspection() {
    if (await root.locator(".skill-detail").count()) {
      assert.equal(await nativeBack(),true);
      assert.equal(await root.locator(".skill-overlay").count(),1);
    }
    if (await close.isVisible()) await close.click();
    else assert.equal(await nativeBack(), true);
    assert.ok(await root.isVisible());
    assert.equal(await root.locator(".history-inspection").count(), 0);
  }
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
  // Same hero and progress are insufficient to assign old segments to the active run.
  await page.evaluate(() => {
    window.runs = [0, 1, 2].map(i => ({ id: String(i), hero: "Dooley", time: 1783803000000 - i * 60000,
      day: 3, wins: 2, losses: 0, finished: i === 2, current: !i }));
    return window.openHistory();
  });
  assert.equal(await root.locator(".history-run").count(), 3);
  assert.equal(await root.locator(".history-hourglass").count(), 2);
  assert.equal(await root.locator(".history-complete").count(), 1);
  assert.doesNotMatch(await root.locator(".history-runs").innerText(), /当前记录中|未确认结束|独立分段|胜|负/);
  await page.screenshot({ path: join(output, "segments.png") });

  await page.evaluate(() => {
    window.runs.push({...window.runs[0],id:"3"},{...window.runs[0],id:"4"});
    Object.assign(window.runs[3], {mode:"Tournament"});
    Object.assign(window.runs[4], {mode:"Ranked",endRank:{source:"sdk",rank:"Legendary",division:0,rating:160,peakRating:160},ratingDelta:10,isNewPeak:true});
    window.runs.push({...window.runs[4],id:"5",finished:true,current:false,
      endRank:{source:"sdk",rank:"Gold",division:2,rating:0,peakRating:0}});
    window.turret = true;
    Object.assign(window.runs[0], {mode:"Unranked", firstRank:{rank:"123456789",division:123456,rating:42}});
    Object.assign(window.runs[1], {mode:"Ranked", firstRank:{rank:"Silver",division:4,rating:100}});
    Object.assign(window.runs[2], {mode:"Ranked", firstRank:{source:"rankResponse",rank:"Gold",division:999999,rating:999999}});
    return window.openHistory({nativeClose:true});
  });
  await root.locator(".tournament").first().waitFor();
  const gold = root.locator(".history-run:has(.history-rank.Gold)");
  assert.equal(await gold.locator(".mode").textContent(), "排位对局 · 3天");
  assert.doesNotMatch(await gold.locator(".history-rank").getAttribute("aria-label"), /评分/);
  assert.match(await root.locator(".record").first().evaluate(n => n.parentNode.textContent), /160.*[+]10.*★.*赛季最高 160/);
  const turret = root.locator(".history-inspection");
  await root.locator(".history-side").first().getByText("空中炮塔").waitFor();
  assert.doesNotMatch(await root.innerText(), /Common|帧|不可播放|123456|999999|白银|黄金|积分变化|评分/);
  await checkBattleControls();
  await skills.click();
  await root.getByText("技能为空").first().waitFor();
  await nativeBack();
  assert.ok(await root.locator(".history-info").evaluate(n => n.scrollWidth <= n.clientWidth));
  await page.screenshot({path:join(output,"history-clean.png")});
  await root.locator(".history-side").last().getByText("空中炮塔").click();
  await turret.getByText("此物品的冷却时间缩短1秒").waitFor();
  await turret.getByText("冷却 7 秒",{exact:true}).waitFor();
  assert.equal(await turret.getByText("造成15伤害").count(),1);
  assert.doesNotMatch(await turret.innerText(), /1000秒|实录 ·|按实录生成/);
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  await page.screenshot({path:join(output,"turret.png")});
  await dismissInspection();
  await page.evaluate(() => { window.noPlayer = true; return window.openHistory({nativeClose:true}); });
  await root.getByText("未识别玩家英雄").waitFor();
  await root.getByText("对手阵容未确认").waitFor();
  assert.doesNotMatch(await root.innerText(), /Common|白银|1234|帧|不可播放/);
  await page.evaluate(() => { delete window.turret; delete window.noPlayer; });

  // IMG_2554/2555: portable stove, Bronze, 4 s, no ammo. Only UIKit owns ×.
  await page.evaluate(() => {
    window.testCards = { board: [{ id: "92f76490-4845-4d72-a610-7b676821fca9", tier: "Bronze",
      state: "Alive", attributes: { CooldownMax: 4000, BurnApplyAmount: 3, Multicast: 1,
        CritChance: 0, AmmoMax: 0, Ammo: 0, Slow: 0, Freeze: 0, Heated: 0, Chilled: 0 } }] };
    return window.openHistory({ nativeClose: true });
  });
  const stove = root.locator(".history-inspection");
  await root.getByText("便携炉灶").click();
  await stove.getByText("造成3灼烧").waitFor();
  await stove.getByText("减速一件物品1秒").waitFor();
  assert.deepEqual(await stove.locator("button").allTextContents(), []);
  assert.doesNotMatch(await stove.textContent(), /实录属性|未标单位|Alive|弹药|Heated|Chilled/);
  await stove.getByText("冷却 4 秒", { exact: true }).waitFor();
  const phone = await page.context().newCDPSession(page);
  await phone.send("Emulation.setSafeAreaInsetsOverride", { insets: { left: 59, right: 59, bottom: 21 } });
  assert.deepEqual(await closeSlot(), { ...ready, x: 829 });
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  // Chromium captures only web content. UIKit draws the single × in the reserved slot.
  await page.screenshot({ path: join(output, "stove-native-slot.png") });
  await phone.send("Emulation.setSafeAreaInsetsOverride", { insets: {} });
  assert.deepEqual(await closeSlot(), ready);
  await dismissInspection();
  await root.getByText("便携炉灶").waitFor();
  assert.equal(await nativeBack(), false, "Next × exits history");
  await page.evaluate(() => { window.holdProbe = true; });
  await root.getByText("便携炉灶").click();
  await page.waitForFunction(() => !!window.resumeProbe);
  await page.evaluate(() => {
    window.hidePanels();
    window.holdProbe = false;
    window.probeError = true;
    return window.openHistory();
  });
  await root.getByText("便携炉灶").click();
  await stove.getByText("造成3灼烧").waitFor();
  await page.evaluate(() => { window.resumeProbe(); window.probeError = false; });
  assert.equal(await root.getByRole("button",{name:"关闭"}).count(),1);
  assert.equal(await stove.locator(".history-stats").count(), 0);
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  await phone.send("Emulation.setSafeAreaInsetsOverride", { insets: { left: 59, right: 59, bottom: 21 } });
  assert.deepEqual(await closeSlot(), { ...ready, x: 829, visibility: "visible" });
  await page.screenshot({ path: join(output, "stove-web.png") });
  await phone.send("Emulation.setSafeAreaInsetsOverride", { insets: {} });
  await phone.detach();
  await dismissInspection();
  await close.click();
  assert.equal(await root.isVisible(), false);
  await page.evaluate(() => {
    delete window.testCards;
    window.runs = Array.from({ length: 8 }, (_, i) => ({
      id: String(i), time: 1783803000000 - i * 3600000, hero: i % 2 ? "Dooley" : "Vanessa",
      mode: "Ranked", firstRank: { source:"rankResponse", rank: "Gold", division: 2, rating:1200,season:1 }, endRank:{source:"rankResponse",rank:"Gold",division:2,rating:1212,season:1}, ratingDelta: 12, observedDurationMs: 125000,
      day: 12 - i, finished: i !== 1, wins: 10 - i, losses: 2, count: i === 1 ? 0 : 2,
    }));
    window.runs[1].firstRank = {source:"sdk",rank:"Silver",division:3};
    window.runs[2].endRank = {source:"sdk",rank:"Legendary",division:0,rating:1530};
    window.runs[3].endRank = {source:"sdk",rank:"Legendary",division:6}; // Invalid division falls back to firstRank.
    return window.openHistory();
  });
  await root.getByText("第 1-6 局 · 共 8 局").waitFor();
  await root.getByRole("button", { name: "较早", exact: true }).click();
  await root.getByText("第 7-8 局 · 共 8 局").waitFor();
  await root.getByLabel("英雄筛选").selectOption("Dooley");
  await root.getByText("第 1-4 局 · 共 4 局").waitFor();
  await root.locator(".history-hourglass").first().waitFor();
  await root.getByLabel("英雄筛选").selectOption("");
  await page.evaluate(() => { window.pauseHero = "Dooley"; });
  await root.getByLabel("英雄筛选").selectOption("Dooley");
  await root.getByLabel("英雄筛选").selectOption("Vanessa");
  await page.evaluate(() => window.releaseHero());
  await root.getByText("第 1-4 局 · 共 4 局").waitFor();
  assert.equal(await root.locator(".history-run").filter({ hasText: "杜利" }).count(), 0);
  await root.getByLabel("英雄筛选").selectOption("");
  const firstRun = root.locator(".history-run").first();
  await firstRun.getByText("排位对局 · 12天").waitFor();
  assert.equal(await root.locator(".history-result.win").count(), 1);
  assert.equal(await root.locator(".history-result.loss").count(), 4);
  assert.match(await firstRun.locator(".date").innerText(), /^\d{2}\/\d{2} \d{2}:\d{2}$/);
  assert.doesNotMatch(await firstRun.innerText(), /观测|分|秒|评分|黄金|胜|负|◆|⌛/);
  const runs = root.locator(".history-run");
  assert.match(await runs.nth(1).locator(".history-rank.Silver").getAttribute("title"), /^\S+ 3$/);
  assert.match(await runs.nth(2).locator(".history-rank.Legendary").getAttribute("title"), /1530$/);
  assert.equal(await runs.nth(3).locator(".history-rank.Gold").count(), 1);
  assert.equal(await firstRun.locator(".history-rank.Gold svg").count(), 1);
  await root.getByRole("button", { name: "较早场次" }).click();
  await root.locator(".history-fight").first().getByText(/2天/).waitFor();
  await root.getByRole("button", { name: "较新场次" }).click();
  await root.getByText("对手数据未采集").waitFor();
  await skills.waitFor();
  assert.equal(await root.getByText("鹰之护符").count(), 2);
  const inspection = root.getByRole("region", { name: "卡牌详情" });
  async function checkPreview(name, tier, enchantment = "") {
    await inspection.getByRole("heading", { name, exact: true }).waitFor();
    await inspection.getByText(tier, { exact: true }).waitFor();
    if (enchantment) await inspection.getByText(enchantment, { exact: true }).waitFor();
    assert.equal(await root.getByRole("button", { name: "清除记录" }).isVisible(), false);
    await dismissInspection();
    assert.equal(await inspection.isVisible(), false);
  }
  await root.getByText("灼烧梭鱼").click();
  await inspection.waitFor();
  async function measureInspection(label) {
    const geometry = await inspection.evaluate(el => {
      const box = selector => {
        const { x,y,width,height } = el.querySelector(selector).getBoundingClientRect();
        return [x,y,width,height].map(Math.round);
      };
      return { area: box(".history-picture"), art: box(".art"), info: box(".description"),
        text: box(".detail-body:not([hidden])"), title: box("h2") };
    });
    console.log(label, JSON.stringify(geometry));
    return geometry;
  }
  const wide = await measureInspection("wide");
  assert.equal(wide.area[2], 499);
  assert.ok(wide.art[3] >= 364 && wide.text[3] >= 330);
  assert.deepEqual(await closeSlot(), { ...ready, visibility: "visible" });
  assert.equal(await root.getByRole("button",{name:"关闭"}).count(),1);
  await inspection.locator("h2").click();
  assert.ok(await inspection.isVisible());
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
  assert.ok(await skills.isVisible(), "Rotation should preserve the inspected lineup");
  await page.setViewportSize({ width: 932, height: 430 });
  await openSkills(1);
  await inspection.getByText("枯萎之怒").waitFor();
  await inspection.getByText(/己方物品获得9剧毒/).waitFor();
  assert.equal(await inspection.locator(".Skill").count(), 1);
  await dismissInspection();
  assert.equal(await inspection.isVisible(), false);
  await root.getByText("耗尽装置").click();
  await inspection.getByText("暂无对应品阶的图鉴资料").waitFor();
  assert.doesNotMatch(await inspection.innerText(), /停止运转/);
  await dismissInspection();
  await page.screenshot({ path: join(output, "history.png") });
  await root.getByRole("button", { name: /第 11 天.*未确认/ }).last().click();
  await root.getByText("棋盘未采集").waitFor();
  await skills.click();
  await root.getByText("技能未采集").first().waitFor();
  await nativeBack();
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
  await skills.waitFor();
  await page.screenshot({ path: join(output, "history-detail.png") });
  await root.getByText("冰淇淋车").click();
  await inspection.getByText("冷却 7 秒").waitFor();
  assert.match(await inspection.locator(".frame").getAttribute("src"), /frame-Diamond-Large.webp$/);
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  const narrow = await measureInspection("narrow");
  assert.ok(narrow.art[2] >= 315 && narrow.text[3] >= 220);
  await page.screenshot({ path: join(output, "inspection-narrow.png") });
  await page.setViewportSize({ width: 393, height: 852 });
  await measureInspection("portrait");
  const picture = await inspection.locator(".art").boundingBox();
  const text = await inspection.locator(".detail-body:visible").boundingBox();
  assert.ok(picture.y + picture.height < text.y && text.x + text.width <= 393);
  await page.screenshot({ path: join(output, "inspection-portrait.png") });
  await dismissInspection();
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
  await root.getByRole("button", { name: "更多" }).click();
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
  await root.locator(".history-run .history-complete").waitFor();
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
  await dismissInspection();
  await root.getByText("鹰之护符").click();
  await inspection.getByText("品阶未知").waitFor();
  assert.equal(await inspection.locator(".image").count(), 1);
  assert.equal(await inspection.locator(".frame, .stats, .effect").count(), 0);
  await dismissInspection();
  await root.getByText("灼烧梭鱼").click();
  await inspection.getByText("暂无对应附魔说明").waitFor();
  assert.doesNotMatch(await inspection.innerText(), /Unknown/);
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
      await inspection.getByText("正在读取详情…").waitFor();
      await dismissInspection();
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
      const body = inspection.locator(".detail-body:visible");
      assert.ok(await body.evaluate(el => el.scrollHeight > el.clientHeight && el.scrollWidth === el.clientWidth));
      const title = inspection.getByRole("heading", { name: "灼烧梭鱼" });
      const top = (await title.boundingBox()).y;
      await body.evaluate(el => { el.scrollTop = el.scrollHeight; });
      assert.equal((await title.boundingBox()).y, top);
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
  assert.doesNotMatch(await inspection.innerText(), /0022c409-c839-41e8-8022-65a407457dfe/);
  assert.equal(await inspection.locator(".detail-body:visible").evaluate(el => el.scrollTop), 0);
  await checkPreview("未知卡牌", "黄金", "寒冰");
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.unroute("**/current-catalog.json");
  let reads = 0, bundleReads = 0;
  let catalogResponse;
  await page.route("**/catalog.json", route => {
    bundleReads++;
    return route.continue();
  });
  await page.route("**/current-catalog.json", async route => {
    if (++reads !== 2) return route.fulfill(catalogResponse ?? { status: 404 });
    await new Promise(resolve => setTimeout(resolve, 2100));
    const card = { ...live.templates[0], Id: "00BC52FF-CB37-4D7C-8526-BFA77D6FE4DC", InternalName: "和弦轰击枪" };
    const old = { ...live.templates[0], ArtKey: "51cceffadb3791943bfaa9fafaefacd5" };
    await route.fulfill({ headers: { ETag: '"v/1014"' }, json: { templates: [card, old], translations: {} } });
  });
  await page.evaluate(() => window.openHistory());
  assert.equal(await page.locator("#ten-win-root").isVisible(), false);
  await root.locator(".history-run .history-complete").waitFor();
  await dooley.click();
  await root.getByText("灼烧梭鱼", { exact: true }).first().waitFor();
  assert.equal(reads, 1);
  await page.route("**/current-art/**", route => route.request().url().endsWith(live.templates[0].Id.toLowerCase())
    ? route.abort() : route.fulfill({
    contentType: "image/svg+xml", body: '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>',
  }));
  await page.evaluate(async () => {
    await window.trimMemory("inRun");
    window.testCards = { board: [
      { id: "00bc52ff-cb37-4d7c-8526-bfa77d6fe4dc", tier: "Bronze", slot: 0 },
      { id: "8f18974c-eef9-4e82-a2d2-7f4e7c67daf8", tier: "Bronze", slot: 1, enchantment: "Toxic" },
    ] };
    await window.openHistory();
  });
  await dooley.click();
  const fresh = root.locator(".history-card").filter({ hasText: "和弦轰击枪" });
  await fresh.locator('img.loaded[src="current-art/v%2F1014/00bc52ff-cb37-4d7c-8526-bfa77d6fe4dc"]').waitFor({ timeout: 5000 });
  assert.equal(reads, 2);
  assert.equal(bundleReads, 2);
  const oldCard = root.locator(".history-card").filter({ hasText: "灼烧梭鱼" });
  await oldCard.locator('img[src="art/8f18974c-eef9-4e82-a2d2-7f4e7c67daf8.webp"]').waitFor();
  await oldCard.click();
  await checkPreview("灼烧梭鱼", "青铜", "毒素");
  await page.unroute("**/current-art/**");
  await page.evaluate(() => { delete window.testCards; });

  const headers = { ETag: '"invalid-live"' };
  const templates = [{ ...live.templates[0], InternalName: "无效实时目录" }];
  for (catalogResponse of [
    { json: { templates, translations: {} } },
    { headers, json: { translations: {} } },
    { headers, json: { templates } },
    { headers, body: "{" },
    { headers, json: { templates: [], translations: {} } },
    { headers, json: { templates, translations: [] } },
  ]) {
    const before = bundleReads;
    await page.evaluate(async () => {
      await window.trimMemory("inRun");
      await window.openHistory();
    });
    await dooley.click();
    await root.getByText("灼烧梭鱼", { exact: true }).first().waitFor();
    assert.equal(bundleReads, before + 1);
  }
  const afterFallback = bundleReads;
  catalogResponse = { headers: { ETag: '"recovered"' }, json: {
    templates: [{ ...live.templates[0], InternalName: "实时目录已恢复" }], translations: {},
  } };
  await page.evaluate(() => {
    window.hidePanels();
    return window.openHistory();
  });
  await dooley.click();
  await root.getByText("实时目录已恢复", { exact: true }).first().waitFor();
  assert.equal(bundleReads, afterFallback, "Reuse seed metadata from the static fallback");
  catalogResponse = undefined;
  await page.unroute("**/catalog.json");
  await page.route("**/catalog.json", route => route.abort());
  await page.evaluate(() => window.trimMemory("lobby"));
  await page.evaluate(() => window.openHistory());
  await root.getByRole("button", { name: /杜利/ }).first().click();
  await root.locator(".history-board .history-card").nth(2).click();
  assert.doesNotMatch(await inspection.innerText(), /8f18974c-eef9-4e82-a2d2-7f4e7c67daf8/);
  await checkPreview("未知卡牌", "青铜", "剧毒"); // Catalog default when no data are available.
  await page.unroute("**/catalog.json");
  await page.unroute("**/current-catalog.json");
  await page.setViewportSize({ width: 932, height: 430 });
  await page.evaluate(() => {
    window.trimMemory("lobby");
    Object.assign(window.runs[0], { id: "2", mode: "Ranked", observedDurationMs: 1337000,
      firstRank: { source:"rankResponse", rank: "Gold", division: 2, rating:1200,season:1 }, endRank:{source:"rankResponse",rank:"Gold",division:2,rating:1212,season:1}, ratingDelta: 12, wins: 4, losses: 1 });
    window.duel = true;
    return window.openHistory({ nativeClose: true });
  });
  const sides = root.locator(".history-side");
  const enemy = sides.first(), player = sides.last();
  await enemy.getByText(/对手阵容 ·/).waitFor();
  assert.match(await root.locator(".history-fight").first().getAttribute("aria-label"), /第 5 天 · 3 时.*胜利.*夜航.*麦克.*白银 1/s);
  for (const [width, height] of [[932,430],[667,320],[393,852]]) {
    await page.setViewportSize({ width, height });
    if (width === 667) await dooley.click();
    assert.equal(await sides.count(), 2);
    assert.ok((await enemy.boundingBox()).y < (await player.boundingBox()).y);
    for (const side of [enemy, player]) {
      assert.equal(await side.locator(".history-skills").count(), 0);
      assert.equal(await side.locator(".history-board button").count(), 5);
      const card = await side.locator(".history-board button").last().boundingBox();
      assert.ok(card.y + card.height <= height, "Both boards fit on screen");
    }
    assert.ok(await root.evaluate(e => e.scrollWidth === e.clientWidth && e.scrollHeight === e.clientHeight));
    await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-loadout img")].map(img => img.decode())));
    await page.screenshot({ path: join(output, "duel-" + width + ".png") });
  }
  await page.setViewportSize({ width: 932, height: 430 });
  // Restorative Angle Grinder Drone. Reconstruct TMP markup across number,
  // color and keyword boundaries from the 13334 device example.
  await page.evaluate(() => {
    window.testCards = { board: [{ id:"c8daaaa2-e652-465a-8d5b-718c33674f0c",
      size:"Small", tier:"Bronze", enchantment:"Restorative", slot:0, instanceId:"drone",
      attributes:{ CooldownMax:5000, DamageAmount:10, HealAmount:15 } }], skills:[] };
    window.duel = false;
    window.nativeText = [
      '此物品和一件<color=#9fabed>工具</color>或无人机开始<color=#ffd332>飞行</color>',
      '造成<nobr><sprite name="Damage"><color=#ff613d>10</color>伤害</nobr>',
      '获得<sprite name=Health>治疗，等于此物品<sprite name=Damage>伤害',
      '获得+5治疗，-2伤害，暴击率+10%',
    ].join("\n");
    return window.openHistory({ nativeClose:true });
  });
  await player.getByText("角磨无人机").click();
  await inspection.getByText(/获得.*治疗，等于/).waitFor();
  const nativeLines = inspection.locator(".item-effects .effect");
  assert.equal(await nativeLines.count(), 4);
  assert.deepEqual(await nativeLines.evaluateAll(lines => lines.map(line =>
    Array.from(line.querySelectorAll("img"), img => img.src.split("tooltip-").pop()))),
    [[], ["Damage.webp"], ["Health.webp", "Damage.webp"], []]);
  assert.equal(await nativeLines.last().textContent(), "获得+5治疗，-2伤害，暴击率+10%");
  assert.equal(await inspection.locator("h3, .history-reference").count(), 0);
  await dismissInspection();
  await page.evaluate(() => {
    delete window.testCards;
    window.duel = true;
    return window.openHistory({ nativeClose:true });
  });
  await checkBattleControls();
  await page.evaluate(() => { window.nativeText = "造成32伤害\n触发减速时，此物品获得2伤害"; });
  await enemy.getByText("皮皮虾").click();
  await inspection.getByText("造成32伤害").waitFor();
  await inspection.getByText(/获得2伤害/).waitFor();
  assert.doesNotMatch(await inspection.innerText(), /造成20伤害|图鉴参考/);
  assert.deepEqual(await page.evaluate(() => window.lastTooltip), {
    action:"tooltip", id:"2", index:0, battle:"battle", source:"run", frame:"opening",
    time:1783803000000, side:"opponent", zone:"board", position:3, instance:"different",
    template:"d5110378-323c-4af3-93e5-dca3451b3ea8",
  });
  assert.equal(await inspection.locator(".history-reference, .enchantment-name").count(), 0);
  await page.screenshot({ path: join(output, "tooltip-mock.png") });
  await dismissInspection();
  await page.evaluate(() => { window.holdTooltip = true; });
  await enemy.getByText("皮皮虾").click();
  await page.waitForFunction(() => !!window.releaseTooltip);
  await dismissInspection();
  await page.evaluate(() => { window.holdTooltip = false; window.nativeText = "己方物品获得13剧毒"; });
  await openSkills(1);
  await inspection.getByText("己方物品获得13剧毒").waitFor();
  await page.evaluate(() => window.releaseTooltip());
  assert.equal(await page.evaluate(() => window.lastTooltip.zone), "skills");
  assert.equal(await page.evaluate(() => window.lastTooltip.side), "player");
  assert.doesNotMatch(await inspection.innerText(), /造成32伤害/);
  await dismissInspection();
  for (const bad of [null, "", 42, {}, "   "]) {
    await page.evaluate(value => { window.nativeText = value; }, bad);
    await enemy.getByText("皮皮虾").click();
    await inspection.getByText("造成20伤害").waitFor();
    await dismissInspection();
  }
  await page.evaluate(() => { window.cancelled = false; window.holdTooltip = true; window.nativeText = "迟到"; });
  await enemy.getByText("皮皮虾").click();
  await inspection.getByText("造成20伤害").waitFor();
  assert.ok(await page.evaluate(() => window.cancelled));
  await page.evaluate(() => { window.holdTooltip = false; window.releaseTooltip(); });
  assert.doesNotMatch(await inspection.innerText(), /迟到/);
  await dismissInspection();
  await page.evaluate(() => { delete window.nativeText; });
  await enemy.getByText("皮皮虾").click();
  await inspection.getByText("造成20伤害").waitFor();
  await page.evaluate(() => Promise.all([...document.querySelectorAll(".history-inspection img")].map(img => img.decode())));
  await page.screenshot({ path: join(output, "dense.png") });
  const insetsSession = await page.context().newCDPSession(page);
  for (const [width, height, top, right, bottom, left] of [
    [932,430,0,0,0,0], [667,320,0,0,0,0], [393,852,59,0,34,0], [932,430,0,59,21,59],
  ]) {
    await page.setViewportSize({ width, height });
    await insetsSession.send("Emulation.setSafeAreaInsetsOverride", { insets: { top, right, bottom, left } });
    const label = "dense-" + width + (right ? "-safe" : "");
    const g = await measureInspection(label);
    const slot = await closeSlot();
    const effect = await inspection.getByText(/触发减速时/).boundingBox();
    assert.equal(await root.getByRole("button",{name:"关闭"}).count(),0);
    assert.deepEqual(slot, { x: width - Math.max(12, right) - 44, y: Math.max(8, top),
      width: 44, height: 44, visibility: "hidden" });
    assert.ok(g.title[0] + g.title[2] <= slot.x || g.title[1] >= slot.y + 44);
    assert.ok(g.area[0] >= left + 12 && g.area[1] >= top + 12);
    assert.ok(g.text[1] + g.text[3] <= height - bottom - 12);
    assert.ok(effect.y + effect.height <= g.text[1] + g.text[3]);
    await page.screenshot({ path: join(output, label + ".png") });
  }
  await insetsSession.send("Emulation.setSafeAreaInsetsOverride", { insets: {} });
  await insetsSession.detach();
  const mainEffect = await inspection.getByText(/触发减速时/).boundingBox();
  assert.ok(mainEffect.y + mainEffect.height <= 430, "Main description below the fold");
  assert.doesNotMatch(await inspection.textContent(), /Alive|伤害 32|实录属性|BuyPrice|未标单位/);
  await inspection.getByText(/冷却 9 秒.*弹药上限 2/).waitFor();
  await dismissInspection();
  for (const side of [enemy, player]) {
    for (const area of ["skills", "board"]) {
      if (area==="skills") await openSkills(side===enemy ? 0:1);
      else await side.locator(".history-board button").first().click();
      await inspection.locator(".effect").first().waitFor();
      assert.equal(await inspection.locator("button, .history-stats, details").count(), 0);
      await dismissInspection();
    }
  }
  await page.evaluate(() => { window.testing = true; });
  await enemy.getByText("皮皮虾").click();
  await inspection.getByRole("button", { name: "取证 · 实录属性" }).click();
  await inspection.getByText("伤害 32").waitFor();
  await page.screenshot({ path: join(output, "dense-recorded.png") });
  await inspection.getByText("其他采样字段").click();
  await inspection.getByText("BuyPrice 7").waitFor();
  await inspection.getByRole("button", { name: "效果说明" }).click();
  await inspection.getByText("造成20伤害").waitFor();
  await page.setViewportSize({ width: 393, height: 852 });
  assert.ok(await inspection.evaluate(el => el.scrollWidth === el.clientWidth));
  await page.screenshot({ path: join(output, "dense-portrait-probe.png") });
  await page.setViewportSize({ width: 932, height: 430 });
  await dismissInspection();
  for (const [side, area, expected] of [
    [enemy, "board", "伤害 81"], [player, "board", "伤害 21"],
    [enemy, "skills", "剧毒 17"], [player, "skills", "剧毒 13"],
  ]) {
    if (area==="skills") await openSkills(side===enemy ? 0:1);
    else await side.locator(".history-board button").first().click();
    const stats = inspection.getByRole("button", { name: /实录/ });
    assert.equal(await inspection.getByText(expected, { exact: true }).isVisible(), false);
    assert.equal(await stats.innerText(), area === "board" ? "取证 · 两帧实录" : "取证 · 实录属性");
    await stats.click();
    await inspection.getByText(expected, { exact: true }).waitFor();
    if (area === "board") {
      await inspection.getByText(/战斗中实录/).waitFor();
      await inspection.getByText(side === enemy ? "伤害 95" : "伤害 34").waitFor();
      if (side === enemy) await page.screenshot({ path: join(output, "both-frames.png") });
    }
    await inspection.getByText(/开场实录/).waitFor();
    await dismissInspection();
  }
  await enemy.getByText("鹰之护符").nth(1).click();
  await inspection.getByRole("button", { name: "实录属性" }).click();
  await inspection.getByText("伤害 -7").waitFor();
  await inspection.getByText("弹药上限 0").waitFor();
  assert.equal(await inspection.locator("img[src=bad]").count(), 0);
  await dismissInspection();
  // Only the later snapshot has an opponent. Both sides must use that frame.
  await page.evaluate(() => { window.missingOpeningOpponent = true; });
  await openUnderCover();
  await checkBattleControls();
  await page.screenshot({ path: join(output, "auto-during.png") });
  await enemy.getByText("灼烧梭鱼").click();
  await inspection.getByText("弹药 1").waitFor();
  await inspection.getByText("造成3灼烧").waitFor();
  assert.doesNotMatch(await inspection.innerText(), /冷却 3 秒|造成99灼烧/);
  await inspection.locator(".detail-body:not([hidden])").getByText("冷却 2.5 秒", { exact: true }).waitFor();
  await inspection.getByRole("button", { name: /实录/ }).click();
  await inspection.getByText("加速 1700").waitFor();
  assert.equal(await page.evaluate(() => window.lastTooltip.frame), "duringCombat");
  await inspection.locator(".detail-body:not([hidden])").getByText("冷却 2.5 秒", { exact: true }).waitFor();
  assert.doesNotMatch(await inspection.innerText(), /造成3灼烧/);
  await inspection.locator('.history-stats img[src$="tooltip-Haste.webp"]').waitFor();
  await page.screenshot({ path: join(output, "recorded.png") });
  await dismissInspection();
  await page.evaluate(() => { window.testing = false; });
  await player.getByText("灼烧梭鱼").click();
  await inspection.getByText("冷却 3 秒").waitFor();
  await inspection.getByText("弹药 1").waitFor();
  assert.equal(await page.evaluate(() => window.lastTooltip.frame), "duringCombat");
  assert.doesNotMatch(await inspection.innerText(), /加速 1700/);
  await dismissInspection();
  await page.setViewportSize({ width: 667, height: 320 });
  await page.evaluate(() => { delete window.missingOpeningOpponent; window.late = true; return window.openHistory({ nativeClose: true }); });
  await dooley.click();
  const legendaryFight = root.locator(".history-fight").first();
  assert.match(await legendaryFight.getAttribute("aria-label"), /opening.*传说$/);
  assert.equal(await legendaryFight.locator(".history-rank.Legendary").getAttribute("title"), "传说");
  await enemy.getByText(/对手阵容 · 夜航/).waitFor();
  await enemy.getByText("皮皮虾").waitFor();
  await checkBattleControls();
  const action = name => root.getByRole("button", { name, exact: true });
  // All native entries call the same host. Simulate only the native frame facts returned by the bridge.
  for (const [entry, block, suffix] of [["lobby","missing",""], ["settings","transition"," · 场景未就绪"],
    ["fight","active"," · 对局中"], ["reward","postcombat"," · 战后界面"], ["playback","replaying"," · 战后回放中"]]) {
    await page.evaluate(block => {
      window.hidePanels();
      window.block = block;
      return window.openHistory({ nativeClose: true });
    }, block);
    await dooley.click();
    assert.ok(await root.locator(".history-actions").getByRole("button",{name:/回放/}).isDisabled(),entry+suffix);
    assert.ok(await action("收藏本场").isVisible());
  }
  await page.evaluate(() => {
    window.hidePanels();
    window.block = "missing";
    window.traceSample = {frames:123,events:321};
    return window.openHistory({ nativeClose:true });
  });
  await dooley.click();
  await action("收藏本场").waitFor();
  assert.doesNotMatch(await root.innerText(), /123 帧|321 条|不可播放/);
  await page.evaluate(() => { window.traceSample = undefined; });
  await action("收藏本场").click();
  await action("备注").click();
  const editor = root.getByRole("textbox");
  const note = "<img src=bad>\n中毒流 · 第五天";
  await editor.fill(note);
  assert.equal(await editor.getAttribute("maxlength"), "500");
  const keyboard = await page.context().newCDPSession(page);
  for (const [width, height] of [[932,430],[393,852],[393,340],[667,160]]) {
    const insets = width === 393 ? {top:59, bottom:34} : {left:59, right:59, bottom:21};
    await keyboard.send("Emulation.setSafeAreaInsetsOverride", {insets});
    await page.setViewportSize({width, height});
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    const save = await action("保存").boundingBox();
    assert.ok(save.y >= (insets.top ?? 0) && save.y + save.height <= height - insets.bottom);
    assert.ok(save.x + save.width <= width - (insets.right ?? 0));
    await page.screenshot({path:join(output, "note-" + height + ".png")});
  }
  await keyboard.send("Emulation.setSafeAreaInsetsOverride", {insets:{}});
  await keyboard.detach();
  await page.setViewportSize({width:932,height:430});
  await page.evaluate(() => { window.failure = true; });
  await action("保存").click();
  await root.getByText(/保存失败/).waitFor();
  assert.equal(await editor.inputValue(), note);
  await page.evaluate(() => { window.failure = false; });
  await action("保存").click();
  await editor.waitFor({state:"hidden"});
  await openUnderCover();
  await action("收藏夹").click();
  await root.locator(".history-run").getByText(/中毒流/).waitFor();
  assert.doesNotMatch(await root.innerText(), /Invalid Date/);
  await page.screenshot({path:join(output, "favorites.png")});
  await page.evaluate(() => { window.nativeText = "收藏样本"; });
  await enemy.getByText("皮皮虾").click();
  await inspection.getByText("收藏样本").waitFor();
  assert.deepEqual(await page.evaluate(() => [window.lastTooltip.source, window.lastTooltip.frame]),
    ["favorite", "duringCombat"]);
  await dismissInspection();
  await page.evaluate(() => { delete window.nativeText; });
  assert.equal(await root.locator("img[src=bad]").count(),0);
  await action("备注").click();
  assert.equal(await editor.inputValue(), note);
  await action("清空").click();
  await action("保存").click();
  await root.locator(".history-run").getByText(/中毒流/).waitFor({state:"hidden"});
  await action("全部对局").click();
  await action("删除本局").click();
  await action("取消").click();
  assert.equal(await root.locator(".history-run").count(),1);
  await action("删除本局").click();
  await page.screenshot({path:join(output,"confirm.png")});
  await action("确认删除").click();
  await root.getByText("暂无本机对局").waitFor();
  await action("收藏夹").click();
  await action("取消收藏").click();
  const [cancelRect, removeRect] = await root.locator(".history-controls button").evaluateAll(buttons =>
    buttons.map(button => button.getBoundingClientRect().toJSON()));
  assert.ok(cancelRect.right <= removeRect.left - 4);
  await action("移出收藏").click();
  await root.getByText("暂无收藏").waitFor();
  await page.evaluate(() => {
    window.runs = Array.from({length: 7}, (_, i) => ({
      id: String(i), time: 1783803000000, day: i+1, hero: "Dooley", current: i === 0,
    }));
    return window.openHistory();
  });
  assert.ok(await action("当前局不可删").isDisabled());
  await action("较早").click();
  await root.getByText("第 7-7 局 · 共 7 局").waitFor();
  await action("删除本局").click();
  await page.evaluate(() => { window.failure = true; });
  await action("确认删除").click();
  await root.getByText("删除失败，请重试").waitFor();
  await page.evaluate(() => { window.failure = false; });
  await action("确认删除").click();
  await root.getByText("第 1-6 局 · 共 6 局").waitFor();
  assert.ok(await action("当前局不可删").isDisabled());
  await page.setViewportSize({width:667,height:320});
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
  assert.equal(await nativeBack(), false, "Rebuilt document must start without a card");
  assert.deepEqual(errors, []);
  await action("更多").click();
  await root.getByText("BPP 账号").waitFor();
  assert.equal(await root.locator("input, textarea").count(), 0);
  await page.setViewportSize({width:932,height:430});
  await page.screenshot({path:join(output,"services.png")});
  assert.equal(await action("原生回放探针").count(),0);
  assert.equal(await action("回放采录").count(),0);
  await action("返回对局").click();
  // Reload reinitializes the mock archive. Seed the battles before checking replay availability.
  await page.evaluate(() => {
    window.replayFixture = true;
    window.payloads = ["R:B0","R:B7"];
    window.runs = Array.from({length:12}, (_,i) => ({
      id:i===8 ? "R" : "other"+i, day:4, time:1783803000000-i, hero:"Dooley",
    }));
  });
  for (const reason of ["请先返回主菜单大厅", "当前版本不适配 · 仅支持 1.0.10 (13334)", "暂无回放素材"]) {
    await page.evaluate(async reason => {
      window.playBlock = reason === "暂无回放素材" ? "" : reason;
      await window.openHistory({nativeClose:true});
    }, reason);
    await root.locator(".history-fight").first().waitFor();
    await root.getByText(reason,{exact:true}).waitFor();
    assert.equal(await action("回放").isDisabled(),true);
  }
  await page.evaluate(async () => {
    window.playBlock = "";
    window.denyPlayback = true;
    await window.openHistory({nativeClose:true});
  });
  await root.getByLabel("英雄筛选").selectOption("Dooley");
  await root.getByText("第 1-6 局 · 共 12 局").waitFor();
  await action("较早").click();
  await root.getByText("第 7-12 局 · 共 12 局").waitFor();
  await root.locator(".history-run").nth(2).click();
  await action("回放").click();
  await root.getByText(/无法确认对局同步状态/).waitFor();
  await page.evaluate(() => { window.denyPlayback = false; window.playRequests = []; });
  await action("较早场次").click();
  await root.locator(".history-fight").nth(1).click();
  await action("收藏本场").click();
  await action("取消收藏").waitFor();
  const scrollFixture = new URL("history-scroll-fixture.css", url).href;
  await page.route(scrollFixture, route => route.fulfill({
    contentType:"text/css", body:".history-run,.history-fight {min-height:90px}",
  }));
  await page.addStyleTag({url:scrollFixture});
  const scroll = await page.evaluate(() => {
    const list = document.querySelector(".history-runs");
    const timeline = document.querySelector(".history-timeline");
    list.scrollTop = 83;
    timeline.scrollTop = 67;
    return [list.scrollTop,timeline.scrollTop];
  });
  assert.deepEqual(scroll,[83,67]);
  await action("回放").click();
  const attempts = await page.evaluate(() => window.playRequests);
  assert.equal(attempts.length,1);
  assert.equal(attempts[0].run,"R");
  assert.equal(attempts[0].battle,"B7");
  await page.evaluate(({run,battle,focus}) => {
    window.hidePanels();
    return window.openHistory({nativeClose:true,replayFocus:{run,battle,...focus}});
  },attempts[0]);
  assert.equal(await root.getByLabel("英雄筛选").inputValue(),"Dooley");
  assert.equal(await root.locator(".history-run").nth(2).getAttribute("aria-pressed"),"true");
  assert.equal(await root.locator(".history-fight").nth(1).getAttribute("aria-pressed"),"true");
  assert.deepEqual(await page.evaluate(() => [
    document.querySelector(".history-runs").scrollTop,
    document.querySelector(".history-timeline").scrollTop,
  ]),scroll);
  await action("更多").click();
  await root.locator("#history-clear").click();
  await action("确认清除").click();
  await root.getByText("暂无本机对局").waitFor();
  await action("收藏夹").click();
  await action("回放").click();
  const favorite = (await page.evaluate(() => window.playRequests)).at(-1);
  assert.equal(favorite.battle,"B7");
  assert.equal(favorite.focus.favorites,true);
  await page.evaluate(({run,battle,focus}) => {
    window.hidePanels();
    return window.openHistory({nativeClose:true,replayFocus:{run,battle,...focus}});
  },favorite);
  await action("取消收藏").click();
  await action("移出收藏").click();
  await root.getByText("暂无收藏").waitFor();
  assert.deepEqual(await page.evaluate(() => window.payloads),[]);
  await action("更多").click();
  await action("上传偏好 · 关").waitFor();
  assert.equal(await action("只读取证").count(), 0);
  await action("上传偏好 · 关").click();
  await action("取消").click();
  await action("上传偏好 · 关").click();
  await action("确认开启").click();
  await action("上传偏好 · 开").waitFor();
  assert.match(await root.innerText(),/未发送/);
  await action("返回对局").click();
  await action("幽灵").click();
  await root.getByText("幽灵同步不可用").waitFor();
  await page.screenshot({path:join(output,"offline.png")});
  await action("更多").click();
  await action("上传偏好 · 开").click();
  await action("确认关闭").click();
  await action("上传偏好 · 关").waitFor();
  await page.setViewportSize({width:393,height:852});
  await root.getByText("请先登录游戏",{exact:true}).waitFor();
  await action("返回对局").click();
  await page.evaluate(() => { window.signed = true; });
  await action("更多").click();
  await root.getByText("请先开启数据共享开关").waitFor();
  await action("上传偏好 · 关").click();
  await action("确认开启").click();
  await root.getByText("尚未确认绑定").waitFor();
  await page.setViewportSize({width:844,height:390});
  const moreSheet = root.locator(".more-sheet");
  const titleTop = await moreSheet.locator("> h2").evaluate(h => h.getBoundingClientRect().top);
  const checkMoreScroll = async () => {
    const layout = await moreSheet.evaluate(sheet => {
      const body = sheet.querySelector(".more-body");
      const close = document.querySelector("#history-close").getBoundingClientRect();
      body.scrollTop = 0;
      const back = body.querySelector("button").getBoundingClientRect();
      body.scrollTop = body.scrollHeight;
      const bounds = body.getBoundingClientRect();
      return {
        frame: getComputedStyle(sheet).overflowY, offset: sheet.scrollTop,
        titleTop: sheet.querySelector("h2").getBoundingClientRect().top,
        scrolled: (body.scrollHeight <= body.clientHeight || body.scrollTop > 0) && getComputedStyle(body).overflowY === "auto",
        separated: close.bottom <= back.top && close.bottom <= bounds.top,
        lastSectionVisible: body.lastElementChild.getBoundingClientRect().bottom <= bounds.bottom + 1,
      };
    });
    assert.deepEqual(layout, {frame:"hidden", offset:0, titleTop, scrolled:true, separated:true, lastSectionVisible:true});
  };
  await checkMoreScroll();
  await action("输入绑定码").click();
  await checkMoreScroll();
  await page.setViewportSize({width:393,height:852});
  await action("前往 bazaardb.gg").click();
  assert.ok(await page.evaluate(() => window.site));
  await root.getByLabel("绑定码").fill(" AbC ");
  for (const [result,message] of Object.entries({already_linked:"账号已有关联",invalid_or_expired:"绑定码无效",
    unavailable:"请先登录游戏并开启数据共享开关",already_running:"绑定正在进行中",
    server_error:"服务器繁忙",offline:"绑定未完成",linked:"绑定成功"})) {
    await page.evaluate(value => { window.outcome = value; },result);
    await action("确认绑定").click();
    await root.getByText(message).waitFor();
    assert.equal(await page.evaluate(() => window.code),"AbC");
  }
  await action("重新绑定").click();
  await action("已经绑定").click();
  await root.getByText("已在本机标记绑定").waitFor();
  await page.screenshot({path:join(output,"services-393.png")});
  await action("返回对局").click();
  await page.evaluate(() => {
    window.ghosts = Array.from({length:7}, (_,i) => ({time:1783803000000-i*3600000, day:10-i, hour:2,
      result:i%2 ? "loss" : "win", display_name:"挑战者"+i, hero:"Vanessa", hero_name:"Mak",
      rank:"Gold", rating:1234, prestige:3, level:10, victories:8}));
  });
  await action("幽灵").click();
  await action("刷新").click();
  await root.getByText("同步失败，显示缓存").waitFor();
  assert.equal(await root.locator(".history-run").count(),6);
  await action("较早").click();
  await root.locator(".history-run").first().click();
  await root.locator(".history-detail").getByText(/挑战者6/).waitFor();
  assert.equal(await action("删除本局").count(),0);
  await action("返回列表").click();
  await page.setViewportSize({width:932,height:430});
  await action("较新").click();
  await root.locator(".history-detail").getByText(/挑战者0/).waitFor();
  await page.screenshot({path:join(output,"ghost-mock.png")});
  await page.evaluate(() => { window.syncCalls = 0; window.syncing = true; });
  await action("幽灵").click();
  await root.locator(".ghost-notice").waitFor();
  assert.ok(await action("刷新").isDisabled());
  await root.locator(".history-run").nth(2).click();
  const ghostRuns = root.locator(".history-runs");
  const ghostScroll = await ghostRuns.evaluate(list => {
    list.style.maxHeight = "160px";
    list.scrollTop = 8;
    return list.scrollTop;
  });
  assert.ok(ghostScroll > 0);
  await root.evaluate(node => {
    window.filters = node.querySelector(".history-filters");
    window.chosen = node.querySelector('.history-run[aria-pressed="true"]');
    window.flashed = false;
    window.watchCache = new MutationObserver(records => {
      for (const record of records) for (const child of record.addedNodes)
        if (child.textContent.includes("读取缓存…")) window.flashed = true;
    });
    window.watchCache.observe(node, {childList:true, subtree:true});
  });
  await page.waitForFunction(() => window.syncCalls === 3, null, {timeout:5000});
  await root.locator(".ghost-notice").waitFor({state:"detached"});
  assert.equal(await ghostRuns.evaluate(list => list.scrollTop), ghostScroll);
  assert.ok(await action("刷新").isEnabled());
  assert.ok(await root.evaluate(node => {
    window.watchCache.disconnect();
    return !window.flashed && window.filters === node.querySelector(".history-filters") &&
      window.chosen === node.querySelector('.history-run[aria-pressed="true"]');
  }));
  await root.locator(".history-detail").getByText(/挑战者2/).waitFor();
  await page.evaluate(() => {
    window.savedGhosts = window.ghosts;
    window.ghosts = [];
    window.syncCalls = 1;
    window.syncing = true;
  });
  await action("幽灵").click();
  const ghostEmpty = root.locator(".history-ghost-empty");
  await ghostEmpty.getByText("正在同步…").waitFor();
  await root.evaluate(node => {
    window.watchCache.observe(node, {childList:true, subtree:true});
    window.ghosts = window.savedGhosts;
  });
  await root.locator(".history-run").first().waitFor();
  assert.equal(await ghostEmpty.count(), 0);
  assert.equal(await page.evaluate(() => {
    window.watchCache.disconnect();
    return window.flashed;
  }), false);
  await page.evaluate(() => { window.pauseGhost = true; });
  await action("较早").click();
  await page.waitForFunction(() => !!window.resumeGhost);
  await action("全部对局").click();
  await page.evaluate(() => window.resumeGhost());
  await root.getByText("暂无本机对局").waitFor();
  assert.doesNotMatch(await root.innerText(),/挑战者/);
  assert.deepEqual(errors, []);
  console.log("History browser tests passed including offline services, preference, ghost paging and stale response");
} finally {
  await browser.close();
}
