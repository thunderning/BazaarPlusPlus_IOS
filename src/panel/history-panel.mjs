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
const heroName = key => typeof key === "string" && Object.prototype.hasOwnProperty.call(heroes, key) ? heroes[key] : null;
const hasCards = sample => [sample?.cards?.board, sample?.cards?.skills].some(cards => Array.isArray(cards) && cards.length);
const opponentName = sample => heroName(sample?.hero) && typeof sample.name === "string" ? sample.name.trim() : "";
const bounded = (number, min, max) => Number.isInteger(number) && number >= min && number <= max;
const tiers = new Map(Object.entries({
  Bronze: "青铜", Silver: "白银", Gold: "黄金", Diamond: "钻石", Legendary: "传说",
}));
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
    if (closeEvents) return closeEvents();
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
  clear.onclick = () => dialog("清除本机所有账号的历史对局和采录事件？收藏和备注会保留。此操作无法撤销。",
    "确认清除", { action: "clear" }, open);

  function actions(row, battle, entry, info, fallback, skills) {
    const { select, offset, favorites } = view;
    const refresh = () => archive(select, offset, !favorites, favorites);
    const group = el("div", "history-actions");
    info.append(group);
    const replay = button("回放", null);
    replay.disabled = true;
    replay.title = "暂不支持棋盘回放，可在更多查看采录事件";
    replay.append(el("small","","暂未开放"));
    const controls = [button("技能",skills), replay];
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
          group.append(edit, button("取消收藏", () => dialog("移除本场收藏和备注？原对局不受影响。",
            "确认取消收藏", { action: "remove", ...key }, refresh)));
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
          " 的整局、所有场次和采录事件？收藏会保留，删除无法撤销。", "确认删除", { action: "delete", id: row.id }, refresh));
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

  async function safeDefinitions() {
    let timer, pending;
    try {
      pending = catalog ??= Promise.resolve().then(definitions);
      const data = await Promise.race([pending, new Promise(resolve => { timer = setTimeout(resolve, 2000); })]);
      if (data?.rows instanceof Map && data.rows.size) return data;
    } catch {
      // A catalog failure must never invalidate verified event bytes.
    } finally { clearTimeout(timer); }
    if (catalog===pending) catalog = null;
    return { rows: new Map() };
  }

  function portrait(hero) {
    const icon = el("span","history-portrait");
    if (heroName(hero)) {
      const img = el("img","");
      img.src = "art/hero-" + hero + ".webp";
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
        counterpart = {card:peers[0],source:side + (phase==="开场" ? " · 战斗中" : " · 开场")};
    }
    return {card,def,open: parent => inspectCard(card,def,defs,key==="skills",side+" · "+phase,counterpart,{
      ...identity,side:opponent ? "opponent":"player",zone:key,position:cards.indexOf(card),instance:id,template:card.id,
    },parent)};
  }

  function renderBattle(target,battle,defs,fallback,row,entry) {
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
    actions(row,battle,entry,info,fallback,() => skillSheet(sides,defs));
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
    const sorted = [...cards].sort((a,b) => (a.slot ?? 99)-(b.slot ?? 99));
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

  async function show(row, offset = 0) {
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
      for (const battle of battles) {
        const result = { win: "胜利", loss: "失败" }[battle.result] ?? "未确认";
        const entry = button("", () => {
          for (const other of timeline.children) other.setAttribute("aria-pressed", String(other === entry));
          renderBattle(board, battle, defs, false, row, entry);
        }, "history-fight");
        const opening = battle.opponent;
        const later = battle.duringCombat?.opponent;
        // The profile may arrive after the first frame. Keep rank and name from one sample.
        const opponent = !opening || (!heroName(opening.hero) && heroName(later?.hero)) ||
          (!opponentName(opening) && opponentName(later) && opening.hero === later.hero) ? later : opening;
        const avatar = portrait(opponent?.hero);
        if (rankText(opponent,"simOpponent")) avatar.append(rankBadge(opponent, "simOpponent"));
        if (battle.result === "win" || battle.result === "loss")
          avatar.append(el("span", "history-result " + battle.result));
        entry.append(el("span","",(battle.favorite ? "★ " : "")+(battle.day ?? "?")+"天"),avatar);
        entry.setAttribute("aria-label",["第 "+battle.day+" 天 · "+battle.hour+" 时",result,
          opponentName(opponent),heroName(opponent?.hero),rankText(opponent,"simOpponent")].join(" "));
        timeline.append(entry);
      }
      if (battles.length) timeline.firstElementChild.click();
      else renderBattle(board, latest, defs, true, row);
      defs = await loading;
      if (selection!==token) return;
      detail.classList.remove("loading");
      if (battles.length) timeline.querySelector('[aria-pressed=true]').click();
      else renderBattle(board,latest,defs,true,row);
    } catch {
      if (selection === token) detail.classList.remove("loading");
      if (selection === token) detail.replaceChildren(button("详情读取失败，点按重试", () => show(row, offset)));
    }
  }

  function rankText(value, source) {
    if (!value || !source || (source === "rankResponse" ? value.source !== source ||
        !bounded(value.season, 1, 9999) : value.rankSource !== source) ||
        !tiers.has(value.rank) || !bounded(value.division, 0, 5) ||
        !bounded(value.rating, 1, 9999)) return "";
    return tiers.get(value.rank) + (value.division ? " " + value.division : "") + " · 评分 " + value.rating;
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
    const state = el("span", row.finished ? "history-complete" : "history-hourglass");
    state.setAttribute("role", "img");
    state.setAttribute("aria-label", row.finished ? "已结算" : row.current ? "记录中" : "未结算记录");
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

  async function probe(select, action = "probeStatus") {
    const token = switchSection("跨重启对照 · 仅本机");
    const box = el("section", "history-services");
    const top = el("div", "history-service-line");
    top.append(el("h2", "", "只读取证"), button("返回更多", () => services(select)));
    const message = el("p", "", "正在读取取证状态…");
    box.append(top, message);
    content.replaceChildren(box);
    try {
      const { active } = await request({action});
      if (token !== generation) return;
      message.textContent = active ? "取证中 · 最多 6 小时，重启后继续" : "取证已关闭 · 开始会覆盖旧日志";
      if (active) message.className = "history-online";
      const controls = el("div", "history-service-line");
      controls.append(button(active ? "停止取证" : "开始取证",
        () => probe(select, active ? "probeStop" : "probeStart")),
        button("清除取证", () => dialog("停止取证并删除本次日志和密钥？普通历史会保留。",
          "确认清除", {action:"probeClear"}, () => probe(select))));
      box.append(el("p", "", "比较候选局标识、账号和英雄的临时代号。取证只记录时间、事件与代号，不上传，不参与续写。"),
        controls, el("p", "", "开局后跨日、重启续局，再结算回大厅，使用同一英雄新开一局。"),
        el("p", "", "停止后仅取出 Library/Caches/BPPHistoryProbe.log。停止会删除密钥，日志自开始起保留至多 24 小时，过期后下次运行清理。"));
    } catch {
      if (generation === token) message.replaceChildren(button("取证操作失败，刷新状态", () => probe(select)));
    }
  }

  // The only inputs are checksum-verified local scalar rows. No access
  // to game objects, board renderers or the live run. Names come from the local catalog.
  function eventFrames(data) {
    if (![1,2,3].includes(data.version) || !bounded(data.events,1,32768) || !bounded(data.frames,1,16384) ||
        typeof data.records !== "string" || data.records.length > 349528) throw Error();
    const binary = atob(data.records);
    const bytes = new Uint8Array(binary.length);
    for (let i=0;i<binary.length;i++) bytes[i] = binary.charCodeAt(i);
    if (bytes.length !== data.events * 8) throw Error();
    const view = new DataView(bytes.buffer);
    const groups = [];
    let deaths = 0;
    for (let i=0; i<bytes.length; i+=8) {
      const index = view.getUint16(i,true);
      const last = groups[groups.length-1];
      if (index >= data.frames || index < last?.index || !bounded(bytes[i+2],1,data.version===1 ? 16 : 22)) throw Error();
      const kind = bytes[i+2], flags = bytes[i+3], value = view.getInt32(i+4,true);
      if (kind === 10) deaths++;
      const limit = data.version===3 ? 55 : 18;
      if (kind===16 ? flags>7 : kind===10 ? flags>1 || value :
          kind===17 ? flags>=14 : kind>=18 ? !flags :
          kind===8 && data.version>=2 ? flags>limit :
          flags || (value && !(data.version===3 && [1,7,9].includes(kind)))) throw Error("fields");
      if (index !== last?.index) groups.push({index, rows:[]});
      groups[groups.length-1].rows.push({kind,flags,value});
    }
    if (deaths!==1) throw Error("death");
    return groups;
  }

  // v2 stored compact indices. v3 stores 13334 EActionCommandType values.
  const legacyActions = ["","充能","摧毁","冻结","加速","装填","减速","变形","施加灼烧","造成伤害",
    "治疗","施加剧毒","施加再生","施加护盾","施加怒气","强制使用","附魔","卡牌属性变化","玩家属性变化"];
  const traceActions = ["","添加标签","移除标签","启动沙暴","充能","摧毁","禁用","强制使用","冻结","加速",
    "卡牌属性变化","装填","减速","附魔","变形","升级","发牌","修改时间","安排遭遇","生成卡牌",
    "开始战斗","取消遭遇","施加灼烧","移除灼烧","造成伤害","偷取金币","治疗","施加喜悦","移除喜悦","降低生命上限",
    "提高生命上限","玩家属性变化","施加剧毒","移除剧毒","施加再生","移除再生","施加护盾","移除护盾","退出替换","移除附魔",
    "开始飞行","停止飞行","修复","变形（已摧毁）","随机添加标签","切换头像","重置头像","施加怒气","移除怒气","刷新",
    "施加节奏","移除节奏","加入排除列表","移出排除列表","设置下小时生成条件","缩小"];
  const sideNames = ["本方","对方"];
  const generic = row => row.kind >= 7 && row.kind <= 9 && !row.flags && !row.value;

  function eventSummary(groups, data) {
    const life = [[],[]], crit = [], reduced = [], deaths = [], effects = [], attributes = [];
    const cards = new Map();
    let total = 0, commands = 0, sources = 0, targets = 0;
    function card(code) {
      if (!code) return;
      const alias = code & 255;
      if (!alias || code<1 || code>767 || (cards.get(alias)>255 && code>255 && cards.get(alias)!==code))
        throw Error("alias");
      if (!cards.has(alias) || code > 255) cards.set(alias,code);
    }
    // Store frame positions separately from the original physical frame numbers.
    groups.forEach(({rows},i) => {
      for (const {kind,flags,value} of rows) {
        if (kind===16) {
          life[flags & 1].push({i,value});
          if (flags & 2) crit.push(i);
          if (flags & 4) reduced.push(i);
        } else if (kind===10) deaths.push(i);
        else if ((kind===1 || kind===7 || kind===9) && value) {
          card(value);
          if (kind!==1) effects.push(i);
        } else if (kind===8) {
          total++;
          if (flags) commands++;
          if (value & 65535) sources++;
          if (value >>> 16) targets++;
          if (flags || value) effects.push(i);
          card(value & 65535);
          if (![1025,1026].includes(value >>> 16)) card(value >>> 16);
        } else if (kind>=17) {
          attributes.push(i);
          if (kind>=18) card(flags);
        }
      }
    });
    const names = new Map();
    if (data.version===3) {
      if (!data.templates || typeof data.templates!=="object" || Array.isArray(data.templates)) throw Error("table");
      for (const [key,id] of Object.entries(data.templates)) {
        const code = Number(key), alias = code & 255;
        if (String(code)!==key || typeof id!=="string" ||
            !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(id) || !/[1-9a-f]/i.test(id) ||
            !bounded(code,257,767) || !alias || !cards.has(alias) ||
            (cards.get(alias)>255 && cards.get(alias)!==code)) throw Error();
        cards.set(alias,code);
      }
    }
    function actor(code) {
      if (code>=1025) return sideNames[code-1025] + "玩家";
      const alias = code & 255;
      const side = ["",...sideNames][(cards.get(alias) ?? code) >> 8];
      return side + (names.get(alias) || "卡") + " #" + alias;
    }
    const mapped = [...cards.values()].filter(n => n>255).length;
    function coverage() {
      let coverage = "v1 旧档缺少来源与目标，未保存动作和属性";
      if (data.version>=2) {
        coverage = data.version===2 ? "v2 旧档未保存卡名" :
          cards.size ? "v3 卡名 " + names.size + "/" + cards.size : "v3 未记录卡号";
        if (cards.size) coverage += " · 阵营 " + mapped + "/" + cards.size;
        coverage += total ? " · 动作 " + commands + "/" + total + " · 来源 " + sources + "/" + total +
          " · 目标 " + targets + "/" + total : " · 无效果执行记录";
        coverage += " · 属性 " + attributes.length + " 条";
      }
      return coverage;
    }
    return {life,crit,reduced,deaths,effects,attributes,actor,coverage,names};
  }

  function eventText({kind,flags,value}, version, actor) {
    const side = sideNames[flags & 1];
    if (kind === 17) return side + " · " + ["生命","最大生命","护盾","灼烧","剧毒","生命再生","怒气"][flags >> 1] + " = " + value;
    if (kind >= 18) return actor(flags) + " · " + ["弹药","冻结","加速","减速","伤害"][kind-18] + " = " + value;
    if (kind === 16) return side + " · 生命变化 " + (value>0 ? "+" : "") + value + (flags & 2 ? " · 暴击" : "") + (flags & 4 ? " · 已减伤" : "");
    if (kind === 10) return side + " · 阵亡";
    if (kind === 8 && version >= 2) {
      const action = (version===3 ? traceActions : legacyActions)[flags] || "动作未识别";
      const from = value & 65535, to = value >>> 16;
      if (!from && !to) return action;
      return action + " · " + (from ? actor(from) : "来源未记录") + " → " + (to ? actor(to) : "目标未记录");
    }
    const title = ["","支付代价","移除卡牌属性","任务完成","任务更新","卡牌变形","还原变形","光环执行",
      "效果执行","效果触发","","沙暴倒计时","沙暴开始","野怪金币","野怪经验","卡牌附魔"][kind];
    return value ? title + " · " + actor(value) : title;
  }

  const traceIssues = new Map([
    ["missing", "此场已不在最近采录中，请返回刷新。"],
    ["version", "不支持此采录版本。"],
    ["invalid", "采录校验失败。"],
    ["header", "采录头或长度异常。"], ["digest", "采录摘要不匹配。"],
    ["row", "对局身份、时间或战果不符。"], ["templates", "模板表校验失败。"],
    ["events", "事件字段异常。"], ["death", "阵亡记录不完整。"],
    ["read", "无法读取本机采录，请返回重试。"],
  ]);
  let closeEvents;
  async function inspectEvents(select,row) {
    const token = switchSection("采录事件 · 本机只读");
    const box = el("section", "history-services");
    const top = el("div", "history-service-line");
    const message = el("p", "", "正在核对场次…");
    const body = el("div", "");
    let timer, stopped = false;
    closeEvents = () => {
      document.removeEventListener("visibilitychange", onVisibility);
      clearTimeout(timer);
      closeEvents = null;
      if (generation === token) traceTest(select,"traceStatus",row);
    };
    top.append(el("h2", "", stamp(row.time) + " · 事件查看"), button("返回采录", closeEvents));
    box.append(top,message,body);
    content.replaceChildren(box);
    const current = () => !stopped && token === generation && box.isConnected;
    function onVisibility() { if (document.hidden) stop(); }
    document.addEventListener("visibilitychange", onVisibility);
    const stop = (reason = "查看已中断，请返回采录重试。") => {
      if (!current()) return;
      stopped = true;
      clearTimeout(timer);
      body.replaceChildren();
      message.textContent = reason;
    };
    let data;
    try {
      data = await request({action:"traceInspect",run:row.run,battle:row.battle});
    } catch { return stop(); }
    if (!current()) return;
    if (document.hidden) return stop();
    if (!data || data.issue) return stop((traceIssues.get(data?.issue) ?? traceIssues.get("read")) + " [N-" + (traceIssues.has(data?.issue) ? data.issue : "read") + "]");
    if (row.run !== data.run || row.battle !== data.battle || row.time !== data.time ||
        row.frames !== data.frames || row.events !== data.events || row.version !== data.version)
      return stop("采录与所选场次不符，请返回刷新。 [J-row]");
    let groups, stats, warning = "";
    try { groups = eventFrames(data); }
    catch (e) { return stop(e.message==="death" ? "阵亡记录异常 [J-death]" : "事件解码失败 [J-decode]"); }
    try { stats = eventSummary(groups,data); }
    catch { return stop("卡号或模板表异常 [J-templates]"); }
    if (data.version===3 && Object.keys(data.templates).length) {
      try {
        const { rows } = await safeDefinitions();
        if (!current()) return;
        if (document.hidden) return stop();
        if (!rows.size) throw Error();
        for (const [code,id] of Object.entries(data.templates)) {
          const name = rows.get(id.toLowerCase())?.name;
          if (typeof name==="string" && name) stats.names.set(code & 255,name);
        }
      } catch { warning = " · 图鉴不可用 [J-catalog]"; }
    }
    try {
      box.classList.add("event-view");
      message.textContent = stats.coverage() + warning;
      body.className = "event-body";
      const summary = el("div","event-summary");
      const detail = el("div","event-detail");
      const important = groups.map((g,i) => g.rows.some(r => !generic(r)) ? i : -1).filter(i => i>=0);
      const all = groups.map((_,i) => i);
      let visible = important.length ? important : all;
      let at = 0, running = false;
      const controls = el("div","history-service-line event-controls");
      const label = el("strong","");
      const list = el("div","event-rows");
      const slider = el("input","");
      slider.type = "range";
      slider.min = 0;
      slider.setAttribute("aria-label","事件帧");
      const prev = button("上帧", () => move(at-1));
      const next = button("下帧", () => move(at+1));
      const auto = button("自动浏览", () => move(at === visible.length-1 ? 0 : at,!running));
      controls.append(label,prev,auto,next);
      detail.append(controls,slider,list);
      body.append(summary,detail);
      slider.oninput = () => move(Number(slider.value));
      summary.append(el("strong","","战况 · 点击循环跳转"));
      function jump(title,positions) {
        if (!positions.length) return;
        const unique = [...new Set(positions)];
        summary.append(button(title, () => {
          const index = unique.find(i => i>visible[at]) ?? unique[0];
          move(visible.indexOf(index));
        }));
      }
      stats.life.forEach((rows,side) => {
        if (!rows.length) return;
        const max = rows.reduce((a,b) => Math.abs(a.value) >= Math.abs(b.value) ? a : b);
        jump(sideNames[side] + "生命变化 " + rows.length + " 次", rows.map(r => r.i));
        jump(sideNames[side] + "最大单次 " + (max.value>0 ? "+" : "") + max.value + " · #" + groups[max.i].index,[max.i]);
      });
      for (const [title,positions] of [["暴击",stats.crit],["已减伤",stats.reduced],["效果详情",stats.effects],["属性",stats.attributes]])
        jump(title + " " + positions.length + " 次",positions);
      jump("阵亡 · #" + groups[stats.deaths[0]].index,stats.deaths);
      if (important.length && important.length<all.length) {
        const mode = button("显示全部事件帧", () => {
          const index = visible[at];
          visible = visible===all ? important : all;
          mode.textContent = visible===all ? "仅看重点帧" : "显示全部事件帧";
          const position = visible.findIndex(i => i>=index);
          move(position<0 ? 0 : position);
        });
        summary.append(mode);
      }
      summary.append(el("small","",data.version===1 ? "仅含实录片段，同帧不代表因果。" :
        "同帧不代表因果。卡号仅本场有效，卡名与阵营取自采样。"));
      function move(index,play=false) {
        try { display(index,play); }
        catch { stop("事件绘制失败 [J-render]"); }
      }
      function display(index,play) {
        if (!current()) return;
        if (document.hidden) return stop();
        clearTimeout(timer);
        at = index;
        running = play && at < visible.length-1;
        if (running) timer = setTimeout(() => move(at+1,true),500);
        auto.textContent = running ? "暂停" : "自动浏览";
        prev.disabled = !at;
        next.disabled = at === visible.length-1;
        auto.disabled = visible.length===1;
        slider.max = visible.length-1;
        slider.value = at;
        const group = groups[visible[at]];
        label.textContent = (visible.length<all.length ? "重点帧 #" : "帧 #") + group.index + " · " + (at+1) + "/" + visible.length;
        list.replaceChildren();
        const rows = [];
        let skipped = 0;
        for (const row of group.rows) {
          if (generic(row)) { skipped++; continue; }
          const last = rows[rows.length-1];
          if ((row.kind===7 || row.kind===9) && row.kind===last?.kind && row.value===last.value) last.count++;
          else rows.push({...row,count:1});
        }
        let count = 0;
        function more() {
          const end = Math.min(count+64,rows.length);
          while (count < end) {
            const event = rows[count++];
            list.append(el("p",event.kind===16 ? "history-online" : "",eventText(event,data.version,stats.actor) +
              (event.count>1 ? " × " + event.count : "")));
          }
          if (count<rows.length) list.append(button("更多同帧记录", e => { e.currentTarget.remove(); more(); }));
          else if (skipped) list.append(el("p","event-folded",(rows.length ? "另有 " : "") + skipped + " 条效果未记录详情"));
        }
        more();
        list.scrollTop = 0;
        box.scrollTop = 0;
      }
      move(0);
    } catch { stop("事件绘制失败 [J-render]"); }
  }

  async function nativeProbe(select, action = "nativeStatus", focus) {
    const token = switchSection("原生回放探针");
    const box = el("section", "history-services");
    const top = el("div", "history-service-line");
    top.append(el("h2", "", "原生回放探针"), button("返回更多", () => services(select)));
    const status = el("p", "", "读取本机记录…");
    box.append(top, status);
    content.replaceChildren(box);
    try {
      const { active, supported, rows, error, playReason, playAllowed } = await request({ action });
      if (generation !== token) return;
      status.textContent = !supported ? "仅支持 1.0.10 (13334)" :
        (active ? "已开启 · 最多 6 小时，重启关闭" : "已关闭") + " · " + rows.length + " 场 " + error;
      if (!supported) return;
      const controls = el("div", "history-service-line");
      controls.append(button(active ? "关闭探针" : "开启探针", () => nativeProbe(select, active ? "nativeStop" : "nativeStart")),
        button("刷新", () => nativeProbe(select)));
      box.append(controls, el("p", "", "PvP 前开启，战后停留片刻。仅本机保存完整三段消息，可能含玩家信息，删局清理。实验播放可能卡住，需重启游戏。摘要中 -1 表示空引用。"));
      const diagnostic = text => {
        const p = el("p", "", text);
        p.style.cssText = "overflow-wrap:anywhere;word-break:break-word;line-height:1.4";
        return p;
      };
      for (const row of rows) {
        const line = el("div", "history-service-line");
        line.style.flexWrap = "wrap";
        const buttons = el("div", "");
        buttons.style.cssText = "display:flex;flex-wrap:wrap;gap:8px;align-items:center;min-width:0";
        line.append(el("h3", "", new Date(row.time * 1000).toLocaleString() + " · " + row.battle.slice(0, 8)));
        box.append(line);
        const result = el("p", "", row.reason);
        if (row.packed) buttons.append(button("重建校验", async e => {
          const target = e.currentTarget;
          target.disabled = true;
          result.textContent = "校验中…";
          try {
            const check = await request({ action:"nativeRead", run:row.run, battle:row.battle });
            result.textContent = check.result + " · 读取 " + check.read + " ms · 重建 " + check.decode + " ms";
          } catch { result.textContent = "无法重建，请重试"; }
          finally { target.disabled = false; }
        }));
        if (row.packed) {
          const reason = diagnostic(playAllowed === true ? "" : "已禁用 · " + (playReason || "播放条件未知"));
          const play = button("实验播放", async () => {
            play.disabled = true;
            reason.textContent = "正在复核…";
            try {
              const answer = await request({action:"nativePlay", run:row.run, battle:row.battle,
                position:line.getBoundingClientRect().top});
              if (generation !== token) return;
              reason.textContent = answer.started ? "正在准备回放…" : "已禁用 · " + (answer.reason || "请刷新后重试");
            } catch { reason.textContent = "启动失败，请刷新后重试"; }
          });
          play.disabled = playAllowed !== true;
          if (focus?.run === row.run && focus.battle === row.battle) {
            line.dataset.replayFocus = "true";
            requestAnimationFrame(() => {
              if (generation !== token || !line.isConnected) return;
              line.scrollIntoView({block:"center"});
              const y = Number(focus.position);
              let parent = line.parentElement;
              while (parent && parent !== root && parent.scrollHeight <= parent.clientHeight) parent = parent.parentElement;
              if (parent && y > 0 && y < innerHeight - 44) parent.scrollTop += line.getBoundingClientRect().top - y;
            });
          }
          const recent = diagnostic("最近检查 · " + (row.lastCheck || "暂无"));
          const check = button("检查播放条件", async () => {
            check.disabled = true;
            recent.textContent = "正在检查…";
            try {
              const answer = await request({ action:"nativePlayCheck", run:row.run, battle:row.battle });
              if (generation !== token) return;
              play.disabled = answer.allowed !== true;
              reason.textContent = play.disabled ? "已禁用 · " + (answer.reason || "播放条件未知") : "";
              recent.textContent = "最近检查 · " + (answer.reason || (answer.allowed === true ? "可以播放" : "播放条件未知"));
            } catch {
              recent.textContent = "检查失败，请刷新后重试";
            } finally { check.disabled = false; }
          });
          buttons.append(play, check);
          line.append(buttons);
          box.append(reason, recent, diagnostic("最近播放结果 · " + (row.lastPlay || "暂无")));
        }
        const raw = row.sizes.reduce((a,b) => a+b, 0);
        box.append(el("p", "", (row.newSim ? "PvP 新对象" : "未确认新对象") + " · " + row.source + " · 观察 " + row.window + " ms"),
          el("p", "", "开 / 战 / 收 " + (row.sizes.join(" / ") || "—") + " B · 原始 " + raw + " B · gzip " + row.packed +
            " B · 序列化 " + row.encode + " ms · 写盘 " + row.write + " ms"),
          el("p", "", Object.entries(row.summary).filter(([k]) => k !== "frameDigest").map(([k,v]) => k + " " + JSON.stringify(v)).join(" · ")), result);
      }
    } catch { status.textContent = "无法读取本机探针记录"; }
  }

  async function traceTest(select, action = "traceStatus", focus) {
    const token = switchSection("回放采录 · 仅本机");
    const box = el("section", "history-services");
    const top = el("div", "history-service-line");
    top.append(el("h2", "", "回放采录测试"), button("返回更多", () => services(select)));
    const status = el("p", "", "正在读取状态…");
    box.append(top, status);
    content.replaceChildren(box);
    try {
      const { active, supported, log } = await request({action});
      if (token !== generation) return;
      status.textContent = !supported ? "仅支持游戏 1.0.10 (13334)" :
        active ? "采录中 · 最多 6 小时，重启停止" : "采录已关闭";
      if (!supported) return;
      const controls = el("div", "history-service-line");
      controls.append(button(active ? "停止采录" : "开始采录",
        () => traceTest(select, active ? "traceStop" : "traceStart")),
        button("刷新", () => traceTest(select)));
      box.append(controls,
        el("p", "", "开局前开启，战后在此刷新。仅记录部分事件，暂不支持历史播放。删除对局会同时删除采录，收藏不另存。"),
        el("h3", "", "最近采录 · 从本机读取"));
      let recent;
      try { recent = await request({action:"traceRecent"}); }
      catch {
        if (token === generation) box.append(el("p", "", "本机记录读取失败，请刷新重试"));
        return;
      }
      if (token !== generation) return;
      if (!recent.length) box.append(el("p", "", "暂无通过校验的记录"));
      for (const row of recent) {
        const line = el("div","history-service-line");
        const inspect = button("查看事件", () => inspectEvents(select,row));
        line.append(el("p", "", stamp(row.time) + " · v" + row.version + " · " + row.frames + " 帧 · " + row.events + " 条事件"),inspect);
        box.append(line);
        if (focus?.run === row.run && focus?.battle === row.battle) {
          line.classList.add("selected-trace");
          inspect.focus();
          line.scrollIntoView({block:"center"});
        }
      }
      if (log.length) box.append(el("h3", "", "本次测试 · 重启清空"), el("p", "", log.join(" → ")));
    } catch {
      if (generation === token) status.textContent = "无法读取采录状态，请返回重试";
    }
  }

  async function services(select) {
    root.querySelector(".more-overlay")?.remove();
    const overlay = el("div","more-overlay");
    const box = el("section","history-services more-sheet");
    const health = el("p", "", "正在检查本地数据库…");
    const tools = el("div","history-service-line tools");
    tools.append(button("回放采录",()=>traceTest(select)),button("只读取证",()=>probe(select)),
      button("原生回放探针",()=>nativeProbe(select)));
    const close = button("返回对局",()=>{ dismissCard(); archive(select); });
    const heading = el("div","history-service-line");
    heading.append(health,close);
    box.append(el("h2","","更多"),heading);
    overlay.append(box);
    root.append(overlay);
    layer("more");
    try {
      const { enabled, queue } = await request({action:"services"});
      if (!overlay.isConnected) return;
      health.className = "history-online";
      health.textContent = "本地数据库已连接 · 普通对局可离线查看";
      const sharing = el("div", "history-service-line");
      const label = enabled ? "关闭" : "开启";
      sharing.append(el("h3", "", "BazaarDB 数据共享"), button("上传偏好 · " + (enabled ? "开" : "关"),
        () => dialog(label + "本机上传偏好？本版不会发送数据，后续上传需另行授权。",
          "确认" + label, { action:"uploadChoice", enabled:!enabled }, () => services(select))));
      const account = el("div", "history-service-line");
      const hint = el("p", "", "查看状态或解绑请登录 bazaarplusplus.com/account。插件不读取网站会话。");
      account.append(el("h3", "", "BPP 账号"), button("前往官网", async () => {
        try { await request({action:"accountSite"}); }
        catch { hint.textContent = "请手动在浏览器打开 bazaarplusplus.com/account。"; }
      }));
      box.append(sharing, el("p", "", "上传不可用 · 未发送 · 待处理 " + queue.pending + " · 失败 " + queue.failed),
        account, hint);
    } catch {
      if (overlay.isConnected) health.replaceChildren(button("本机设置读取失败，点按重试", () => services(select)));
    }
    if (!clear.hidden) tools.append(clear);
    box.append(tools);
  }

  async function ghosts(select, offset = 0) {
    const token = switchSection("幽灵 · 仅显示当前账号");
    detail.classList.remove("loading");
    const sidebar = el("div", "history-sidebar");
    const list = el("div", "history-runs", "读取缓存…");
    tabs(select,"ghost");
    sidebar.append(list);
    content.replaceChildren(sidebar, detail);
    try {
      const { available, rows, total } = await request({action:"ghosts", offset});
      if (generation !== token) return;
      if (!available || !rows.length) {
        const empty = el("div", "history-empty");
        empty.append(el("h2","","此账号尚无已保存的幽灵对战。"),
          el("p","","云端仅返回近 5 天最多 200 场；已保存的本地历史仍可继续浏览。"));
        if (!available) {
          const filter = root.querySelector(".history-filters > :nth-child(4)");
          filter.title = "幽灵同步不可用";
          filter.after(el("small","ghost-status","幽灵同步不可用"));
        }
        sidebar.replaceChildren();
        content.replaceChildren(sidebar, empty);
        empty.classList.add("history-ghost-empty");
        return;
      }
      list.replaceChildren();
      for (const row of rows) {
        const hero = heroName(row.hero) ?? "未知英雄";
        const visitor = row.display_name || "未知挑战者";
        const result = {win:"胜利", loss:"失败"}[row.result] ?? "未确认";
        const item = button("", () => render(true), "history-run");
        function render(expand) {
          for (const other of list.children) other.setAttribute("aria-pressed", String(other === item));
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
        if (!list.childElementCount) render(false);
        item.append(el("strong", "", hero), el("span", "history-score", result),
          el("small", "", visitor), el("small", "", "第 " + row.day + " 天 · " + row.hour + " 时"));
        list.append(item);
      }
      sidebar.append(pager(offset, total, start => ghosts(select, start)));
      list.firstElementChild.setAttribute("aria-pressed", "true");
    } catch {
      if (token === generation) list.replaceChildren(button("缓存读取失败，点按重试", () => ghosts(select, offset)));
    }
  }

  async function archive(select, offset = 0, refresh = false, favorites = false) {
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
      const { runs, total, heroes: names, writeFailed } = await request({
        action: favorites ? "favorites" : "list", refresh, hero: select.value, offset, limit: pageSize,
      });
      if (generation !== token) return;
      if (!runs.length && offset) return archive(select, Math.max(0, Math.ceil(total / pageSize) - 1) * pageSize, false, favorites);
      root.classList.toggle("write-failed",!!writeFailed);
      if (writeFailed) status.textContent = "最近一次保存失败";
      clear.hidden = favorites || (!names.length && !total);
      const hero = select.value;
      if (!favorites) select.replaceChildren(new Option("全部英雄", ""));
      for (const name of new Set(favorites ? [] : [...names, hero])) {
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
      for (const row of runs) {
        if (favorites) row.day = row.battle.day;
        const item = button("", () => {
          if (matchMedia("(max-width: 760px)").matches) {
            title.textContent = (heroName(row.hero) ?? "未知英雄") + " · 第 " + row.day + " 天";
            root.classList.add("show-detail");
          }
          for (const other of list.children) other.setAttribute("aria-pressed", String(other === item));
          void show(row);
        }, "history-run");
        const name = el("strong", "", heroName(row.hero) ?? "未知英雄");
        if (favorites) name.prepend(el("span", "history-star", "★ "));
        item.append(portrait(row.hero));
        if (!favorites) item.append(el("span","mode",({Ranked:"排位对局",Unranked:"普通对局"}[row.mode] ?? "对局")+" · "+row.day+"天"));
        if (favorites) {
          row.preview = el("small", "history-meta history-note", row.note || "暂无备注");
          item.append(name, el("span", "", "第 " + (row.day ?? "?") + " 天"),
            el("small", "history-meta", stamp(row.added) + " 收藏"), row.preview);
        } else item.append(name, el("small", "date", stamp(row.time)), runStatus(row));
        list.append(item);
      }
      sidebar.append(pager(offset, total, start => archive(select, start, false, favorites)));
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

  async function open(replayFocus) {
    // WebKit may open a fresh panel before the previous hide callback arrives.
    if (closeEvents) hide();
    root.classList.remove("write-failed");
    dismissDialog();
    while (dismissCard()) {}
    root.hidden = false;
    clear.hidden = true;
    status.textContent = "本机共享 · 保留最近 100 局已结算记录";
    const select = el("select", "plate");
    select.setAttribute("aria-label", "英雄筛选");
    select.onchange = () => archive(select);
    if (replayFocus?.battle) await nativeProbe(select, "nativeStatus", replayFocus);
    else await archive(select, 0, true);
  }

  function hide() {
    dismissDialog();
    while (dismissCard()) {}
    generation++;
    closeEvents?.();
    selection++;
    catalog = null;
    art.reset();
    detail.replaceChildren();
    root.hidden = true;
    content.replaceChildren();
  }
  return { open, hide, dismissCard: () => {
    if (!closeEvents) return dismissCard();
    closeEvents();
    return true;
  }};
}
