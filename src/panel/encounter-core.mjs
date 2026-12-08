import { startCore } from "./core-runtime.mjs";
import { createEncounterClient } from "./encounter-client.mjs";

const client = createEncounterClient(() => startCore().then(result => result.core));
client.installGlobals(globalThis);
// Report startup failures on the first native request so it can recreate the worker.
void client.ensureLoaded().catch(() => {});
