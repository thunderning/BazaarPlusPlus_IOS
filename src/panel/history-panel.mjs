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

  async function inspectCard(card, def, { labels, previews }, skill) {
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
    const info = el("div", "history-info", fallback
      ? "没有逐场记录 · 最后一次本方阵容" : "本方阵容");
    const time = battle.time ? stamp(battle.time) : "时间未知";
    info.append(el("small", "", time));
    target.replaceChildren(info);
    for (const [key, label] of [["board", "棋盘"], ["skills", "技能"]]) {
      const cards = battle.cards?.[key];
      target.append(el("h3", "", label));
      if (!cards?.length) {
        target.append(el("p", "history-placeholder", Array.isArray(cards) ? label + "为空" : label + "未采集"));
        continue;
      }
      const tray = el("div", "history-" + key);
      const skill = key === "skills";
      let cursor = 0;
      for (const card of [...cards].sort((a, b) => (a.slot ?? 99) - (b.slot ?? 99))) {
        const def = defs.rows.get(card.id);
        const name = def?.name ?? "未知卡牌";
        const item = button("", () => inspectCard(card, def, defs, skill), "history-card");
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
      target.append(tray);
    }
    target.append(el("p", "history-opponent", "点按卡牌查看详情 · 对手数据未采集"));
    target.scrollTop = 0;
  }

  async function show(row) {
    const token = ++selection;
    detail.textContent = "正在读取阵容…";
    try {
      catalog ??= definitions();
      const [{ battles, latest }, defs] = await Promise.all([request({ action: "detail", id: row.id }), catalog]);
      if (selection !== token) return;
      const timeline = el("div", "history-timeline");
      const board = el("div", "history-loadout");
      detail.replaceChildren(timeline, board);
      timeline.append(el("h3", "", "PvP · " + battles.length));
      for (const battle of [...battles].reverse()) {
        const result = { win: "胜利", loss: "失败" }[battle.result] ?? "未确认";
        const entry = button("", () => {
          for (const other of timeline.querySelectorAll("button")) other.setAttribute("aria-pressed", String(other === entry));
          renderBattle(board, battle, defs, false);
        }, "history-fight");
        entry.append(el("span", "", "第 " + battle.day + " 天"), el("strong", battle.result, result));
        timeline.append(entry);
      }
      if (battles.length) timeline.querySelector("button").click();
      else renderBattle(board, latest, defs, true);
    } catch {
      if (selection === token) detail.replaceChildren(button("详情读取失败，点按重试", () => show(row)));
    }
  }

  function archive(runs) {
    const sidebar = el("div", "history-sidebar");
    const select = el("select", "plate");
    select.setAttribute("aria-label", "英雄筛选");
    select.add(new Option("全部英雄", ""));
    for (const name of new Set(runs.map(row => row.hero))) {
      select.add(new Option(heroes[name] ?? name, name));
    }
    const list = el("div", "history-runs");
    const footer = el("div", "history-pages");
    sidebar.append(select, list, footer);
    content.replaceChildren(sidebar, detail);
    function render(start) {
      const rows = runs.filter(row => !select.value || row.hero === select.value);
      const end = Math.min(start + pageSize, rows.length);
      list.replaceChildren();
      list.scrollTop = 0;
      for (const row of rows.slice(start, end)) {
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
          el("small", "", stamp(row.time)), el("small", "", "第 " + row.day + " 天"));
        if (!row.finished) item.append(el("small", "history-unfinished", "未确认结束"));
        list.append(item);
      }
      const prev = button("", () => render(start - pageSize));
      const next = button("", () => render(end));
      prev.setAttribute("aria-label", "较新");
      next.setAttribute("aria-label", "较早");
      prev.disabled = !start;
      next.disabled = end === rows.length;
      footer.replaceChildren(prev, el("span", "", (start + 1) + "–" + end + " / " + rows.length), next);
      list.firstElementChild?.click();
      returnToList();
    }
    select.onchange = () => render(0);
    render(0);
  }

  async function open() {
    const token = ++generation;
    dismissCard();
    returnToList();
    root.hidden = false;
    clear.hidden = confirm.hidden = true;
    status.textContent = "本机共享 · 保留最近 100 局已结算记录";
    content.textContent = "正在读取本机记录…";
    try {
      const { runs, writeFailed } = await request({ action: "list" });
      if (token !== generation) return;
      if (writeFailed) status.textContent = "最近一次保存失败";
      clear.hidden = !runs.length;
      if (!runs.length) {
        const empty = el("div", "history-empty");
        empty.append(el("h2", "", "暂无本机对局"), el("p", "", "进入对局后，插件会自动记录本方阵容。"));
        content.replaceChildren(empty);
      } else archive(runs);
    } catch {
      if (token === generation) {
        const error = el("div", "history-empty");
        error.append(el("p", "", "本机记录读取失败"), button("重试", open));
        content.replaceChildren(error);
      }
    }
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
