// Run with node tests/run-skill-impact.mjs <published _framework directory>
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { resolve } from "node:path";
import { readFileSync } from "node:fs";
import { createEncounterClient } from "../src/panel/encounter-client.mjs";

const { dotnet } = await import(pathToFileURL(resolve(process.argv[2], "dotnet.js")));
const runtime = await dotnet.withApplicationCulture("zh-CN").create();
runtime.setModuleImports("catalogUnicode", { normalizeNfkc: v => v.normalize("NFKC") });
const assembly = runtime.getConfig().mainAssemblyName;
const core = (await runtime.getAssemblyExports(assembly)).BazaarCatalog.Program;
await runtime.runMain(assembly, []);
const id = "0012231c-bc8a-4367-a652-378440652e11";
const skill = { Id: id, Type: "Skill", StartingTier: "Bronze", Size: "Medium",
  Tiers: { Bronze: { AbilityIds: ["0"], Attributes: { Custom_0: 3 } } },
  Abilities: { 0: { Id: "0", Action: {
    $type: "TActionPlayerModifyAttribute", AttributeType: "Gold", Operation: "Add",
    Value: { $type: "TReferenceValueCardAttribute", AttributeType: "Custom_0",
      Target: { $type: "TTargetCardSelf" } },
    Target: { $type: "TTargetPlayerRelative", TargetMode: "Self" }
  } } } };
const card = { TemplateId: id, InstanceId: "A", Type: "Skill", Owner: "Player", Tier: "Bronze" };
const effect = { Kind: "EffectExecuted", ActionType: "PlayerModifyAttribute", Source: "A",
  EffectId: "0", TargetIsPlayer: true };
const api = {};
globalThis.fetch = async () => Response.json({ cards: [skill] });
createEncounterClient(async () => core).installGlobals(api);
const begin = api.beginRunSkillImpact, observe = api.observeRunSkillImpact;
assert.deepEqual((await begin("invalid")).lines, {});
const sync = { Kind: "sync", MessageId: "1", Cards: [card], PlayerAttributes: { Gold: 1 }, StateName: "Combat" };
await observe(sync);
const sim = { Kind: "sim", MessageId: "1", Events: [effect], PlayerAttributes: { Gold: 4 } };
const result = await observe(sim);
assert.equal(result.lines.A, "本局累计：+3 金币");
assert.deepEqual(await observe(sim), result);
await api.endRunSkillImpact();
assert.deepEqual(await begin(result.stateJson), result);
assert.deepEqual(await observe(sim), result);
const fight = { Kind: "combat", MessageId: "1", Winner: "Player",
  Frames: [{ Events: [effect], Updates: [{ AttributeType: "Gold", PreviousValue: 4, CurrentValue: 7 }] }] };
const after = await observe(fight);
assert.match(after.lines.A, /\+6 金币/);
assert.deepEqual(await observe(fight), after);
assert.deepEqual(JSON.parse(after.stateJson).MessageIds, ["sync:1", "sim:1", "combat:1"]);
for (const patch of [{ SelectionSet: ["A"] }, { Cards: [{ ...card, Owner: "Opponent" }] }, { Cards: [] }]) {
  await begin(after.stateJson);
  assert.deepEqual((await observe({ ...sync, ...patch, MessageId: "2" })).lines, {});
}
let latest;
for (let i = 0; i < 65; i++) latest = await observe({ Kind: "sim", MessageId: String(i) });
assert.equal(JSON.parse(latest.stateJson).MessageIds.length, 64);
await api.endRunSkillImpact();
if (process.argv[3]) {
  const cards = JSON.parse(readFileSync(process.argv[3], "utf8"));
  core.LoadEncounters(JSON.stringify({ cards }));
  core.BeginRunSkillImpact("");
  const rows = cards.map((c, i) => ({ ...card, TemplateId: c.Id, Tier: c.StartingTier, InstanceId: String(i) }));
  core.ObserveRunSkillImpact(JSON.stringify({ ...sync, Cards: rows }));
  core.ObserveRunSkillImpact(JSON.stringify({ ...sim, Events: rows.map(c => ({ ...effect, Source: c.InstanceId })) }));
  console.log(rows.length, "templates passed");
}
console.log("run-skill-impact passed");
