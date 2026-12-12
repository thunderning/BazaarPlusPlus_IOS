import { cardArt, createArtCache } from "./card-art.mjs";
import {
  catalogRevision, enchantmentLabel, projectTemplates, readCurrentCatalog, stripCoreOnlyFields,
} from "./catalog-data.mjs";
import { effectLine, showEffects } from "./catalog-panel.mjs";
import { heroes } from "./ten-win-panel.mjs";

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

const pageSize = 6;
const tiers = new Map(Object.entries({
  Bronze: "青铜", Silver: "白银", Gold: "黄金", Diamond: "钻石", Legendary: "传说",
}));
const stamp = value => new Date(value).toLocaleString("zh-CN", {
  month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false,
});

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
    const display = key === "CooldownMax" ? value / 1000 + " 秒" : value;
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
  root.querySelector("#history-close").onclick = () => native.postMessage({ action: "close", panel: "history" });

  const clear = root.querySelector("#history-clear");
  const confirm = root.querySelector("#history-confirm");
  const status = root.querySelector("#history-status");
  clear.onclick = () => { confirm.hidden = false; };
  root.querySelector("#history-cancel").onclick = () => { confirm.hidden = true; };
  root.querySelector("#history-erase").onclick = async () => {
    const token = generation;
    confirm.hidden = clear.hidden = true;
    try {
      await request({ action: "clear" });
      if (generation === token) await open();
    } catch {
      if (generation === token) {
        status.textContent = "清除失败，请重试";
        clear.hidden = false;
      }
    }
  };
  const back = root.querySelector("#history-back");
  const title = root.querySelector("h1");
  function returnToList() {
    title.textContent = "历史对局";
    root.classList.remove("show-detail");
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

  function dismissCard() {
    root.classList.remove("inspecting");
    if (!matchMedia("(max-width: 760px)").matches) returnToList();
    back.textContent = "返回列表";
    content.querySelector(".history-inspection")?.remove();
  }
  back.onclick = () => root.classList.contains("inspecting") ? dismissCard() : returnToList();

  async function inspectCard(card, def, { labels, previews }, skill, source) {
    const view = el("section", "history-inspection");
    view.setAttribute("aria-label", "卡牌详情");
    const picture = el("div", "history-picture");
    const info = el("div", "panel detail-body");
    const name = def?.name || "未知卡牌";
    const badges = el("div", "badges");
    const enchantment = enchantmentLabel(card.enchantment, labels);
    badges.append(el("span", "", tiers.get(card.tier) ?? "品阶未知"));
    const tag = el("span", "enchantment-name", enchantment);
    if (enchantment) badges.append(tag);
    picture.append(def ? snapshotArt(card, def, skill, false) : el("span", "history-placeholder", "暂无卡图"));
    picture.append(badges);
    info.append(el("h2", "", name));
    if (!def) info.append(el("p", "history-placeholder", card.id));
    recordedStats(info, card, source);
    const effects = el("div", "item-effects", "正在读取图鉴…");
    info.append(el("p", "history-reference", "图鉴参考 · 实战数值可能不同"), effects);
    view.append(picture, info);
    view.onclick = event => { if (!info.contains(event.target)) dismissCard(); };
    back.textContent = "返回阵容";
    root.classList.add("show-detail", "inspecting");
    content.append(view);

    if (def && previews) {
      def = (await previews()).get(card.id);
      if (!view.isConnected) return;
    }
    const base = def?.preview?.find(row => row.tier === card.tier);
    if (!base) {
      effects.textContent = "暂无对应品阶的图鉴资料";
      return;
    }
    const recorded = String(card.enchantment ?? "").trim().toLowerCase();
    const key = Object.keys(def.enchantments ?? {}).find(name => name.toLowerCase() === recorded);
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
      if (Number.isSafeInteger(card.attributes?.CooldownMax)) data.cooldown = null;
      if (Number.isSafeInteger(card.attributes?.AmmoMax)) data.ammo = null;
      showEffects(effects, data);
      if (enchantment) {
        const entry = data.enchantments[0];
        const heading = el("h3", "enchantment-name", "附魔效果");
        if (entry) heading.style.color = tag.style.color = entry.color;
        info.append(heading);
        if (entry) info.append(...entry.effects.map(text => effectLine(text)));
        else info.append(el("p", "effect", "暂无对应附魔说明"));
      }
    } catch {
      effects.textContent = "图鉴效果暂不可用";
    }
  }

  async function readDefinitions(revision) {
    let source;
    if (revision) {
      const response = await readCurrentCatalog();
      if (!response.ok || catalogRevision(response) !== revision) return { rows: new Map() };
      const { templates, translations } = await response.json();
      source = projectTemplates(templates, translations);
    } else {
      source = await fetch("catalog.json").then(response => response.json());
    }
    const rows = new Map(source.cards.map(card => [card.id, stripCoreOnlyFields(card)]));
    return { rows, labels: source.labels };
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

  function renderBattle(target, battle, defs, fallback) {
    const later = battle.duringCombat;
    function render(sample, phase) {
      const info = el("div", "history-info");
      if (later) {
        for (const [frame, label] of [[battle, "开场"], [later, "战斗中"]]) {
          const pick = button(label, () => render(frame, label));
          pick.setAttribute("aria-pressed", String(sample === frame));
          info.append(pick);
        }
      } else info.append(el("span", "", fallback ? "没有逐场记录 · 最后一次本方阵容" : "开场"));
      info.append(el("small", "", sample.time ? stamp(sample.time) : "时间未知"));
      target.replaceChildren(info);
      if (sample.opponent) renderSide(target, sample.opponent, defs, "对手", phase);
      renderSide(target, sample, defs, "本方", phase);
      if (!sample.opponent && !fallback) target.append(el("p", "history-opponent", "对手数据未采集"));
      target.scrollTop = 0;
    }
    // Never join cards across frames by slot, template or array position.
    if (!battle.opponent?.cards && later?.opponent?.cards && later.cards) render(later, "战斗中");
    else render(battle, fallback ? "最后采样" : "开场");
  }

  function renderSide(target, sample, defs, side, phase) {
    const section = el("section", "history-side");
    const header = el("div", "history-side-head");
    const label = side + " · " + (sample.name || "阵容");
    header.append(el("h3", "", label));
    const attrs = sample.attributes;
    if (attrs?.HealthMax != null) header.append(el("small", "", "生命上限 " + attrs.HealthMax));
    section.append(header);
    target.append(section);
    for (const [key, label] of [["board", "棋盘"], ["skills", "技能"]]) {
      const cards = sample.cards?.[key];
      const area = key === "skills" ? header : section;
      if (!cards?.length) {
        area.append(el("p", "history-placeholder", Array.isArray(cards) ? label + "为空" : label + "未采集"));
        continue;
      }
      const tray = el("div", "history-" + key);
      tray.setAttribute("aria-label", side + label);
      const skill = key === "skills";
      let cursor = 0;
      for (const card of [...cards].sort((a, b) => (a.slot ?? 99) - (b.slot ?? 99))) {
        const def = defs.rows.get(card.id);
        const name = def?.name ?? "未知卡牌";
        const item = button("", () => inspectCard(card, def, defs, skill, side + " · " + phase), "history-card");
        if (!skill) {
          const width = { Small: 1, Medium: 2, Large: 3 }[card.size || def?.size] ?? 1;
          const start = Number.isInteger(card.slot) && card.slot >= cursor && card.slot < 10 ? card.slot : cursor;
          item.style.gridColumn = (start + 1) + " / span " + width;
          cursor = start + width;
        }
        item.append(def ? snapshotArt(card, def, skill, true) : el("span", "history-missing", "?"));
        item.append(el("span", "history-name", name));
        tray.append(item);
      }
      area.append(tray);
    }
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
    return nav;
  }

  async function show(row, offset = 0) {
    const token = ++selection;
    detail.textContent = "正在读取阵容…";
    try {
      catalog ??= definitions();
      const [{ battles, latest, total }, defs] = await Promise.all([
        request({ action: "detail", id: row.id, offset, limit: pageSize }), catalog,
      ]);
      if (selection !== token) return;
      if (offset && !battles.length) return show(row);
      const column = el("div", "history-column");
      const timeline = el("div", "history-timeline");
      const board = el("div", "history-loadout");
      column.append(el("h3", "", "PvP · " + total), timeline);
      if (total > pageSize) column.append(pager(offset, total, start => show(row, start), "场次"));
      detail.replaceChildren(column, board);
      for (const battle of battles) {
        const result = { win: "胜利", loss: "失败" }[battle.result] ?? "未确认";
        const entry = button("", () => {
          for (const other of timeline.children) other.setAttribute("aria-pressed", String(other === entry));
          renderBattle(board, battle, defs, false);
        }, "history-fight");
        const opening = battle.opponent;
        const later = battle.duringCombat?.opponent;
        // The profile may arrive after the first frame. Keep rank and name from one sample.
        const opponent = !opening || (!opening.name && later?.name && opening.hero === later.hero)
          ? later : opening;
        entry.append(el("span", "", "第 " + (battle.day ?? "?") + " 天 · " + (battle.hour ?? "?") + " 时"),
          el("strong", battle.result, result), el("span", "", opponent?.name || "未知对手"),
          el("small", "", heroes[opponent?.hero] ?? opponent?.hero ?? "英雄未知"),
          el("small", "", rankText(opponent)));
        timeline.append(entry);
      }
      if (battles.length) timeline.firstElementChild.click();
      else renderBattle(board, latest, defs, true);
    } catch {
      if (selection === token) detail.replaceChildren(button("详情读取失败，点按重试", () => show(row, offset)));
    }
  }

  function rankText(value) {
    return [tiers.get(value?.rank) ?? value?.rank ?? "段位未知", value?.division, value?.rating]
      .filter(v => v != null).join(" ");
  }

  function runSummary(row) {
    const seconds = Math.floor(row.observedDurationMs / 1000);
    const duration = Number.isFinite(row.observedDurationMs) && seconds >= 0
      ? "观测 " + Math.floor(seconds / 60) + "分" + String(seconds % 60).padStart(2, "0") + "秒" : "时长未知";
    const mode = { Ranked: "排位", Unranked: "普通" }[row.mode] ?? row.mode ?? "模式未知";
    const delta = Number.isFinite(row.ratingDelta)
      ? (row.ratingDelta > 0 ? "+" : "") + row.ratingDelta : "未知";
    return [el("small", "history-meta", mode + " · " + duration),
      el("small", "history-meta", rankText(row.endRank ?? row.firstRank) + " · 积分变化 " + delta)];
  }

  async function archive(select, offset = 0, refresh = false) {
    const token = ++generation;
    ++selection;
    returnToList();
    detail.replaceChildren();
    const sidebar = el("div", "history-sidebar");
    const list = el("div", "history-runs", "正在读取本机记录…");
    sidebar.append(select, list);
    content.replaceChildren(sidebar, detail);
    try {
      const { runs, total, heroes: names, writeFailed } = await request({
        action: "list", refresh, hero: select.value, offset, limit: pageSize,
      });
      if (generation !== token) return;
      if (!runs.length && offset) return archive(select);
      if (writeFailed) status.textContent = "最近一次保存失败";
      clear.hidden = !names.length;
      const hero = select.value;
      select.replaceChildren(new Option("全部英雄", ""));
      for (const name of new Set([...names, hero])) {
        if (name) select.add(new Option(heroes[name] ?? name, name));
      }
      select.value = hero;
      if (!runs.length) {
        if (hero) list.textContent = "该英雄暂无本机对局";
        else {
          const empty = el("div", "history-empty");
          empty.append(el("h2", "", "暂无本机对局"), el("p", "", "进入对局后，插件会自动记录可用阵容。"));
          content.replaceChildren(empty);
        }
        return;
      }
      list.replaceChildren();
      for (const row of runs) {
        const item = button("", () => {
          if (matchMedia("(max-width: 760px)").matches) {
            title.textContent = (heroes[row.hero] ?? row.hero) + " · 第 " + row.day + " 天";
            root.classList.add("show-detail");
          }
          for (const other of list.children) other.setAttribute("aria-pressed", String(other === item));
          void show(row);
        }, "history-run");
        item.append(el("strong", "", heroes[row.hero] ?? row.hero),
          el("span", "history-score", row.wins == null || row.losses == null ? "胜负未知" : row.wins + "胜 " + row.losses + "负"),
          el("small", "", stamp(row.time)), el("small", "", "第 " + row.day + " 天"), ...runSummary(row));
        if (!row.finished) item.append(el("small", "history-unfinished", "未确认结束"));
        list.append(item);
      }
      sidebar.append(pager(offset, total, start => archive(select, start)));
      list.firstElementChild.setAttribute("aria-pressed", "true");
      await show(runs[0]);
    } catch {
      if (generation === token) {
        const error = el("div", "history-empty");
        error.append(el("p", "", "本机记录读取失败"), button("重试", open));
        content.replaceChildren(error);
      }
    }
  }

  async function open() {
    dismissCard();
    root.hidden = false;
    clear.hidden = confirm.hidden = true;
    status.textContent = "本机共享 · 保留最近 100 局已结算记录";
    const select = el("select", "plate");
    select.setAttribute("aria-label", "英雄筛选");
    select.onchange = () => archive(select);
    await archive(select, 0, true);
  }

  function hide() {
    dismissCard();
    generation++;
    selection++;
    catalog = null;
    art.reset();
    detail.replaceChildren();
    root.hidden = true;
    content.replaceChildren();
  }
  return { open, hide };
}
