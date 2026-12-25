export function createEncounterClient(getCore) {
  let revision;
  let refreshedAt = -Infinity;
  let loaded = false;
  let stale = false;
  let inFlightRefresh;
  let loadPromise;

  async function refresh(core) {
    if (inFlightRefresh) return inFlightRefresh;
    inFlightRefresh = (async () => {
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
    })().finally(() => {
      inFlightRefresh = undefined;
    });
    return inFlightRefresh;
  }

  function ensureLoaded() {
    if (!loadPromise) {
      const prefetch = fetch("./current-encounters.json", {
        cache: "no-store",
        headers: revision ? { "X-Encounter-Revision": revision } : {},
      }).catch(() => null);
      loadPromise = (async () => {
        const [core, response] = await Promise.all([getCore(), prefetch]);
        if (response) {
          if (response.ok) {
            core.LoadEncounters(await response.text());
            revision = response.headers.get("ETag")?.replaceAll('"', "");
            loaded = true;
          }
          stale = !response.ok && response.status !== 304;
          refreshedAt = performance.now();
        } else {
          await refresh(core);
        }
        return core;
      })().catch(error => {
        loadPromise = undefined;
        throw error;
      });
    }
    return loadPromise;
  }

  async function currentCore() {
    const core = await ensureLoaded();
    if (performance.now() - refreshedAt >= (stale ? 2000 : 5000)) {
      if (!loaded) {
        await refresh(core);
      } else {
        void refresh(core).catch(() => {});
      }
    }
    return loaded ? core : null;
  }

  function installGlobals(target = globalThis) {
    target.beginRunSkillImpact = async state =>
      JSON.parse((await currentCore()).BeginRunSkillImpact(state || ""));
    target.observeRunSkillImpact = async input =>
      JSON.parse((await currentCore()).ObserveRunSkillImpact(JSON.stringify(input)));
    target.endRunSkillImpact = async () => (await getCore()).EndRunSkillImpact();

    target.itemPreviewScene = async scene =>
      JSON.parse((await getCore()).ItemPreviewScene(JSON.stringify(scene)));

    target.projectItemUpgrade = async attributes =>
      JSON.parse((await getCore()).ProjectItemUpgrade(JSON.stringify(attributes)));

    target.formatItemUpgrade = async ({ from, to, current, next }) =>
      (await getCore()).FormatItemUpgrade(from, to, current, next);

    target.formatInlineItemUpgrade = async ({ from, to, current, next }) =>
      JSON.parse((await getCore()).FormatInlineItemUpgrade(from, to, current, next));

    target.encounterTooltipTemplates = async query => {
      const core = await currentCore();
      return core ? JSON.parse(core.EncounterTooltipTemplates(JSON.stringify(query))) : [];
    };

    target.describeEncounterTooltip = async query => {
      const core = await currentCore();
      if (!core) return null;
      const preview = core.DescribeEncounterTooltip(JSON.stringify(stale ? { ...query, mode: null } : query));
      return stale && preview ? preview + "\n游戏资料暂未更新，品阶概率未确认" : preview;
    };
  }

  async function clear() {
    revision = undefined;
    refreshedAt = -Infinity;
    loaded = false;
    stale = false;
    loadPromise = undefined;
    try {
      const core = await getCore();
      core.ClearEncounters?.();
    } catch {
      // Host may still be tearing down.
    }
  }

  return { ensureLoaded, installGlobals, clear };
}
