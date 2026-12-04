import { dotnet } from "./_framework/dotnet.js";

const native = globalThis.webkit?.messageHandlers?.catalog;
const title = document.querySelector("#scene-title");
const candidates = document.querySelector("#candidates");
const detail = document.querySelector("#event-detail");
const facets = {
  Small: "小型", Medium: "中型", Large: "大型", Weapon: "武器", Friend: "伙伴", Aquatic: "水系", Tool: "工具",
  Drone: "无人机", Vehicle: "载具", Food: "食物", Trap: "陷阱", Toy: "玩具", Potion: "药剂", Reagent: "试剂",
  Relic: "遗物", Dragon: "龙", Core: "核心", Tech: "科技", Dinosaur: "恐龙", Ray: "射线", Apparel: "服饰",
  Property: "地产", Loot: "战利品", Burn: "灼烧", Heal: "治疗", Regen: "生命再生", Shield: "护盾", Poison: "剧毒",
  Freeze: "冰冻", Haste: "加速", Slow: "减速", Crit: "暴击", Cooldown: "冷却", Damage: "伤害", Charge: "充能",
  Ammo: "弹药", Flying: "飞行", Multicast: "多重施放", Rage: "狂怒", Lifesteal: "吸血", Health: "生命值",
};
const percent = new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 2 });
let core, revision, sceneKey, selected = 0, loaded = false, refreshing, usingPrevious = false;

function element(tag, text, className) {
  const node = document.createElement(tag);
  node.textContent = text;
  if (className) node.className = className;
  return node;
}

function plain(text) {
  return text.replace(/<br\s*\/?>/gi, "\n")
    .replace(/<sprite[^>]*name=["']?([\w-]+)["']?[^>]*>/gi, (_, name) => facets[name] ?? name)
    .replace(/<\/?(?:color|size|b|i|u|nobr|link|style|indent|line-height|voffset|alpha|cspace|mspace|space|align|noparse|font|sprite)\b[^>]*>/gi, "");
}

function notice(text) {
  const node = element("p", text, "event-notice");
  node.setAttribute("role", "status");
  return node;
}

function rewardList(rewards) {
  const section = element("section", "", "event-rewards");
  const list = element("ul", "");
  section.append(element("h3", "奖励"), list);
  for (const reward of rewards) {
    const row = element("li", "");
    if (reward.source) row.append(element("p", plain(reward.source)));
    row.append(element("strong", reward.kind));
    if (reward.names.length) row.append(element("p", reward.names.map(plain).join("、")));
    if (reward.offerCount > 1)
      row.append(element("p", `生成 ${reward.offerCount} 个候选${reward.singlePick ? "，可选 1 个" : ""}`));
    if (reward.facets.length) row.append(element("p", reward.facets.map(value => {
      const key = value.replace(/^!/, "");
      const mechanic = key.endsWith("Reference") ? facets[key.slice(0, -"Reference".length)] : undefined;
      return (value.startsWith("!") ? "排除" : "") + (facets[key] ?? (mechanic ? `提及${mechanic}` : key));
    }).join(" · ")));
    if (reward.odds) {
      const chances = reward.odds.tiers.map(tier => `${tier.tier} ${percent.format(tier.percent)}%`).join(" · ");
      row.append(element("p", `第 ${reward.odds.day} 天品阶分布  ${chances}`, "event-odds"));
    } else if (reward.unconfirmedOdds) {
      row.append(element("p", "当日品阶分布未确认", "event-notice"));
    }
    list.append(row);
  }
  return section;
}

globalThis.renderEncounterScene = function renderScene() {
  const scene = globalThis.encounterScene ?? {};
  const inChoice = scene.role === "choice";
  const active = inChoice || scene.role === "current";
  const key = JSON.stringify([scene.role, scene.entries]);
  if (key !== sceneKey) {
    sceneKey = key;
    selected = 0;
    candidates.scrollTop = 0;
    detail.scrollTop = 0;
  }

  title.textContent = inChoice ? "候选事件" : active ? "当前事件" : "事件详情";
  candidates.hidden = !inChoice || !scene.entries?.length;
  candidates.replaceChildren();
  detail.replaceChildren();
  if (!active || !scene.entries?.length || !loaded) {
    detail.append(notice(!active ? "当前场景没有事件详情" : !loaded
      ? refreshing ? "正在加载事件资料…" : "事件资料未确认，请返回游戏后重试" : "候选事件未确认"));
    return;
  }

  let entries;
  try {
    const confirmedScene = usingPrevious ? { ...scene, mode: null } : scene;
    entries = JSON.parse(core.DescribeEncounters(JSON.stringify(confirmedScene)));
  } catch (error) {
    detail.append(notice("事件资料未确认"));
    console.error(error);
    return;
  }

  if (inChoice) {
    entries.forEach((entry, index) => {
      const control = element("button", entry?.title ? plain(entry.title) : `候选 ${index + 1}（名称未确认）`, "plate");
      control.type = "button";
      control.setAttribute("aria-pressed", String(selected === index));
      control.addEventListener("click", () => {
        selected = index;
        detail.scrollTop = 0;
        renderScene();
        candidates.children[index]?.focus({ preventScroll: true });
      });
      candidates.append(control);
    });
  }

  const entry = entries[selected];
  if (!entry) {
    detail.append(notice("此事件的说明和奖励未确认"));
    return;
  }
  detail.append(element("h2", entry.title ? plain(entry.title) : "事件名称未确认"));
  if (entry.description) detail.append(element("p", plain(entry.description), "event-description"));
  else detail.append(notice("事件说明未确认"));
  if (entry.rewards.length) detail.append(rewardList(entry.rewards));
  for (const message of entry.warnings) detail.append(notice(message));
  if (usingPrevious) detail.append(notice("游戏资料暂未更新，显示上次读取的说明"));
};

async function readGameData() {
  if (refreshing) return refreshing;
  refreshing = (async () => {
    try {
      const response = await fetch("./current-encounters.json", {
        cache: "no-store",
        headers: revision ? { "X-Encounter-Revision": revision } : {},
      });
      if (response.status === 304) {
        usingPrevious = false;
        return;
      }
      if (!response.ok) throw new Error(`GameData (${response.status})`);
      const json = await response.text();
      core.LoadEncounters(json);
      revision = response.headers.get("ETag")?.replaceAll('"', "");
      loaded = true;
      usingPrevious = false;
    } catch (error) {
      usingPrevious = loaded;
      console.warn(error);
    }
  })();
  globalThis.renderEncounterScene();
  try { await refreshing; }
  finally {
    refreshing = undefined;
    globalThis.renderEncounterScene();
  }
}

globalThis.reopenEncounters = function reopen(scene) {
  globalThis.encounterScene = scene;
  sceneKey = undefined;
  globalThis.renderEncounterScene();
  if (core) void readGameData();
};

function close() {
  globalThis.encounterScene = undefined;
  globalThis.renderEncounterScene();
  native?.postMessage({ action: "close" });
}
document.querySelector("#return").addEventListener("click", close);
document.addEventListener("keydown", event => { if (event.key === "Escape") close(); });

try {
  const runtime = await dotnet.create();
  runtime.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
  const assembly = runtime.getConfig().mainAssemblyName;
  const exports = await runtime.getAssemblyExports(assembly);
  await runtime.runMain(assembly, []);
  core = exports.BazaarCatalog.Program;
  await readGameData();
} catch (error) {
  globalThis.renderEncounterScene();
  console.error(error);
} finally {
  native?.postMessage({ action: "ready" });
}
