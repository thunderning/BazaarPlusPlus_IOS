# 0003 · 改为独立 `BazaarPlusPlus.dylib` + `BPPCatalog.bundle` 插件包分发

此前测试打包流程（`scripts/package_ipa.py`）通过编译替换游戏主程序 `Payload/TheBazaar.app/TheBazaar`，并将所有前端与 WASM 资源打入 `BPPCatalog/` 来生成约 2.8 GB 的完整定制 IPA。该方式存在三点局限：
1. 每次游戏版本或插件小更新都需重新打包并分发整个 2.8 GB 游戏本体；
2. 用户必须依赖打包者提供的整包 IPA，无法自行配合任意干净脱壳游戏本体使用；
3. 主程序与包内固定游戏版本号（`1.0.10 / 13334`）强耦合，不利于向后续游戏版本平滑迁移或复用 LiveContainer Tweaks、Sideloadly、ESign、Feather、TrollFools 等通用 iOS 插件加载渠道。

## Decision

1. **产物形态收敛为独立动态库插件包**：
   - 将 `src/ios/` 改为编译独立的 arm64 动态库 `BazaarPlusPlus.dylib`（`@rpath/BazaarPlusPlus.dylib`），以 `__attribute__((constructor))` 作为加载入口，通过 `BPPShouldActivateInCurrentProcess()` 校验宿主进程为《The Bazaar》后在主线程注册 `CatalogOverlay`、`InstallEncounterTooltips()` 与 `GameFrameCoordinator`。
   - 将面板、共享 Core WebAssembly 与基础语料打入 `BPPCatalog.bundle`（保持旧 `BPPCatalog/` 目录在回退链中仍可被识别）。
   - 新增 `src/ios/PluginBundle.h/.m`，通过 `dladdr()` 定位当前 `.dylib` 实际所在目录并依次探测 `BPPCatalog.bundle` / `BPPCatalog`（覆盖 LiveContainer `Tweaks/` 并排放置、`Frameworks/ + .app/` 注入布局以及越狱 Application Support 路径）。
2. **提供零编译依赖的原脱壳 IPA 注入工具**：
   - 新增 `scripts/macho_inject.py` 与 `scripts/inject_ipa.py`（纯 Python 标准库），在 Windows / macOS 上直接对任意干净脱壳版《The Bazaar》IPA 执行 `LC_LOAD_DYLIB`（及必要的 `LC_RPATH`）注入并重新生成规范的 ad-hoc 代码签名，复制 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` 并执行全量 CRC/SHA-256 校验，无需本地安装 Xcode、LLVM 或 iOS SDK。
   - 新增 `scripts/build_plugin.py` 产出独立插件包目录与 ZIP 归档（内置 `inject_ipa.py` / `macho_inject.py` / `inject_ipa.bat` / `INSTALL.md`）。
   - 保留 `scripts/package_ipa.py` 原 CLI 参数兼容性，内部改为复用 `build_plugin.py` + `inject_ipa.py` 流水线。

## Considered Options

- **继续保持整包替换主程序分发**：实现简单，但每次迭代必须分发数 GB IPA，且无法供 LiveContainer Tweaks 或签名器直接注入。
- **使用 `.framework` 作为唯一插件格式**：部分签名器或 LiveContainer 在嵌套 `.framework` 内部资源定位与签名上存在兼容性差异；使用扁平 `BazaarPlusPlus.dylib` + `BPPCatalog.bundle` 同时兼容 LiveContainer Tweaks、Sideloadly、ESign、Feather、TrollFools 及自研 `inject_ipa.py`。

## Consequences

- 分发体积从 ~2.8 GB 降至独立插件包（仅包含原生动态库、前端资源、WASM Core 与回退卡图），并与脱壳游戏本体彻底解耦。
- 保留原游戏主程序二进制逻辑，插件通过动态加载切入；游戏沙盒内缓存 `GameData.db` 与 Unity Addressables 优先读取机制保持不变。
- `inject_ipa.py` 不再硬编码限制 `1.0.10 / 13334`，但对 `UnityFramework` 内部特定偏移（如 `GameEncounters.m` 中的 `StartTooltipFadeIn` vtable slot 守卫与 `UnityRuntime.m` 委托指令校验）在跨大版本时仍按既有安全守卫逻辑降级或需对应适配。
