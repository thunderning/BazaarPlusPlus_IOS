import test from "node:test";
import assert from "node:assert/strict";
import {heroPortraitPath, rankText, runStateClass} from "../src/panel/history-panel.mjs";

test("history portraits share the Dragons asset and reject unknown keys", () => {
  for (const hero of ["Hero8", "TheDragons"])
    assert.equal(heroPortraitPath(hero), "art/hero-TheDragons.webp");
  assert.equal(heroPortraitPath("Mak"), "art/hero-Mak.webp");
  for (const bad of [undefined, null, "", " ", 8, ["Hero8"], {}, "constructor", "../Hero8", "Hero9"])
    assert.equal(heroPortraitPath(bad), null);
});

test("run badges prefer explicit results and infer only finished legacy victories", () => {
  assert.equal(runStateClass({finished:true, outcome:"victory", wins:9}), "history-victory");
  assert.equal(runStateClass({finished:true, outcome:"defeat", wins:10}), "history-complete");
  assert.equal(runStateClass({finished:true, wins:"10"}), "history-victory");
  assert.equal(runStateClass({finished:true, wins:4}), "history-complete");
  assert.equal(runStateClass({finished:false, outcome:"victory", wins:10}), "history-hourglass");
});

test("SDK ratings are independent of tier", () => {
  for (const [rank, division, label] of [["Gold", 3, "黄金 3"], ["Legendary", 0, "传说"]]) {
    const text = rating => rankText({source:"sdk",rank,division,rating}, "rankResponse");
    assert.equal(text(123456), label + " · 评分 123456");
    for (const bad of [undefined, null, 0, -1, "42", 2.5]) assert.equal(text(bad), label);
  }
});

test("rank provenance, division and legacy season still validated", () => {
  const sdk = {source:"sdk",rank:"Silver",division:2,rating:1};
  for (const invalid of [{division:6}, {rank:"Unknown"}, {source:"rankResponse"}])
    assert.equal(rankText({...sdk,...invalid}, "rankResponse"), "");
  assert.equal(rankText({...sdk,source:"rankResponse",season:4}, "rankResponse"), "白银 2 · 评分 1");
  assert.equal(rankText(sdk, "simOpponent"), "");
});
