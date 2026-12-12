import { cardArt, createArtCache } from "./card-art.mjs";
import { enchantmentLabel } from "./catalog-data.mjs";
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
const stamp = value => new Date(value).toLocaleString("zh-CN", {
  month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false,
});

export function createHistoryPanel(root, native, sharedCatalog) {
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
  back.onclick = returnToList;
  const detail = el("section", "history-detail");
  let selection = 0;
  let catalog;
  const art = createArtCache();

  async function definitions() {
    const shared = sharedCatalog.getAny();
    if (shared?.rows instanceof Map) return shared;
    const source = await fetch("catalog.json").then(response => response.json());
    const rows = new Map(source.cards.map(({ id, name, art, currentArt }) => [id, { name, art, currentArt }]));
    return { rows, labels: source.labels };
  }

  function renderBattle(target, battle, { rows, labels }, fallback) {
    const info = el("div", "history-info", fallback
      ? "没有逐场记录 · 最后一次本方阵容" : "本方阵容");
    const time = battle.time ? stamp(battle.time) : "时间未知";
    info.append(el("small", "", time));
    target.replaceChildren(info);
    const inspect = el("div", "history-inspect", "点按卡牌查看品阶与附魔");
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
        const def = rows.get(card.id);
        const name = def?.name ?? "未知卡牌";
        const tier = { Bronze: "青铜", Silver: "白银", Gold: "黄金", Diamond: "钻石",
          Legendary: "传说" }[card.tier] ?? "品阶未知";
        const item = button("", () => {
          const enchantment = enchantmentLabel(card.enchantment, labels);
          inspect.textContent = [def?.name ?? card.id, tier, enchantment].filter(Boolean).join(" · ");
        }, "history-card");
        if (!skill) {
          const width = { Small: 1, Medium: 2, Large: 3 }[card.size] ?? 1;
          const start = Number.isInteger(card.slot) && card.slot >= cursor && card.slot < 10 ? card.slot : cursor;
          item.style.gridColumn = (start + 1) + " / span " + width;
          cursor = start + width;
        }
        if (def && (skill || (card.tier && card.size))) {
          item.append(cardArt({ ...def, type: skill ? "Skill" : "Item", size: card.size, tier: card.tier }, true, art));
        } else {
          item.append(el("span", "history-missing", "?"));
        }
        item.append(el("span", "history-name", name));
        tray.append(item);
      }
      target.append(tray);
    }
    target.append(inspect, el("p", "history-opponent", "对手数据未采集"));
    target.scrollTop = 0;
  }

  async function show(row) {
    const token = ++selection;
    detail.textContent = "正在读取阵容…";
    try {
      catalog ??= definitions().catch(() => ({ rows: new Map() }));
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
