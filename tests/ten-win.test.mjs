import assert from "node:assert/strict";
import test from "node:test";
import { regionTabs } from "../src/panel/ten-win-panel.mjs";

test("ten-win tabs select exactly one region without merging duplicate slots", () => {
  const board = [{ id: "a", slot: 0 }, { id: "a", slot: 2 }];
  const run = { board, stash: [{ id: "b" }], shop: [{ id: "c" }] };
  for (const active of Object.keys(run)) {
    const tabs = regionTabs(run, active, "zh-CN");
    assert.deepEqual(tabs.map(t => t.name), ["棋盘", "仓库", "商店"]);
    assert.deepEqual(tabs.map(t => t.entries.length), [2, 1, 1]);
    assert.deepEqual(tabs.filter(t => t.selected).map(t => t.entries), [run[active]]);
  }
});

test("missing and unavailable regions remain selectable with zero counts", () => {
  const tabs = regionTabs({ board: [], stash: null, unavailable: ["shop"] }, "shop", "en-US");
  assert.deepEqual(tabs.map(t => t.name), ["Board", "Stash", "Shop"]);
  assert.deepEqual(tabs.map(t => t.entries), [[], [], []]);
  assert.equal(tabs[2].selected, true);
});
