import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

const [url, executable, snapshots] = process.argv.slice(2);
assert(url && executable && snapshots, "Usage: node scripts/smoke.mjs URL EDGE_EXE SNAPSHOTS_DIR");
const profile = await mkdtemp(join(tmpdir(), "bpp-catalog-"));
const browser = spawn(executable, ["--headless", "--disable-gpu", "--no-first-run",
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
  socket = new WebSocket(targets.find(target => target.type === "page").webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.addEventListener("open", resolve, { once: true });
    socket.addEventListener("error", reject, { once: true });
  });
  const pending = new Map();
  const errors = [];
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
    await evaluate("Promise.all([...document.querySelectorAll('img')].filter(img => img.getBoundingClientRect().top < innerHeight).map(img => img.decode().catch(() => {})))");
    await sleep(250);
    const { data } = await call("Page.captureScreenshot", { format: "png" });
    await writeFile(join(snapshots, filename), Buffer.from(data, "base64"));
  }
  await mkdir(snapshots, { recursive: true });
  await call("Runtime.enable");
  await call("Page.enable");
  await call("Emulation.setDeviceMetricsOverride", { width: 852, height: 393, deviceScaleFactor: 2, mobile: true });
  await call("Page.navigate", { url });
  const initial = await until(ids, results => results?.length > 30, "Core results", 45000)
    .catch(error => { throw new Error(`${error.message}\n${JSON.stringify(errors)}`); });
  assert(initial.length > 30);

  await click(".identity");
  await click(".option:nth-child(3)");
  await capture("catalog.png");
  await click(".identity");
  await evaluate("[...document.querySelectorAll('.option')].find(button => button.textContent.includes('全部英雄')).click()");
  await search("Piranha");
  const piranha = "840b6bc5-4786-40bc-b864-cc5c2b78641a";
  const sharpenedSteel = "813b4dd8-3fd3-4824-be6e-bce2b1f175a3";
  const itemMatches = await until(ids, values => values?.length === 1 && values.includes(piranha), "Piranha result");
  assert.deepEqual(itemMatches, [piranha]);
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '大型').click()");
  assert.deepEqual(await ids(), []);
  await evaluate("[...document.querySelectorAll('.chips button')].find(button => button.textContent === '大型').click()");
  assert.deepEqual(await ids(), [piranha]);
  await click(`[data-card-id="${piranha}"]`);
  assert.equal(await text("#card-name"), "食人鱼");
  assert.match(await text(".detail-body"), /7.*6.*5.*4.*秒/);
  assert.match(await text(".detail-body"), /15伤害/);
  await click(".enchant-toggle");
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
  assert.match(await text("#card-name"), /打磨/);
  assert.match(await text(".detail-body"), /3.*6.*9.*12%/);
  await capture("skill-detail.png");
  await click("#back");
  await click("#close");
  assert.equal(await evaluate("document.querySelector('#catalog').hidden"), true);
  await click("#open");
  assert.equal(await evaluate("document.querySelector('#catalog').hidden"), false);
  assert.deepEqual(errors, []);
  console.log(JSON.stringify({ initialItems: initial.length, itemMatches, skillMatches, errors }, null, 2));
} finally {
  socket?.close();
  browser.kill();
  await sleep(800);
  await rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }).catch(error => {
    if (error.code !== "EBUSY" && error.code !== "EPERM") throw error;
  });
}
