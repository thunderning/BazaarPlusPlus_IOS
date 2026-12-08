import { dotnet } from "./_framework/dotnet.js";

let corePromise;

export function startCore() {
  if (!corePromise) {
    corePromise = (async () => {
      const start = performance.now();
      const runtime = await dotnet.withApplicationCulture("zh-CN").create();
      const runtimeReadyMs = performance.now() - start;
      runtime.setModuleImports("catalogUnicode", { normalizeNfkc: value => value.normalize("NFKC") });
      const coreStart = performance.now();
      const assembly = runtime.getConfig().mainAssemblyName;
      const exports = await runtime.getAssemblyExports(assembly);
      await runtime.runMain(assembly, []);
      return {
        core: exports.BazaarCatalog.Program,
        runtimeReadyMs,
        coreInitMs: runtimeReadyMs + (performance.now() - coreStart),
      };
    })().catch(error => {
      corePromise = undefined;
      throw error;
    });
  }
  return corePromise;
}
