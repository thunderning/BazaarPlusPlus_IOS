import { dotnet } from "./_framework/dotnet.js";

let revision, refreshedAt = -Infinity;
let runtime;

async function startCore() {
  const host = await dotnet.create();
  host.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
  const assembly = host.getConfig().mainAssemblyName;
  const exports = await host.getAssemblyExports(assembly);
  await host.runMain(assembly, []);
  return exports.BazaarCatalog.Program;
}

globalThis.describeEncounterTooltip = async query => {
  const core = await (runtime ??= startCore());
  if (performance.now() - refreshedAt >= 5000) {
    const response = await fetch("./current-encounters.json", {
      cache: "no-store",
      headers: revision ? { "X-Encounter-Revision": revision } : {},
    });
    if (response.ok) {
      core.LoadEncounters(await response.text());
      revision = response.headers.get("ETag")?.replaceAll('"', "");
    } else if (response.status !== 304) {
      throw new Error(`GameData (${response.status})`);
    }
    refreshedAt = performance.now();
  }
  return core.DescribeEncounterTooltip(JSON.stringify(query));
};
