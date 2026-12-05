import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

const [url, executable, snapshots, mode] = process.argv.slice(2);
assert(url && executable && snapshots, "Usage: node scripts/smoke.mjs URL EDGE_EXE SNAPSHOTS_DIR [--live|--fallback]");
const profile = await mkdtemp(join(tmpdir(), "bpp-catalog-"));
const browser = spawn(executable, ["--headless", "--disable-gpu", "--no-first-run",
  "--disable-extensions", "--disable-background-networking", "--disable-features=msEdgeFirstRunExperience",
  "--remote-debugging-port=0", `--user-data-dir=${profile}`, "about:blank"],
{ windowsHide: true, stdio: "ignore" });
let socket;

async function until(read, predicate, description, timeout = 15000) {
  const end = Date.now() + timeout;
  let value;
  while (Date.now() < end) {
    value = await read();
    if (predicate(value)) return value;
    await sleep(70);
  }
  throw new Error(`${description}: ${JSON.stringify(value)}`);
}

try {
  const port = await until(async () => {
    try { return (await readFile(join(profile, "DevToolsActivePort"), "utf8")).split("\n")[0].trim(); }
    catch (error) { if (error.code !== "ENOENT") throw error; }
  }, Boolean, "Chromium remote debugging port");
  const targets = await fetch(`http://127.0.0.1:${port}/json/list`).then(response => response.json());
  socket = new WebSocket(targets.find(target => target.type === "page" && target.url === "about:blank").webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.addEventListener("open", resolve, { once: true });
    socket.addEventListener("error", reject, { once: true });
  });
  const pending = new Map();
  const errors = [];
  const warnings = [];
  let sequence = 0;
  socket.addEventListener("message", event => {
    const message = JSON.parse(event.data);
    const response = pending.get(message.id);
    if (response) {
      pending.delete(message.id);
      if (message.error) response.reject(new Error(message.error.message));
      else response.resolve(message.result);
    }
    if (message.method === "Runtime.exceptionThrown") errors.push(message.params.exceptionDetails);
    if (message.method === "Runtime.consoleAPICalled" && message.params.type === "error") {
      errors.push(...message.params.args.map(argument => argument.description ?? argument.value));
    }
    if (message.method === "Runtime.consoleAPICalled" && message.params.type === "warning") {
      warnings.push(...message.params.args.map(argument => argument.description ?? argument.value));
    }
  });
  function call(method, params = {}) {
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      pending.set(id, { resolve, reject });
      socket.send(JSON.stringify({ id, method, params }));
    });
  }
  async function evaluate(expression) {
    const response = await call("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
    assert(!response.exceptionDetails, response.exceptionDetails?.exception?.description);
    return response.result.value;
  }
  const click = selector => evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
  const text = selector => evaluate(`document.querySelector(${JSON.stringify(selector)})?.textContent`);
  const ids = () => evaluate("[...document.querySelectorAll('[data-card-id]')].map(card => card.dataset.cardId)");
  const search = query => evaluate(`(() => {
    const search = document.querySelector("#search");
    search.value = ${JSON.stringify(query)};
    search.dispatchEvent(new InputEvent("input", { bubbles: true }));
  })()`);
  async function capture(filename) {
    await evaluate("Promise.race([Promise.all([...document.querySelectorAll('img')].filter(img => img.getBoundingClientRect().top < innerHeight).map(img => img.decode().catch(() => {}))), new Promise(resolve => setTimeout(resolve, 1000))])");
    await sleep(250);
    const { data } = await call("Page.captureScreenshot", { format: "png" });
    await writeFile(join(snapshots, filename), Buffer.from(data, "base64"));
  }
  await mkdir(snapshots, { recursive: true });
  await call("Runtime.enable");
  await call("Page.enable");
  await call("Page.bringToFront");
  await call("Emulation.setDeviceMetricsOverride", { width: 852, height: 393, deviceScaleFactor: 2, mobile: true });
  await call("Page.navigate", { url });
  const initial = await until(ids, results => results?.length > 30, "Core results", 45000)
    .catch(error => { throw new Error(`${error.message}\n${JSON.stringify(errors)}`); });
  assert(initial.length > 30);
  if (mode === "--fallback") {
    assert.equal(await text("#catalog-source"), "等待游戏数据，正在显示包内图鉴。");
  }

  const previewRules = await evaluate(`(async () => {
    const worker = document.createElement("iframe");
    worker.hidden = true;
    await new Promise(resolve => {
      worker.onload = resolve;
      worker.src = "encounter-core.html";
      document.body.append(worker);
    });
    try {
      const { itemPreviewScene, projectItemUpgrade, formatItemUpgrade, formatInlineItemUpgrade } = worker.contentWindow;
      const fiery = "e36bfb52-5c63-4f59-815d-912af7917620";
      const icy = "04f879e5-94fe-42ae-aa7a-273edbd6d410";
      const upgrade = "2e1e5a86-3ace-4f78-8b73-6641ca59e834";
      return {
        ordinary: await itemPreviewScene({}),
        enchant: await itemPreviewScene({ current: fiery, offers: [icy] }),
        upgrade: await itemPreviewScene({ current: upgrade, offers: [fiery] }),
        values: await projectItemUpgrade({
          DamageAmount: { current: 20, base: 10, next: 20, currentMultiplier: 2, nextMultiplier: 2 },
          HealAmount: { current: 13, base: 10, next: 20 },
          CooldownMax: { current: 4500, base: 6000, next: 4000 },
          PercentCooldownReduction: { current: 25 },
        }),
        comparison: await formatItemUpgrade({ from: "Bronze", to: "Silver", current: "造成15伤害", next: "造成25伤害" }),
        inline: await formatInlineItemUpgrade({ from: "Bronze", to: "Silver",
          current: "造成15伤害\\n减速1秒\\n固定",
          next: "造成25伤害\\n冻结2秒\\n固定" }),
      };
    } finally {
      worker.remove();
    }
  })()`);
  assert.equal(previewRules.ordinary.enchantDefault, false);
  assert.equal(previewRules.ordinary.upgradeDefault, false);
  assert.equal(previewRules.enchant.enchantDefault, true);
  assert.equal(previewRules.enchant.upgradeDefault, false);
  assert.deepEqual(previewRules.enchant.enchantments, ["Fiery"]);
  assert.equal(previewRules.upgrade.enchantDefault, false);
  assert.equal(previewRules.upgrade.upgradeDefault, true);
  assert.deepEqual(previewRules.values, { DamageAmount: 40, HealAmount: 23, CooldownMax: 3000,
    PercentCooldownReduction: 25 });
  assert.match(previewRules.comparison, /15.*Fusion.*25/);
  assert.equal(previewRules.inline.length, 1);
  assert.equal(previewRules.inline[0].original, "造成15伤害");
  assert.match(previewRules.inline[0].preview, /15.*Fusion.*25/);

  await click(".identity");
  await evaluate("[...document.querySelectorAll('.option')].find(button => button.textContent.includes('瓦内莎')).click()");
  await capture("catalog.png");
  const oldScroll = await evaluate(`(() => {
    const viewport = document.querySelector("#results");
    viewport.scrollTop = 240;
    const panel = viewport.getBoundingClientRect();
    [...document.querySelectorAll(".card")].find(card => {
      const bounds = card.getBoundingClientRect();
      return bounds.bottom > panel.top && bounds.top < panel.bottom;
    }).click();
    return viewport.scrollTop;
  })()`);
  assert(oldScroll > 0);
  await click("#back");
  assert.equal(await evaluate("document.querySelector('#results').scrollTop"), oldScroll);
  await click(".identity");
  await evaluate("[...document.querySelectorAll('.option')].find(button => button.textContent.includes('全部英雄')).click()");
  for (const [query, id, span, ratio, frame] of [
    ["Cutlass", "1b955b8d-0ea6-4437-935c-d588be5898c1", 2, .962, "Bronze-Medium"],
    ["Trebuchet", "73ca1d2f-f4d3-42c4-8980-0255f5ecd472", 3, 1.444, "Silver-Large"],
  ]) {
    await search(query);
    await until(ids, values => values?.includes(id), query);
    const card = `[data-card-id="${id}"]`;
    assert.equal(await evaluate(`getComputedStyle(document.querySelector('${card}')).gridColumnStart`), `span ${span}`);
    await click(card);
    const geometry = await evaluate(`(() => {
      const art = document.querySelector('.inspection-art .art');
      const { width, height } = art.getBoundingClientRect();
      return { ratio: width / height, fit: getComputedStyle(art.querySelector('.image')).objectFit,
        frame: art.querySelector('.frame').getAttribute('src') };
    })()`);
    assert(Math.abs(geometry.ratio - ratio) < .02, `${query} art ratio was ${geometry.ratio}`);
    assert.equal(geometry.fit, "cover");
    assert.equal(geometry.frame, `art/frame-${frame}.webp`);
    await until(() => evaluate("document.querySelector('.inspection-art .frame')?.naturalWidth"),
      width => width > 0, `${query} native frame`);
    await capture(`${query.toLowerCase()}-detail.png`);
    await click("#back");
  }
  const bayonet = "6146cacd-202c-489f-88c0-f77ef3e0fda6";
  await search("Bayonet");
  await until(ids, values => values?.includes(bayonet), "Bayonet result");
  await click(`[data-card-id="${bayonet}"]`);
  await click(".enchant-toggle");
  const enchantmentNames = await evaluate(`Array.from(document.querySelectorAll('.enchantment-name'), label =>
    [label.textContent, getComputedStyle(label).color])`);
  assert.deepEqual(enchantmentNames.slice(0, 3), [["致命", "rgb(244, 82, 60)"],
    ["炽焰", "rgb(251, 148, 62)"], ["黄金", "rgb(245, 208, 33)"]]);
  assert(enchantmentNames.some(([name, color]) => name === "长青" && color === "rgb(143, 233, 48)"));
  await until(() => evaluate("document.querySelector('.enchantment img[src$=\"CritChance.webp\"]')?.naturalWidth"),
    width => width > 0, "critical chance tooltip icon");
  assert(await evaluate("getComputedStyle(document.querySelector('.inspection-art .image')).maskImage.includes('-opening.webp')"));
  await capture("bayonet-enchantments.png");
  await evaluate("[...document.querySelectorAll('.enchantment-name')].find(label => label.textContent === '长青').scrollIntoView()");
  await capture("bayonet-mossy.png");
  await click("#back");
  await search("Piranha");
  const piranha = "840b6bc5-4786-40bc-b864-cc5c2b78641a";
  const chum = "c7435ab5-dd8b-4c78-a5a4-6b2795dacaf3";
  const sharpenedSteel = "813b4dd8-3fd3-4824-be6e-bce2b1f175a3";
  await evaluate(`(() => {
    const search = document.querySelector("#search");
    search.value = "Piranha";
    search.dispatchEvent(new InputEvent("input", { bubbles: true }));
    [...document.querySelectorAll(".chips button")].find(button => button.textContent === "大型").click();
  })()`);
  assert.equal((await ids()).length, 0, JSON.stringify(errors));
  assert.equal(await evaluate("document.querySelector('#search').value"), "Piranha");
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '大型').click()");
  const itemMatches = await until(ids, values => values?.length === 2 && values.includes(piranha), "Piranha result");
  assert.deepEqual(itemMatches, [piranha, chum]);
  await search("Ｐｉｒａｎｈａ");
  await sleep(250);
  assert.deepEqual(await ids(), itemMatches);
  await search("Piranha Weapon");
  await until(ids, values => values?.length === 1 && values.includes(piranha), "Piranha and Weapon");
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '大型').click()");
  assert.deepEqual(await ids(), []);
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '大型').click()");
  assert.deepEqual(await ids(), [piranha]);
  await click(`[data-card-id="${piranha}"]`);
  assert.equal(await text("#card-name"), "食人鱼");
  assert.match(await text(".item-effects"), /冷却 7 秒/);
  await click(".upgrade-toggle");
  assert.match(await text(".detail-body"), /7.*6.*5.*4.*秒/);
  assert.match(await text(".detail-body"), /15伤害/);
  await click(".enchant-toggle");
  assert.equal(await evaluate("document.querySelector('.upgrade-toggle').getAttribute('aria-expanded')"), "true");
  await click(".upgrade-toggle");
  assert.match(await text(".item-effects"), /冷却 7 秒/);
  assert.equal(await evaluate("document.querySelector('.enchant-toggle').getAttribute('aria-expanded')"), "true");
  await click(".upgrade-toggle");
  await capture("item-detail.png");
  await click("#back");
  assert.deepEqual(await ids(), [piranha]);
  await click("#skills");
  await search("Sharpened Steel");
  const skillMatches = await until(ids, values => values?.length === 1 && values.includes(sharpenedSteel), "Sharpened Steel result");
  assert.deepEqual(skillMatches, [sharpenedSteel]);
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '白银').click()");
  assert.deepEqual(await ids(), []);
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '白银').click()");
  await click(`[data-card-id="${sharpenedSteel}"]`);
  assert.equal(await text("#card-name"), "钢铁磨砺");
  assert.match(await text(".detail-body"), /3.*6.*9.*12%/);
  if (mode === "--live") {
    await until(() => evaluate("document.querySelector('.inspection-art .live-image.loaded')?.naturalWidth"),
      width => width > 0, "skill artwork");
  }
  await capture("skill-detail.png");
  await click("#back");
  let hotReload;
  if (mode === "--live") {
    assert.equal(await evaluate("document.querySelector('#catalog-source').hidden"), true);
    await click("#items");
    await search("Piranha");
    await until(ids, values => values?.includes(piranha) && values.includes(chum), "cached game fixture");
    const update = await fetch(new URL("./test/revise", url), { method: "POST" });
    assert.equal(update.status, 204);
    const newCard = "5ba93d88-4cd0-4d5b-9d89-7589604bec05";
    const changed = await until(ids, values => values?.includes(newCard), "updated game fixture", 20000);
    assert(changed.includes(piranha));
    assert(!changed.includes(chum));
    assert.equal(await evaluate("document.querySelector('#search').value"), "Piranha");
    await click(`[data-card-id="${newCard}"]`);
    assert.equal(await text("#card-name"), "新食人鱼");
    const currentImage = ".inspection-art .live-image.loaded";
    const imagePath = selector => evaluate(`document.querySelector(${JSON.stringify(selector)})?.currentSrc`);
    const originalArt = await until(() => imagePath(currentImage), path => path?.endsWith(newCard), "new card artwork");
    await click("#back");
    await click(`[data-card-id="${piranha}"]`);
    assert.match(await text(".detail-body"), /37伤害/);
    await capture("refreshed-item.png");
    await click("#back");
    const artworkUpdate = await fetch(new URL("./test/revise-art", url), { method: "POST" });
    assert.equal(artworkUpdate.status, 204);
    const currentGridArt = `[data-card-id="${newCard}"] .live-image.loaded`;
    await until(() => imagePath(currentGridArt),
      path => path?.endsWith(newCard) && path !== originalArt, "art-only update", 20000)
      .catch(error => { throw new Error(`${error.message}\n${JSON.stringify({ errors, warnings })}`); });
    hotReload = { added: newCard, removed: chum, changed: piranha, damage: 37, preservedQuery: true, artwork: true };
  }
  await click("#close");
  assert.equal(await evaluate("document.querySelector('#catalog').hidden"), true);
  await click("#open");
  assert.equal(await evaluate("document.querySelector('#catalog').hidden"), false);
  assert.equal(await evaluate("document.querySelector('#search').value"), "");
  assert((await ids()).length > 30, "Reopening should restore the saved hero's catalog");
  assert.deepEqual(errors, []);
  console.log(JSON.stringify({ initialItems: initial.length, itemMatches, skillMatches, hotReload, errors }, null, 2));
} finally {
  socket?.close();
  browser.kill();
  await sleep(800);
  await rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }).catch(error => {
    if (error.code !== "EBUSY" && error.code !== "EPERM") throw error;
  });
}
