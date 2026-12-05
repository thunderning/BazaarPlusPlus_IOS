import { dotnet } from "./_framework/dotnet.js";

let revision, refreshedAt = -Infinity, loaded = false, stale = false;

async function startCore() {
  const host = await dotnet.create();
  host.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
  const assembly = host.getConfig().mainAssemblyName;
  const exports = await host.getAssemblyExports(assembly);
  await host.runMain(assembly, []);
  return exports.BazaarCatalog.Program;
}

async function refresh(core) {
  const response = await fetch("./current-encounters.json", {
    cache: "no-store",
    headers: revision ? { "X-Encounter-Revision": revision } : {},
  });
  if (response.ok) {
    core.LoadEncounters(await response.text());
    revision = response.headers.get("ETag")?.replaceAll('"', "");
    loaded = true;
  }
  stale = !response.ok && response.status !== 304;
  refreshedAt = performance.now();
}

const coreReady = startCore();
const runtime = coreReady.then(async core => {
  await refresh(core);
  return core;
});
// Report startup failures on the first native request so it can recreate the worker.
void runtime.catch(() => {});

globalThis.itemPreviewScene = async scene =>
  JSON.parse((await coreReady).ItemPreviewScene(JSON.stringify(scene)));

globalThis.projectItemUpgrade = async attributes =>
  JSON.parse((await coreReady).ProjectItemUpgrade(JSON.stringify(attributes)));

globalThis.formatItemUpgrade = async ({ from, to, current, next }) =>
  (await coreReady).FormatItemUpgrade(from, to, current, next);

globalThis.formatInlineItemUpgrade = async ({ from, to, current, next }) => {
  const core = await coreReady;
  const lines = text => text.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  const before = lines(current);
  const after = lines(next);
  if (before.length !== after.length) return [];
  return before.flatMap((original, index) => {
    const preview = core.FormatItemUpgrade(from, to, original, after[index]);
    return preview === original || preview.includes("\n") ? [] : [{ original, preview }];
  });
};

async function currentCore() {
  const core = await runtime;
  if (performance.now() - refreshedAt >= (stale ? 2000 : 5000)) await refresh(core);
  return loaded ? core : null;
}

globalThis.encounterTooltipTemplates = async query => {
  const core = await currentCore();
  return core ? JSON.parse(core.EncounterTooltipTemplates(JSON.stringify(query))) : [];
};

globalThis.describeEncounterTooltip = async query => {
  const core = await currentCore();
  if (!core) return null;
  const preview = core.DescribeEncounterTooltip(JSON.stringify(stale ? { ...query, mode: null } : query));
  return stale && preview ? preview + "\n游戏资料暂未更新，品阶概率未确认" : preview;
};
