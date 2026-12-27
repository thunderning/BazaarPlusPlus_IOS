import test from "node:test";
import assert from "node:assert/strict";
import { diagnosticSection } from "../src/panel/history-panel.mjs";

function controls(t, request, initial = {}) {
  const previous = globalThis.document;
  t.after(() => {
    if (previous) globalThis.document = previous;
    else delete globalThis.document;
  });
  globalThis.document = {
    createElement() {
      return { children: [], style: {}, append(...children) { this.children.push(...children); }, setAttribute() {} };
    },
  };
  const section = diagnosticSection({ enabled:false, logBytes:0, prevLogBytes:0, hasLogs:false, ...initial }, request);
  const [header, hint, notice] = section.children;
  const [title, toggle, pack] = header.children;
  assert.equal(title.textContent, "诊断包导出");
  return { toggle, hint, pack, notice };
}

test("diagnostics shares the returned switch state and explains existing logs when disabled", async t => {
  const calls = [];
  const { toggle, hint } = controls(t, async data => {
    calls.push(data);
    return {enabled:data.enabled, logBytes:1024, prevLogBytes:512, hasLogs:true};
  });
  assert.equal(toggle.textContent, "诊断日志 · 关");
  assert.match(hint.textContent, /一键开启.*复现.*直接导出基础环境摘要/);
  await toggle.onclick();
  assert.equal(toggle.textContent, "诊断日志 · 开");
  assert.match(hint.textContent, /1.5 KiB/);
  await toggle.onclick();
  assert.match(hint.textContent, /已有日志/);
  assert.deepEqual(calls, [{action:"setDebugLog", enabled:true}, {action:"setDebugLog", enabled:false}]);
});

test("summary-only export guards both actions while packaging and shows the SHA filename", async t => {
  const calls = [];
  let finish;
  const { toggle, pack, notice } = controls(t, data => {
    calls.push(data);
    return new Promise(resolve => { finish = resolve; });
  });
  const pending = pack.onclick();
  assert.equal(pack.textContent, "正在打包…");
  assert.ok(pack.disabled && toggle.disabled);
  await pack.onclick();
  await toggle.onclick();
  assert.deepEqual(calls, [{action:"exportDiagnostics"}]);
  const filename = "BPPDiag-v1-20261227-110000-deadbeef.zip";
  finish({ok:true, filename, bytes:314});
  await pending;
  assert.equal(notice.textContent, "已生成 " + filename + " · 314 B");
  assert.equal(pack.textContent, "导出诊断包");
  assert.ok(!pack.disabled && !toggle.disabled);
});

test("native errors and rejected messages permit retry without flipping the switch", async t => {
  let count = 0;
  const { toggle, pack, notice } = controls(t, async () => {
    if (!count++) return {ok:false, error:"分享暂不可用"};
    throw new Error("internal");
  });
  await pack.onclick();
  assert.equal(notice.textContent, "分享暂不可用");
  await pack.onclick();
  assert.match(notice.textContent, /导出失败/);
  await toggle.onclick();
  assert.match(notice.textContent, /设置失败/);
  assert.equal(toggle.textContent, "诊断日志 · 关");
  assert.ok(!pack.disabled && !toggle.disabled);
});
