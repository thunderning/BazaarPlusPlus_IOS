import { cardArt, createArtCache } from "./card-art.mjs";
import {
  catalogRevision, enchantmentLabel, extractSeedMeta, liveCatalog, projectTemplates, readCurrentCatalog, stripCoreOnlyFields,
} from "./catalog-data.mjs";
import { effectLine, showEffects } from "./catalog-panel.mjs";
import { heroes } from "./ten-win-panel.mjs";

export function projectSocketFlags(card) {
  if (!Array.isArray(card.socketEffects)) return card;
  const attributes = {...card.attributes};
  for (const key of card.socketEffects)
    if ((key === "Heated" || key === "Chilled") && !(attributes[key] > 0)) attributes[key] = 1;
  return {...card, attributes};
}

function el(tag, cls, text) {
  const node = document.createElement(tag);
  node.className = cls;
  if (text != null) node.textContent = text;
  return node;
}

function button(text, click, cls = "plate") {
  const node = el("button", cls, text);
  node.onclick = click;
  return node;
}

function diagnosticSize(bytes) {
  return bytes < 1024 ? bytes + " B" : (bytes / 1024).toFixed(1) + " KiB";
}

export function diagnosticSection(state, request) {
  const section = el("section", "db-binding");
  const header = el("div", "history-service-line");
  header.style.flexWrap = "wrap";
  const hint = el("p");
  const notice = el("p", "db-notice");
  notice.setAttribute("role", "status");
  notice.style.overflowWrap = "anywhere";
  const toggle = button("", () => run(false));
  const pack = button("导出诊断包", () => run(true));
  header.append(el("h3", "", "诊断包导出"), toggle, pack);
  section.append(header, hint, notice);

  function render() {
    toggle.textContent = "诊断日志 · " + (state.enabled ? "开" : "关");
    const size = diagnosticSize(state.logBytes + state.prevLogBytes);
    hint.textContent = state.enabled
      ? "当前日志共 " + size + " · 复现问题后导出，选择分享对象。"
      : "可一键开启日志，复现一次再导出。" + (state.hasLogs
        ? "直接导出将包含基础环境摘要和已有日志（" + size + "）。"
        : "也可直接导出基础环境摘要。");
  }

  async function run(exporting) {
    if (pack.disabled) return;
    toggle.disabled = pack.disabled = true;
    if (exporting) pack.textContent = "正在打包…";
    notice.textContent = "";
    try {
      if (exporting) {
        const result = await request({action:"exportDiagnostics"});
        notice.textContent = result?.ok
          ? "已生成 " + result.filename + " · " + diagnosticSize(result.bytes)
          : result?.error || "打包失败，请稍后重试";
      } else {
        const updated = await request({action:"setDebugLog", enabled:!state.enabled});
        if (typeof updated?.enabled !== "boolean") throw new Error();
        state = updated;
        render();
      }
    } catch {
      notice.textContent = exporting ? "导出失败，请稍后重试" : "日志开关设置失败，请重试";
    } finally {
      pack.textContent = "导出诊断包";
      toggle.disabled = pack.disabled = false;
    }
  }
  render();
  return section;
}

const pageSize = 6;
const heroName = key => typeof key === "string" && Object.prototype.hasOwnProperty.call(heroes, key) ? heroes[key] : null;
const historyHeroKey = hero => hero === "Hero8" ? "TheDragons" : hero;

export function heroPortraitPath(hero) {
  const key = historyHeroKey(hero);
  return heroName(key) ? `art/hero-${key}.webp` : null;
}

const hasCards = sample => [sample?.cards?.board, sample?.cards?.skills].some(cards => Array.isArray(cards) && cards.length);
const opponentName = sample => heroName(sample?.hero) && typeof sample.name === "string" ? sample.name.trim() : "";
const bounded = (number, min, max) => Number.isInteger(number) && number >= min && number <= max;
const tiers = new Map(Object.entries({
  Bronze: "青铜", Silver: "白银", Gold: "黄金", Diamond: "钻石", Legendary: "传说",
}));
export function runStateClass(row) {
  if (!row.finished) return "history-hourglass";
  if (row.outcome === "victory" || (!row.outcome && Number(row.wins) >= 10)) return "history-victory";
  return "history-complete";
}

export function rankText(value, source) {
  if (!value || !source || !tiers.has(value.rank) || !bounded(value.division, 0, 5)) return "";
  const rated = source === "rankResponse" && value.source === "sdk"
    ? bounded(value.rating, 1, Number.MAX_SAFE_INTEGER)
    : bounded(value.rating, 1, 9999);
  if (source === "rankResponse") {
    const legacy = value.source === "rankResponse" && bounded(value.season, 1, 9999) && rated;
    const sdk = value.source === "sdk";
    if (!legacy && !sdk) return "";
  } else if (source !== "simOpponent" || value.rankSource !== source) return "";
  return tiers.get(value.rank) + (value.division ? " " + value.division : "") +
    (rated ? " · 评分 " + value.rating : "");
}

function stamp(value) {
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return "—";
  const pad = n => String(n).padStart(2, "0");
  return pad(date.getMonth() + 1) + "/" + pad(date.getDate()) + " " + pad(date.getHours()) + ":" + pad(date.getMinutes());
}

const statNames = new Map(Object.entries({
  DamageAmount: "伤害", BurnApplyAmount: "灼烧", PoisonApplyAmount: "剧毒", HealAmount: "治疗",
  ShieldApplyAmount: "护盾", RegenApplyAmount: "生命再生", Multicast: "多重施放", CritChance: "暴击率",
  AmmoMax: "弹药上限", Ammo: "当前弹药", CooldownMax: "冷却", Haste: "加速", Slow: "减速",
  Freeze: "冻结", FlatCooldownReduction: "固定冷却缩减", PercentCooldownReduction: "百分比冷却缩减",
  Heated: "Heated", Chilled: "Chilled", Flying: "飞行", Lifesteal: "吸血",
}));

function recordedStats(info, card, source) {
  const stats = el("div", "history-stats");
  const values = card.attributes ?? {};
  for (const [key, label] of statNames) {
    const value = values[key];
    if (!Number.isSafeInteger(value)) continue;
    const display = key === "CooldownMax" || key === "FlatCooldownReduction" ? value / 1000 + " 秒" : value;
    stats.append(effectLine(label + " " + display, "history-value"));
  }
  if (card.state) stats.append(el("p", "history-value", "状态 " + card.state));
  const raw = Object.entries(values).filter(([key, v]) => !statNames.has(key) && Number.isSafeInteger(v));
  if (stats.childElementCount || raw.length) {
    info.append(el("h3", "", source + "实录 · 未标单位为原值"), stats);
    if (raw.length) {
      const extra = el("details", "history-raw");
      extra.append(el("summary", "", "其他采样字段"));
      for (const [key, value] of raw) extra.append(el("p", "", key + " " + value));
      info.append(extra);
    }
  } else info.append(el("p", "history-reference", source + " · 未采集属性"));
}

export function createHistoryPanel(root, native, sharedCatalog, getCore) {
  const content = root.querySelector("#history-content");
  const request = data => globalThis.webkit.messageHandlers.history.postMessage(data);
  let generation = 0;
  root.querySelector("#history-close").onclick = () => {
    if (dismissCard()) return;
    if (native) native.postMessage({ action: "close", panel: "history" });
    else hide();
  };

  const clear = root.querySelector("#history-clear");
  const status = root.querySelector("#history-status");
  let view, modal, busy = false;
  function dismissDialog() {
    content.style.pointerEvents = "";
    modal?.remove();
    modal = null;
    busy = false;
  }
  function fitDialog() {
    const viewport = window.visualViewport;
    if (!viewport || !modal) return;
    Object.assign(modal.style, { top: viewport.offsetTop + "px", left: viewport.offsetLeft + "px",
      width: viewport.width + "px", height: viewport.height + "px" });
  }
  window.visualViewport?.addEventListener("resize", fitDialog);
  window.visualViewport?.addEventListener("scroll", fitDialog);

  function dialog(prompt, label, data, done, note) {
    if (modal || busy) return;
    const overlay = modal = el("div", "history-dialog");
    overlay.setAttribute("role", "dialog");
    overlay.setAttribute("aria-modal", "true");
    overlay.setAttribute("aria-label", prompt);
    const box = el("div", "history-sheet");
    const message = el("p", "", prompt);
    const controls = el("div", "history-controls");
    const cancel = button("取消", dismissDialog);
    const input = el("textarea", "");
    if (note != null) {
      box.classList.add("editing");
      input.setAttribute("aria-label", "收藏备注");
      input.maxLength = 500;
      input.value = note;
      input.oninput = () => { message.textContent = prompt + " · " + input.value.length + "/500"; };
      input.oninput();
      controls.append(button("清空", () => { input.value = ""; input.oninput(); input.focus(); }));
    }
    const save = button(label, async () => {
      if (busy || modal !== overlay) return;
      busy = true;
      for (const control of controls.children) control.disabled = true;
      input.readOnly = true;
      let result;
      try {
        result = await request(note == null ? data : { ...data, note: input.value });
      } catch {
        if (modal !== overlay) return;
        message.textContent = (note == null ? label.replace("确认", "") : "保存") + "失败，请重试";
        for (const control of controls.children) control.disabled = false;
        input.readOnly = false;
        busy = false;
        return;
      }
      if (modal !== overlay) return;
      dismissDialog();
      done(result);
    });
    controls.append(cancel, save);
    box.append(message);
    if (note != null) box.append(input);
    box.append(controls);
    overlay.append(box);
    root.append(overlay);
    fitDialog();
    if (note != null) input.focus();
    else cancel.focus();
  }
  clear.onclick = () => dialog("清除本机所有账号的历史对局和回放素材？收藏、备注及收藏场次的回放会保留。此操作无法撤销。",
    "确认清除", { action: "clear" }, open);

  function replayButton(row, battle, battleOffset, restored) {
    const { select, offset, favorites } = view;
    const replay = button("回放", null, "plate history-replay");
    replay.setAttribute("aria-label", "回放");
    const hint = el("small", "", "正在检查回放…");
    hint.setAttribute("aria-live", "polite");
    replay.append(hint);
    replay.disabled = true;
    const identity = {run:row.id, battle:battle.id ?? ""};
    const explain = (reason, disabled) => {
      replay.disabled = disabled;
      replay.title = hint.textContent = reason;
    };
    const check = async () => {
      try {
        const result = await request({action:"nativePlayCheck", ...identity});
        const allowed = result?.allowed === true;
        explain(allowed ? (restored || "") : (result?.reason || "回放状态暂不可用"), !allowed);
      } catch {
        explain("回放状态暂不可用", true);
      }
    };
    replay.onclick = async () => {
      if (replay.disabled) return;
      const expanded = root.classList.contains("show-detail");
      const scroll = selector => root.querySelector(selector)?.scrollTop ?? 0;
      const focus = {
        offset, favorites, battleOffset, hero:select.value,
        runsScroll:expanded ? view.runsScroll ?? 0 : scroll(".history-runs"),
        timelineScroll:scroll(".history-timeline"), columnScroll:scroll(".history-column"),
        detailScroll:detail.scrollTop,
      };
      explain("正在准备回放…", true);
      try {
        const result = await request({action:"nativePlay", ...identity, focus});
        if (result?.started) return;
        explain(result?.reason || "回放未能启动", false);
      } catch {
        explain("回放未能启动，请重试", false);
      }
    };
    void check();
    return replay;
  }

  function actions(row, battle, entry, info, fallback, skills, battleOffset, restored) {
    const { select, offset, favorites } = view;
    const refresh = () => archive(select, offset, !favorites, favorites);
    const group = el("div", "history-actions");
    info.append(group);
    const controls = [button("技能",skills), replayButton(row,battle,battleOffset,restored)];
    if (!fallback) {
      const key = { id: row.id, index: battle.index };
      const label = entry.querySelector("span");
      const mark = () => {
        group.replaceChildren();
        if (battle.favorite) {
          if (!label.textContent.startsWith("★")) label.prepend("★ ");
          const edit = button("备注", () => dialog("收藏备注", "保存", { action: "note", ...key },
            result => {
              battle.note = result.note;
              if (favorites) {
                row.note = result.note;
                row.preview.textContent = result.note || "暂无备注";
              }
              mark();
            }, battle.note ?? ""));
          group.append(edit, button("取消收藏", () => dialog("取消本场收藏？本场备注会一并移除，原对局记录不受影响。",
            "移出收藏", { action: "remove", ...key }, refresh)));
        } else {
          const add = button("收藏", async () => {
            if (busy) return;
            const token = generation;
            busy = add.disabled = true;
            content.style.pointerEvents = "none";
            try {
              await request({ action: "favorite", ...key });
              if (generation === token) {
                battle.favorite = true;
                battle.note = "";
                mark();
              }
            } catch {
              add.textContent = "收藏失败，重试";
            } finally {
              if (generation === token) {
                content.style.pointerEvents = "";
                busy = add.disabled = false;
              }
            }
          });
          add.setAttribute("aria-label","收藏本场");
          group.append(add);
        }
        if (!favorites) group.prepend(remove);
        group.append(...controls);
      };
      const remove = deleteButton();
      mark();
    } else group.append(deleteButton(), ...controls);

    function deleteButton() {
      const remove = button(row.current ? "当前局不可删" : "删除本局", () =>
        dialog("删除 " + (heroName(row.hero) ?? "未知英雄") + " " + stamp(row.time) +
          " 的整局、所有场次和回放素材？收藏快照和备注会保留，删除无法撤销。", "确认删除", { action: "delete", id: row.id }, refresh));
      remove.classList.add("delete");
      remove.setAttribute("aria-label",remove.textContent);
      remove.textContent = "删除";
      remove.disabled = !!row.current;
      return remove;
    }
  }
  const back = root.querySelector("#history-back");
  const title = root.querySelector("h1");
  function returnToList() {
    title.textContent = "历史对局";
    const compactDetail = root.classList.contains("show-detail") && matchMedia("(max-width: 760px)").matches;
    root.classList.remove("show-detail");
    const list = content.querySelector(".history-runs");
    if (compactDetail && list && view?.runsScroll != null) list.scrollTop = view.runsScroll;
  }
  const detail = el("section", "history-detail");
  let selection = 0;
  let catalog;
  const art = createArtCache();

  function snapshotArt(card, def, skill, lazy) {
    const size = card.size || def.size;
    const framed = tiers.has(card.tier) && ["Small", "Medium", "Large"].includes(size);
    // Neither the catalog's starting tier nor its initial damage badge is a recorded value.
    return cardArt({
      name: def.name, art: def.art, currentArt: def.currentArt,
      type: skill ? "Skill" : framed ? "Item" : "Unframed", size, tier: card.tier,
    }, lazy, art);
  }

  function cancelTooltip() {
    void request({ action: "cancelTooltip" }).catch(() => {});
  }

  function layer(name = "") {
    if ((root.dataset.layer ?? "")===name) return;
    root.dataset.layer = name;
    if (root.classList.contains("native-close"))
      void request({action:"closeLayout", layout:name}).catch(() => {});
  }

  function dismissCard() {
    if (modal) { if (!busy) dismissDialog(); return true; }
    const sheet = root.querySelector(".skill-overlay, .more-overlay");
    const skills = root.querySelector(".skill-detail");
    if (skills) {
      cancelTooltip();
      skills.remove();
      layer("skills");
      return true;
    }
    if (sheet) {
      sheet.remove();
      layer();
      return true;
    }
    const inspection = content.querySelector(".history-inspection");
    root.classList.remove("inspecting");
    if (inspection && !matchMedia("(max-width: 760px)").matches) returnToList();
    if (inspection) { cancelTooltip(); layer(); }
    inspection?.remove();
    return !!inspection;
  }
  back.onclick = returnToList;

  async function offerDiagnostics(view, info, card, source, counterpart) {
    if (!card.state && !Object.values(card.attributes ?? {}).some(Number.isSafeInteger) && !counterpart) return;
    try {
      const status = await request({ action: "probeStatus" });
      if (status?.active !== true || !view.isConnected) return;
    } catch {
      return; // Unavailable or expired diagnostics must never block reading the card.
    }
    const recordedBody = el("div", "detail-body");
    recordedBody.hidden = true;
    function select(showStats) {
      info.hidden = showStats;
      recordedBody.hidden = !showStats;
      (showStats ? recordedBody : info).scrollTop = 0;
    }
    info.append(button(counterpart ? "取证 · 两帧实录" : "取证 · 实录属性", () => select(true)));
    recordedBody.append(button("效果说明", () => select(false)));
    recordedStats(recordedBody, card, source);
    if (counterpart) recordedStats(recordedBody, counterpart.card, counterpart.source);
    info.after(recordedBody);
  }

  function badges(art, card) {
    const group = el("span","history-badges");
    for (const key of ["DamageAmount","BurnApplyAmount","PoisonApplyAmount","ShieldApplyAmount","HealAmount","RegenApplyAmount"]) {
      const n = card.attributes?.[key];
      if (!Number.isSafeInteger(n) || n<=0) continue;
      const badge = el("b",key,String(n));
      badge.title = statNames.get(key);
      group.append(badge);
    }
    if (group.childElementCount) art.append(group);
  }

  async function inspectCard(card, def, { labels, previews }, skill, source, counterpart, query, parent) {
    const view = el("section", "history-inspection");
    view.setAttribute("aria-label", "卡牌详情");
    const picture = el("div", "history-picture");
    const panel = el("div", "panel description");
    const head = el("div", "history-card-head");
    const info = el("div", "detail-body");
    const name = def?.name || "未知卡牌";
    const recorded = String(card.enchantment ?? "").trim();
    const label = enchantmentLabel(recorded, labels);
    const enchantment = label && label === recorded ? "未知附魔" : label;
    picture.append(def ? snapshotArt(card, def, skill, false) : el("span", "history-placeholder", "暂无卡图"));
    if (!skill) badges(picture.firstChild,card);
    else picture.firstChild.classList.toggle("stellar",card.tier==="Diamond" || card.tier==="Legendary");
    head.append(el("h2", "", name));
    const effects = el("div", "item-effects", "正在读取详情…");
    // The catalog has rendered sentences, not bindings from numbers back to attributes.
    // Only these maxima have independent, known units. Never rewrite effect text.
    const { CooldownMax: cooldown, AmmoMax: ammo } = card.attributes ?? {};
    const hasCooldown = Number.isSafeInteger(cooldown) && cooldown >= 0;
    const hasAmmo = Number.isSafeInteger(ammo) && ammo >= 0;
    const known = [];
    if (hasCooldown && cooldown) known.push("冷却 " + cooldown / 1000 + " 秒");
    if (hasAmmo && ammo) known.push("弹药上限 " + ammo);
    if (known.length) info.append(effectLine(known.join(" · "), "history-maxima"));
    info.append(effects);
    panel.append(head, info);
    view.append(picture, panel);
    if (parent) {
      view.className = "skill-entry";
      parent.append(view);
    } else {
      view.onclick = event => { if (!panel.contains(event.target)) dismissCard(); };
      root.classList.add("show-detail", "inspecting");
      layer("item");
      content.append(view);
    }
    void offerDiagnostics(view, info, card, source, counterpart);

    if (card.instanceId && card.tier && card.attributes) {
      let timer;
      try {
        const text = await Promise.race([
          request(query),
          new Promise(resolve => {
            timer = setTimeout(() => {
              if (view.isConnected) cancelTooltip();
              resolve();
            }, 1500);
          }),
        ]);
        if (!view.isConnected) return;
        if (typeof text === "string" && text.trim()) {
          const lines = text.trim().split(/\r?\n/).map(line => effectLine(line, "effect", { inferIcons: false }))
            .filter(line => line.textContent.trim() || line.querySelector("img"));
          if (lines.length) {
            effects.replaceChildren(...lines);
            return;
          }
        }
      } catch {
        // Old archives, unavailable game data and read failures use the same catalog fallback.
      } finally {
        clearTimeout(timer);
      }
      if (!view.isConnected) return;
    }

    const extra = el("div", "");
    const reference = el("div", "history-reference");
    reference.append(el("span", "", tiers.get(card.tier) ?? "品阶未知"), "图鉴参考 · 实战数值可能不同");
    info.append(extra, reference);
    const tag = el("h3", "enchantment-name", enchantment);
    if (enchantment) extra.append(tag);

    if (def && previews) {
      try { def = (await previews()).get(card.id); }
      catch { def = null; }
      if (!view.isConnected) return;
    }
    const base = def?.preview?.find(row => row.tier === card.tier);
    if (!base) {
      effects.textContent = "暂无对应品阶的图鉴资料";
      return;
    }
    const key = Object.keys(def.enchantments ?? {}).find(name => name.toLowerCase() === recorded.toLowerCase());
    const variants = def.enchantments?.[key]?.preview ?? [];
    // catalog-data.preview collapses identical enchantment effects across all available tiers.
    const variant = variants.length === 1 ? variants[0] : variants.find(row => row.tier === card.tier);
    try {
      const { core } = await getCore();
      if (!view.isConnected) return;
      const data = JSON.parse(core.Detail(JSON.stringify({
        preview: [base], enchantments: variant ? { [key]: [variant] } : {},
      })));
      // Only suppress a catalog stat when its own recorded maximum is available.
      if (hasCooldown) data.cooldown = null;
      if (hasAmmo) data.ammo = null;
      showEffects(effects, data);
      if (enchantment) {
        const entry = data.enchantments[0];
        if (entry) tag.style.color = entry.color;
        if (entry) extra.append(...entry.effects.map(text => effectLine(text)));
        else extra.append(el("p", "effect", "暂无对应附魔说明"));
      }
    } catch {
      effects.textContent = "图鉴效果暂不可用";
    }
  }

  async function readDefinitions(revision) {
    function index(source, version) {
      const rows = new Map(source.cards.map(card => [card.id, stripCoreOnlyFields(card)]));
      return { rows, labels: source.labels, revision: version };
    }

    let bundled;
    const readBundle = () => bundled ??= fetch("./catalog.json").then(response => response.json());
    try {
      const response = await readCurrentCatalog();
      const version = response?.ok && catalogRevision(response);
      if (version && (!revision || version === revision)) {
        const snapshot = await response.json();
        if (Array.isArray(snapshot?.templates) && snapshot.translations &&
            typeof snapshot.translations === "object" && !Array.isArray(snapshot.translations)) {
          if (revision) return index(projectTemplates(snapshot.templates, snapshot.translations), version);
          let seedMeta = sharedCatalog.getSeedMeta?.();
          if (!seedMeta) {
            const seed = await readBundle().catch(() => null);
            if (seed) {
              seedMeta = extractSeedMeta(seed);
              sharedCatalog.setSeedMeta?.(seedMeta);
            }
          }
          const source = liveCatalog(seedMeta, snapshot, version);
          if (source.cards.length) return index(source, version);
        }
      }
    } catch {
      // Only a cold load may substitute bundled definitions for a failed live read.
    }
    if (revision) return { rows: new Map() };
    const fallback = await readBundle();
    if (fallback && !sharedCatalog.getSeedMeta?.()) sharedCatalog.setSeedMeta?.(extractSeedMeta(fallback));
    return index(fallback);
  }

  function definitions() {
    const shared = sharedCatalog.getFull();
    if (shared) return shared;
    const slim = sharedCatalog.getAny();
    if (!slim) return readDefinitions().catch(() => ({ rows: new Map() }));
    // Keep ten-win's slim rows even if their matching local previews cannot be read.
    let pending;
    return {
      ...slim,
      previews: () => pending ??= readDefinitions(slim.revision).then(data => data.rows).catch(() => new Map()),
    };
  }

  async function safeDefinitions() {
    let timer, pending;
    try {
      pending = catalog ??= Promise.resolve().then(definitions);
      const data = await Promise.race([pending, new Promise(resolve => { timer = setTimeout(resolve, 8000); })]);
      if (data?.rows instanceof Map && data.rows.size) return data;
    } catch {
      // A catalog failure must never invalidate verified event bytes.
    } finally { clearTimeout(timer); }
    if (catalog===pending) catalog = null;
    return { rows: new Map() };
  }

  function portrait(hero) {
    const icon = el("span","history-portrait");
    const path = heroPortraitPath(hero);
    if (path) {
      const img = el("img","");
      img.src = path;
      img.alt = "";
      img.onerror = () => icon.textContent = heroName(hero)[0];
      icon.append(img);
    } else icon.textContent = "?";
    return icon;
  }

  const terms = [
    ["剧毒","每秒造成直接伤害。"], ["怒火","怒火达到 100 时进入暴怒状态。"],
    ["灼烧","每秒造成两次伤害，伤害会逐渐衰减。"], ["暴击率","提高物品触发暴击的概率。"],
    ["冷却","物品两次自动使用之间需要等待的时间。"], ["加速","使物品的冷却速度加快。"],
    ["减速","使物品的冷却速度降低。"], ["冻结","暂时阻止物品冷却。"],
    ["护盾","优先抵挡伤害。"], ["治疗","恢复已损失的生命值。"], ["弹药","使用时消耗，耗尽后需要装填。"],
  ];

  async function skillDetail(entries) {
    const overlay = el("section","skill-detail");
    const grid = el("div","skill-grid");
    const glossary = el("div","skill-terms");
    overlay.append(grid,glossary);
    root.append(overlay);
    layer("detail");
    // The native tooltip bridge owns a single selection. Serialize queries.
    for (const entry of entries) {
      if (!overlay.isConnected) return;
      await entry.open(grid);
      if (!overlay.isConnected) return;
      const text = [...grid.querySelectorAll(".item-effects")].map(e=>e.textContent).join(" ");
      glossary.replaceChildren();
      for (const [term,meaning] of terms) if (text.includes(term))
        glossary.append(effectLine(term), el("p","",meaning));
    }
  }

  function skillSheet(sides,defs) {
    const overlay = el("div","skill-overlay");
    const box = el("section","skill-sheet");
    box.append(el("h2","","技能"));
    for (const side of sides) {
      const cards = side.sample?.cards?.skills;
      const entries = (cards ?? []).map(card => cardEntry(side,card,defs,"skills"));
      const group = button("",() => skillDetail(entries),"skill-group");
      group.disabled = !entries.length;
      group.append(el("strong","",(side.opponent ? "对手" : "你") + " · " + (cards ? cards.length : "未采集")));
      const tray = el("div","history-skills");
      for (const {card,def} of entries) {
        const art = def ? snapshotArt(card,def,true,false) : el("span","history-missing","?");
        art.title = def?.name ?? "未知技能";
        art.classList.toggle("stellar",["Diamond","Legendary"].includes(card.tier));
        tray.append(art);
      }
      if (!entries.length) tray.append(cards ? "技能为空" : "技能未采集");
      group.append(tray);
      box.append(group);
    }
    box.append(el("small","","选择一方查看技能详情。"));
    overlay.append(box);
    overlay.onclick = e => { if (e.target===overlay) dismissCard(); };
    root.append(overlay);
    layer("skills");
  }

  function cardEntry({sample,other,phase,identity,opponent},card,defs,key) {
    const def = defs.rows.get(card.id);
    const side = opponent ? "对手" : "本方";
    const cards = sample.cards[key];
    const id = card.instanceId;
    const matches = rows => rows?.filter(row => row.instanceId === id) ?? [];
    let counterpart;
    if (typeof id==="string" && id.trim() && matches(cards).length===1) {
      const peers = matches(other?.cards?.[key]);
      if (peers.length===1 && card.id && peers[0].id===card.id)
        counterpart = {card:projectSocketFlags(peers[0]),source:side + (phase==="开场" ? " · 战斗中" : " · 开场")};
    }
    return {card,def,open: parent => inspectCard(projectSocketFlags(card),def,defs,key==="skills",side+" · "+phase,counterpart,{
      ...identity,side:opponent ? "opponent":"player",zone:key,position:cards.indexOf(card),instance:id,template:card.id,
    },parent)};
  }

  function renderBattle(target,battle,defs,fallback,row,entry,battleOffset,restored) {
    const later = battle.duringCombat;
    const useLater = !hasCards(battle.opponent) && hasCards(later?.opponent) && !!later.cards;
    const sample = useLater ? later : battle;
    const other = useLater ? battle : later;
    const phase = useLater ? "战斗中" : fallback ? "最后采样" : "开场";
    const info = el("div","history-info");
    const identity = {action:"tooltip",id:row.id,index:fallback ? 0 : battle.index,
      battle:battle.id ?? "",source:view.favorites ? "favorite":"run",
      frame:useLater ? "duringCombat":"opening",time:sample.time};
    const sides = [true,false].map(opponent => ({opponent,phase,identity,
      sample:opponent ? sample.opponent : sample, other:opponent ? other?.opponent : other}));
    target.replaceChildren();
    for (const side of sides) renderSide(target,side,defs,battle,fallback);
    actions(row,battle,entry,info,fallback,() => skillSheet(sides,defs),battleOffset,restored);
    target.append(info);
  }

  function renderSide(target,side,defs,battle,fallback) {
    const {opponent,sample} = side;
    const section = el("section","history-side");
    const header = el("div","history-side-head",opponent ? "对手阵容 · " +
      (opponentName(sample) || heroName(sample?.hero) || (sample?.hero==="Common" ? "未识别玩家英雄" : "未知对手")) : "我的阵容 · ");
    if (!opponent) header.append(el("strong",battle.result,{win:"胜利",loss:"失败"}[battle.result] ?? "未确认"));
    const board = el("div","history-board");
    section.append(header,board);
    target.append(section);
    const cards = sample?.cards?.board;
    if (!defs || !cards?.length) {
      const missing = !sample ? (fallback ? "没有逐场记录 · 最后一次本方阵容" : "对手数据未采集")
        : opponent && !heroName(sample.hero) && sample.cards ? "对手阵容未确认" : cards ? "棋盘为空" : "棋盘未采集";
      board.append(el("p","history-placeholder",defs ? missing : "正在加载预览..."));
      return;
    }
    const sorted = cards.filter(c => c.type !== "SocketEffect").sort((a,b) => (a.slot ?? 99)-(b.slot ?? 99));
    const units = sorted.map(c => ({Small:1,Medium:2,Large:3}[c.size || defs.rows.get(c.id)?.size] ?? 1));
    board.style.setProperty("--units", Math.max(10,units.reduce((a,b)=>a+b,0)));
    sorted.forEach((card,i) => {
      const {def,open} = cardEntry(side,card,defs,"board");
      const item = button("",() => open(),"history-card");
      item.style.setProperty("--span",units[i]);
      const picture = def ? snapshotArt(card,def,false,true) : el("span","history-missing","?");
      badges(picture,card);
      item.append(picture,el("span","history-name",def?.name ?? "未知卡牌"));
      board.append(item);
    });
  }

  function pager(offset, total, go, suffix = "") {
    const nav = el("div", "history-pages");
    const prev = button("", () => go(offset - pageSize));
    const next = button("", () => go(offset + pageSize));
    prev.setAttribute("aria-label", "较新" + suffix);
    next.setAttribute("aria-label", "较早" + suffix);
    prev.disabled = !offset;
    next.disabled = offset + pageSize >= total;
    const end = Math.min(offset + pageSize, total);
    nav.append(prev, el("span", "", suffix ? (offset / pageSize + 1) + "/" + Math.ceil(total / pageSize)
      : (offset + 1) + "–" + end + " / " + total), next);
    if (!suffix) {
      nav.children[1].textContent = "第 " + (offset+1) + "-" + end + " 局 · 共 " + total + " 局";
      nav.insertBefore(button("最新",() => go(0)),next);
    }
    return nav;
  }

  async function show(row, offset = 0, focus) {
    const token = ++selection;
    const loading = safeDefinitions();
    detail.classList.add("loading");
    for (const board of detail.querySelectorAll(".history-board"))
      board.replaceChildren(el("p","history-placeholder","正在加载预览..."));
    try {
      const { battles, latest, total } = await (
        view.favorites ? { battles: [{ ...row.battle, index: row.index, favorite: true, note: row.note }],
          total: 1 } : request({ action: "detail", id: row.id, offset, limit: pageSize }));
      let defs;
      if (selection !== token) return;
      if (offset && !battles.length) return show(row);
      const column = el("div", "history-column");
      const timeline = el("div", "history-timeline");
      const board = el("div", "history-loadout");
      column.append(timeline);
      if (total > pageSize) column.append(pager(offset, total, start => show(row, start), "场次"));
      detail.replaceChildren(column, board);
      let selected;
      for (const battle of battles) {
        const result = { win: "胜利", loss: "失败" }[battle.result] ?? "未确认";
        const entry = button("", () => {
          for (const other of timeline.children) other.setAttribute("aria-pressed", String(other === entry));
          renderBattle(board, battle, defs, false, row, entry, offset,
            focus?.battle === battle.id ? focus?.message : undefined);
        }, "history-fight");
        if (focus?.battle && focus.battle === battle.id) selected = entry;
        const opening = battle.opponent;
        const later = battle.duringCombat?.opponent;
        // The profile may arrive after the first frame. Keep rank and name from one sample.
        const opponent = !opening || (!heroName(opening.hero) && heroName(later?.hero)) ||
          (opening.hero && opening.hero === later?.hero && !rankText(opening,"simOpponent") &&
            (rankText(later,"simOpponent") || (!opponentName(opening) && opponentName(later)))) ? later : opening;
        const avatar = portrait(opponent?.hero);
        if (rankText(opponent,"simOpponent")) avatar.append(rankBadge(opponent, "simOpponent"));
        if (battle.result === "win" || battle.result === "loss")
          avatar.append(el("span", "history-result " + battle.result));
        entry.append(el("span","",(battle.favorite ? "★ " : "")+(battle.day ?? "?")+"天"),avatar);
        entry.setAttribute("aria-label",["第 "+battle.day+" 天 · "+battle.hour+" 时",result,
          opponentName(opponent),heroName(opponent?.hero),rankText(opponent,"simOpponent")].join(" "));
        timeline.append(entry);
      }
      if (battles.length) (selected ?? timeline.firstElementChild).click();
      else renderBattle(board, latest, defs, true, row, undefined, offset);
      defs = await loading;
      if (selection!==token) return;
      detail.classList.remove("loading");
      if (battles.length) timeline.querySelector('[aria-pressed=true]').click();
      else renderBattle(board,latest,defs,true,row,undefined,offset);
      if (focus) {
        timeline.scrollTop = focus.timelineScroll ?? 0;
        column.scrollTop = focus.columnScroll ?? 0;
        detail.scrollTop = focus.detailScroll ?? 0;
      }
    } catch {
      if (selection === token) detail.classList.remove("loading");
      if (selection === token) detail.replaceChildren(button("详情读取失败，点按重试", () => show(row, offset)));
    }
  }

  function rankBadge(value, source) {
    const badge = el("span", "history-rank " + value.rank);
    badge.title = rankText(value, source);
    badge.setAttribute("role", "img");
    badge.setAttribute("aria-label", badge.title);
    // Static artwork only. The tier palette comes from the validated rank class.
    badge.innerHTML = `<svg viewBox="0 0 64 76" aria-hidden="true">
      <g stroke="#341d19" stroke-width="2" stroke-linejoin="round" fill="currentColor">
        <path d="M2 21 17 12 32 2 47 12 62 21 49 22 49 53 32 72 15 53 15 22Z"/>
        <path d="M11 20 32 8 53 20 50 55 32 70 14 55Z"/>
        <path d="M14 24 32 14 50 24 47 51 32 64 17 51Z" fill="#1a0813" fill-opacity=".53"/>
        <path d="M5 15 14 14 32 4 50 14 59 15 52 24 32 13 12 24Z"/>
        <path d="M32 20 50 38 32 56 14 38Z"/>
      </g>
      <path fill="#ffecd1" opacity=".7" d="M6 16 32 5 56 16 32 10ZM15 38 32 21 28 35Z"/>
      <path fill="#301326" opacity=".52" d="M15 38 28 35 32 55ZM32 21 49 38 37 35Z"/>
      <path fill="#fff5db" opacity=".36" d="M32 55 37 35 49 38Z"/>
      <path stroke="#ffe6b2" fill="none" d="M12 24 15 54 32 69 49 54M17 38 32 23 47 38"/>
      <circle cx="32" cy="9" r="3" fill="#ffe7a6"/>
    </svg>`;
    return badge;
  }

  function runStatus(row) {
    const status = el("span", "history-status-icons");
    const rank = row.finished && rankText(row.endRank, "rankResponse") ? row.endRank : row.firstRank;
    if (row.mode === "Ranked" && rankText(rank, "rankResponse")) status.append(rankBadge(rank, "rankResponse"));
    const kind = runStateClass(row);
    const state = el("span", kind);
    state.title = kind === "history-victory" ? "胜利" : kind === "history-complete" ? "失败" : "进行中";
    state.setAttribute("role", "img");
    state.setAttribute("aria-label", state.title);
    if (kind === "history-victory") {
      state.innerHTML = `<svg viewBox="0 0 64 64" aria-hidden="true">
        <g stroke="#4c270e" stroke-width="2" stroke-linejoin="round" fill="currentColor">
          <path fill-rule="evenodd" d="M18 10H2Q3 35 24 35L22 29Q10 29 9 16H18ZM46 10H62Q61 35 40 35L42 29Q54 29 55 16H46Z"/>
          <path d="M28 35H36L37 46L45 51V55H19V51L27 46Z"/>
          <path d="M14 8H50L47 26Q45 36 32 40Q19 36 17 26Z"/>
          <path d="M12 5H52L50 11H14ZM17 53H47L50 60H14Z"/>
        </g>
        <path fill="#a45516" d="M43 12H48L45 26Q43 33 32 38Q42 30 43 12M33 41H35L36 47L42 51H33ZM16 57H48V59H16Z"/>
        <path fill="#fff1a3" d="M14 6H50L49 8H15ZM18 12H24L25 29L21 25ZM19 54H44L37 56H18ZM4 12H12L6 14L7 21Z"/>
        <path fill="#843413" d="M32 13L39 23L32 33L25 23Z"/>
        <path fill="#fff4bb" d="M32 16L34 21L37 23L34 25L32 30L30 25L27 23L30 21Z"/>
      </svg>`;
    }
    status.append(state);
    return status;
  }

  function tabs(select, section) {
    const filters = el("nav", "history-filters");
    for (const [key,text,name,fn] of [
      ["local","对局","全部对局",()=>archive(select)],["ghost","幽灵","幽灵",()=>ghosts(select)],
      ["saved","收藏","收藏夹",()=>archive(select,0,false,true)]]) {
      const tab = button(text,fn);
      tab.setAttribute("aria-label",name);
      tab.setAttribute("aria-pressed",String(section===key));
      filters.append(tab);
    }
    if (section==="local") filters.append(select);
    else {
      const filter = button("筛选 ﹀",null);
      filter.disabled = true;
      filters.append(filter);
    }
    filters.append(button("更多", () => services(select)));
    root.querySelector(".history-filters")?.remove();
    root.querySelector(".history-bar").classList.remove("services-open");
    root.querySelector(".history-bar").append(filters);
  }

  function switchSection(message) {
    dismissDialog();
    root.querySelector(".more-overlay")?.remove();
    layer();
    root.querySelector(".history-filters")?.remove();
    root.classList.remove("write-failed");
    root.querySelector(".history-bar").classList.add("services-open");
    ++selection;
    returnToList();
    clear.hidden = true;
    detail.replaceChildren();
    status.textContent = message;
    return ++generation;
  }

  function binding(state) {
    const section = el("section","db-binding");
    const header = el("div","history-service-line");
    const hint = el("p");
    const notice = el("p","db-notice");
    notice.setAttribute("role","status");
    header.append(el("h3","","BazaarDB 账号"));
    section.append(header,hint,notice);
    const eligible = state.signedIn && state.enabled;
    hint.textContent = !state.signedIn ? "请先登录游戏" : !state.enabled ? "请先开启数据共享开关" :
      state.bazaarDbLinked ? "已绑定" : "尚未确认绑定";
    if (!eligible) return section;
    const toggle = button(state.bazaarDbLinked ? "重新绑定" : "输入绑定码", () => {
      if (section.querySelector("input")) return;
      const form = el("div","db-form");
      const input = el("input");
      input.placeholder = "绑定码";
      input.setAttribute("aria-label","绑定码");
      input.setAttribute("autocapitalize","none");
      input.autocomplete = "off";
      input.spellcheck = false;
      const site = button("前往 bazaardb.gg", async () => {
        try { await request({action:"bazaarDbSite"}); }
        catch { notice.textContent = "请在浏览器打开 bazaardb.gg"; }
      });
      const submit = button("确认绑定", () => send(false));
      const mark = button("已经绑定", () => send(true));
      async function send(manual) {
        const code = input.value.trim();
        if (!manual && (!code || code.length > 64)) {
          notice.textContent = "请输入 1 至 64 位绑定码";
          return;
        }
        submit.disabled = mark.disabled = true;
        notice.textContent = "正在绑定…";
        let result;
        try {
          result = await request(manual ? {action:"bazaarDbMarkLinked"} : {action:"bazaarDbRedeem",code});
          if (manual && result?.bazaarDbLinked) result = "linked";
        } catch { result = "offline"; }
        submit.disabled = mark.disabled = false;
        notice.textContent = ({
          linked:manual ? "已在本机标记绑定" : "绑定成功",
          unavailable:"请先登录游戏并开启数据共享开关",
          already_running:"绑定正在进行中",
          already_linked:"账号已有关联，请前往 BazaarDB 核对",
          invalid_or_expired:"绑定码无效或已过期",
          server_error:"服务器繁忙，请稍后重试",
        })[result] || "绑定未完成，请检查网络和游戏账号";
        if (result === "linked") {
          form.remove();
          hint.textContent = "已绑定";
          toggle.textContent = "重新绑定";
        }
      }
      form.append(el("p","","前往 bazaardb.gg 获取绑定码 · 10 分钟有效 · 区分大小写"),
        input,site,submit,mark);
      section.append(form);
      input.focus();
    });
    toggle.disabled = state.bazaarDbLinking;
    if (toggle.disabled) hint.textContent = "正在绑定…";
    header.append(toggle);
    return section;
  }

  async function services(select) {
    root.querySelector(".more-overlay")?.remove();
    const overlay = el("div","more-overlay");
    const box = el("section","history-services more-sheet");
    const health = el("p", "", "正在检查本地数据库…");
    const tools = el("div","history-service-line tools");
    const close = button("返回对局",()=>{ dismissCard(); archive(select); });
    const heading = el("div","history-service-line");
    heading.append(health,close);
    const body = el("div","more-body");
    body.append(heading);
    box.append(el("h2","","更多"),body);
    overlay.append(box);
    root.append(overlay);
    layer("more");
    try {
      const state = await request({action:"services"});
      const { enabled, queue } = state;
      if (!overlay.isConnected) return;
      health.className = "history-online";
      health.textContent = "本地数据库已连接 · 普通对局可离线查看";
      const sharing = el("div", "history-service-line");
      const label = enabled ? "关闭" : "开启";
      const policy = "游戏在前台且非对局时后台自动上传 · 含结算截图";
      const prompt = state.uploadAvailable
        ? enabled ? "关闭 BazaarDB 上传？立即取消当前上传，待传包保留在本机。"
          : "开启 BazaarDB 上传？将发送本机待传及后续对局包，包含玩家账号标识、昵称、对局、回放与结算截图数据。" + policy + "。"
        : label + "本机上传偏好？当前不发送对局包，绑定时会提交游戏账号和绑定码。";
      sharing.append(el("h3", "", "BazaarDB 数据共享"), button("上传偏好 · " + (enabled ? "开" : "关"),
        () => dialog(prompt, "确认" + label, { action:"uploadChoice", enabled:!enabled }, () => services(select))));
      const progress = el("p", "", "数据上传待 V6 封包接入 · 当前不发送对局包 · 未发送 · 待处理 " + queue.pending + " · 失败 " + queue.failed);
      if (state.uploadAvailable) {
        const render = q => {
          const mode = !enabled ? "已关闭" : q.sending ? "已开启 · 上传中" : "已开启";
          progress.textContent = mode + " · 待传 " + q.pending + " · 已传 " + q.done + " · 失败 " + q.failed + " · " + policy;
        };
        render(queue);
        const refresh = async () => {
          if (!overlay.isConnected || root.hidden) return;
          try {
            const update = await request({action:"services"});
            if (!overlay.isConnected || root.hidden) return;
            if (!update.uploadAvailable || enabled !== update.enabled) return services(select);
            render(update.queue);
          } catch {
            progress.textContent = "队列状态读取失败，正在重试…";
          }
          if (overlay.isConnected) setTimeout(refresh, 3000);
        };
        setTimeout(refresh, 3000);
      }
      const account = el("div", "history-service-line");
      const hint = el("p", "", "查看状态或解绑请登录 bazaarplusplus.com/account。插件不读取网站会话。");
      account.append(el("h3", "", "BPP 账号"), button("前往官网", async () => {
        try { await request({action:"accountSite"}); }
        catch { hint.textContent = "请手动在浏览器打开 bazaarplusplus.com/account。"; }
      }));
      body.append(sharing, progress, binding(state), account, hint);
      if (state.diagnostics) body.append(diagnosticSection(state.diagnostics, request));
    } catch {
      if (overlay.isConnected) health.replaceChildren(button("本机设置读取失败，点按重试", () => services(select)));
    }
    if (!clear.hidden) tools.append(clear);
    if (tools.childElementCount) body.append(tools);
  }

  function ghosts(select, offset = 0, refresh = false) {
    const token = switchSection("幽灵 · 仅显示当前账号");
    detail.classList.remove("loading");
    const sidebar = el("div", "history-sidebar");
    const list = el("div", "history-runs", "读取缓存…");
    tabs(select,"ghost");
    const reload = button("刷新", () => ghosts(select,0,true));
    reload.disabled = true;
    root.querySelector(".history-filters > :nth-child(4)").replaceWith(reload);
    sidebar.append(list);
    content.replaceChildren(sidebar, detail);
    let snapshot, selected, emptyMessage;
    const key = row => JSON.stringify([row.time, row.display_name, row.hero, row.day, row.hour]);
    function stopped() {
      if (generation !== token) return true;
      if (!root.querySelector(".more-overlay")) return false;
      reload.disabled = false;
      return true;
    }
    return load(false);

    async function load(poll) {
      if (stopped()) return;
      reload.disabled = true;
      let data;
      try {
        data = await request({action:"ghosts", offset, refresh: !poll && refresh, poll});
      } catch {
        if (stopped()) return;
        reload.disabled = false;
        if (snapshot) notice("同步失败，显示缓存");
        else showEmpty("缓存读取失败，请刷新重试");
        return;
      }
      if (stopped()) return;
      const { signedIn, rows, total, syncing, error } = data;
      if (signedIn && !syncing && !rows.length && offset) {
        offset = 0;
        return load(true);
      }
      reload.disabled = !!syncing;
      if (syncing) {
        setTimeout(() => load(true), 1000);
        if (emptyMessage || (!rows.length && snapshot)) return;
      }
      const message = !signedIn ? "请先登录游戏 · 幽灵同步不可用" : syncing ? "正在同步…" :
        error ? (rows.length ? "同步失败，显示缓存" : "同步失败，请刷新重试") : "";
      if (!signedIn || !rows.length) {
        showEmpty(message || "此账号尚无已保存的幽灵对战。");
        return;
      }
      const next = JSON.stringify([rows, total]);
      if (snapshot === next) return notice(message);
      snapshot = next;
      if (emptyMessage) {
        emptyMessage = null;
        content.replaceChildren(sidebar, detail);
      }
      const scroll = list.scrollTop;
      const current = rows.find(row => key(row) === selected) ?? rows[0];
      list.replaceChildren();
      notice(message);
      for (const row of rows) {
        const hero = heroName(row.hero) ?? "未知英雄";
        const visitor = row.display_name || "未知挑战者";
        const result = {win:"胜利", loss:"失败"}[row.result] ?? "未确认";
        const item = button("", () => render(true), "history-run");
        function render(expand) {
          selected = key(row);
          for (const other of list.querySelectorAll(".history-run")) other.setAttribute("aria-pressed", String(other === item));
          const report = el("article", "history-loadout history-ghost");
          report.append(el("div", "history-info", "幽灵战报 · " + stamp(row.time) + " · 本方" + result),
            el("h3", "", "挑战者 · " + visitor),
            el("p", "", heroName(row.hero_name) ?? "未知英雄"),
            el("h3", "", "我的幽灵 · " + hero),
            el("p", "", "等级 " + (row.level ?? "—") + " · 声望 " + (row.prestige ?? "—") + " · 胜场 " + (row.victories ?? "—")),
            el("p", "history-placeholder", "仅有缓存摘要，无法查看阵容或回放。"));
          detail.replaceChildren(report);
          if (expand && matchMedia("(max-width: 760px)").matches) {
            title.textContent = "幽灵战报";
            root.classList.add("show-detail");
          }
        }
        item.append(el("strong", "", hero), el("span", "history-score", result),
          el("small", "", visitor), el("small", "", "第 " + row.day + " 天 · " + row.hour + " 时"));
        list.append(item);
        if (row === current) render(false);
        else item.setAttribute("aria-pressed", "false");
      }
      sidebar.replaceChildren(list, pager(offset, total, start => ghosts(select, start)));
      list.scrollTop = scroll;
    }

    function notice(message) {
      const hint = list.querySelector(".ghost-notice");
      if (!message) {
        if (!hint) return;
        const scroll = list.scrollTop;
        hint.remove();
        list.scrollTop = scroll;
      } else if (!hint) list.prepend(el("small","ghost-notice",message));
      else if (hint.textContent !== message) hint.textContent = message;
    }

    function showEmpty(message) {
      snapshot = undefined;
      if (!emptyMessage) {
        returnToList();
        emptyMessage = el("h2");
        const empty = el("div", "history-empty history-ghost-empty");
        empty.append(emptyMessage, el("p","","云端仅返回近 5 天最多 200 场，已保存的本地历史仍可继续浏览。"));
        sidebar.replaceChildren();
        content.replaceChildren(sidebar, empty);
      }
      emptyMessage.textContent = message;
    }
  }

  async function archive(select, offset = 0, refresh = false, favorites = false, focus) {
    dismissDialog();
    clear.hidden = true;
    view = { select, offset, favorites };
    const token = ++generation;
    ++selection;
    returnToList();
    detail.replaceChildren();
    detail.classList.remove("loading");
    const sidebar = el("div", "history-sidebar");
    const list = el("div", "history-runs", "正在读取本机记录…");
    tabs(select, favorites ? "saved" : "local");
    sidebar.append(list);
    status.textContent = favorites ? "本机收藏 · 按收藏时间排序" : "本机共享 · 保留最近 100 局已结算记录";
    content.replaceChildren(sidebar, detail);
    try {
      const hero = historyHeroKey(select.value);
      const { runs, total, heroes: names, writeFailed } = await request({
        action: favorites ? "favorites" : "list", refresh, hero, offset, limit: pageSize,
      });
      if (generation !== token) return;
      if (!runs.length && offset) return archive(select, Math.max(0, Math.ceil(total / pageSize) - 1) * pageSize, false, favorites);
      root.classList.toggle("write-failed",!!writeFailed);
      if (writeFailed) status.textContent = "最近一次保存失败";
      clear.hidden = favorites || (!names.length && !total);
      if (!favorites) select.replaceChildren(new Option("全部英雄", ""));
      for (const name of new Set(favorites ? [] : [...names.map(historyHeroKey), hero])) {
        if (heroName(name)) select.add(new Option(heroName(name), name));
      }
      select.value = hero;
      if (!runs.length) {
        if (favorites) list.textContent = "暂无收藏";
        else if (hero) list.textContent = "该英雄暂无本机对局";
        else {
          const empty = el("div", "history-empty");
          empty.append(el("h2", "", "暂无本机对局"), el("p", "", "进入对局后，插件会自动记录可用阵容。"));
          list.replaceChildren(empty);
        }
        return;
      }
      list.replaceChildren();
      let selected;
      for (const row of runs) {
        if (favorites) row.day = row.battle.day;
        const item = button("", () => {
          if (matchMedia("(max-width: 760px)").matches) {
            if (!root.classList.contains("show-detail")) view.runsScroll = list.scrollTop;
            title.textContent = (heroName(row.hero) ?? "未知英雄") + " · 第 " + row.day + " 天";
            root.classList.add("show-detail");
          }
          for (const other of list.children) other.setAttribute("aria-pressed", String(other === item));
          void show(row);
        }, "history-run");
        if (focus?.run === row.id && (!favorites || row.battle?.id === focus.battle))
          selected = {row,item};
        const name = el("strong", "", heroName(row.hero) ?? "未知英雄");
        if (favorites) name.prepend(el("span", "history-star", "★ "));
        item.append(portrait(row.hero));
        if (!favorites) {
          const mode = el("span",row.mode === "Tournament" ? "mode tournament" : "mode",
            ({Ranked:"排位对局",Unranked:"普通对局",Tournament:"锦标赛"}[row.mode] ?? "对局")+" · "+row.day+"天");
          const rank = row.endRank ?? row.firstRank;
          if (row.mode === "Ranked" && rank?.source === "sdk" && rankText(rank, "rankResponse") && bounded(rank.rating, 1, Number.MAX_SAFE_INTEGER)) {
            mode.append(" · " + rank.rating);
            const delta = row.ratingDelta;
            if (row.endRank && Number.isSafeInteger(delta) && delta) {
              mode.append(el("b",delta > 0 ? "gain" : "loss",(delta > 0 ? " +" : " ") + delta));
              if (delta > 0 && row.isNewPeak === true) mode.append(el("b","record"," ★"));
            }
            const peak = rank.peakRating ?? row.firstRank?.peakRating;
            if (bounded(peak, 1, Number.MAX_SAFE_INTEGER)) mode.append(" · 赛季最高 " + peak);
          }
          item.append(mode);
        }
        if (favorites) {
          row.preview = el("small", "history-meta history-note", row.note || "暂无备注");
          item.append(name, el("span", "", "第 " + (row.day ?? "?") + " 天"),
            el("small", "history-meta", stamp(row.added) + " 收藏"), row.preview);
        } else item.append(name, el("small", "date", stamp(row.time)), runStatus(row));
        list.append(item);
      }
      sidebar.append(pager(offset, total, start => archive(select, start, false, favorites)));
      (selected?.item ?? list.firstElementChild).setAttribute("aria-pressed", "true");
      if (selected) {
        view.runsScroll = focus.runsScroll ?? 0;
        list.scrollTop = view.runsScroll;
        if (matchMedia("(max-width: 760px)").matches) {
          title.textContent = (heroName(selected.row.hero) ?? "未知英雄") + " · 第 " + selected.row.day + " 天";
          root.classList.add("show-detail");
        }
        await show(selected.row, favorites ? 0 : focus.battleOffset ?? 0, focus);
      } else await show(runs[0]);
    } catch {
      if (generation === token) {
        const error = el("div", "history-empty");
        error.append(el("p", "", "本机记录读取失败"), button("重试", open));
        content.replaceChildren(error);
      }
    }
  }

  async function open(replayFocus) {
    root.classList.remove("write-failed");
    dismissDialog();
    while (dismissCard()) {}
    root.hidden = false;
    clear.hidden = true;
    status.textContent = "本机共享 · 保留最近 100 局已结算记录";
    const select = el("select", "plate");
    select.setAttribute("aria-label", "英雄筛选");
    select.onchange = () => archive(select);
    const hero = historyHeroKey(replayFocus?.hero);
    if (replayFocus?.battle && heroName(hero)) select.add(new Option(heroName(hero), hero));
    await archive(select, replayFocus?.offset ?? 0, true, !!replayFocus?.favorites, replayFocus);
  }

  function hide() {
    dismissDialog();
    while (dismissCard()) {}
    generation++;
    selection++;
    catalog = null;
    art.reset();
    detail.replaceChildren();
    root.hidden = true;
    content.replaceChildren();
  }
  return { open, hide, dismissCard };
}
