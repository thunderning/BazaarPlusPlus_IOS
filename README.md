# BazaarPlusPlus iOS（v0.5.0）

为 iPhone 版《The Bazaar》（基于 `1.0.10 / 13334` 验收，采用独立动态库解耦架构）提供与 Android / 上游 `BazaarPlusPlus.Core` 对齐的局内辅助功能，包含自研 iOS 原生动态库插件、WebAssembly Core 桥接、独立插件包构建脚本与零编译依赖的原脱壳 IPA 注入工具。

## 已完成核心功能

- **图鉴与卡图热更**：随对局或主菜单入口打开横屏图鉴，只读读取应用内缓存 `GameData.db` 与 `translations/zh-CN.bytes` 并按需从 Unity Addressables 载入卡图，缓存不可用时回退包内数据。
- **事件与卡牌预览**：支持事件/复合事件详情与奖励展示、卡牌附魔预览与升级预览，并在游戏原生设置面板内提供对应开关。
- **手选十胜阵容推荐**：结合共享 Core 与 `ten-win-builds.json` 语料库，支持跨棋盘、仓库、商店点选物品查询十胜推荐阵容。
- **战斗状态栏**：锚定在金币宝箱右侧的纯 UIKit 浮层，提供基于模拟帧的 `m:ss.cc` 停表计时、`0.5× / 0.67× / 1×` 倍速切换、暂停控制以及加载/过场遮罩门控。

## 安装与分发方式（v0.5.0）

自 v0.5.0 起，iOS 插件构建为独立的 **`BazaarPlusPlus.dylib` + `BPPCatalog.bundle`**，不再绑定游戏本体 IPA：

1. **方式一：LiveContainer 独立插件模式（推荐）**
   - 在 LiveContainer 导入任意干净脱壳版《The Bazaar》IPA；
   - 在 **Tweaks** 中新建插件目录（如 `BazaarPlusPlus`），放入 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle`，并在游戏设置中选择该 Tweak 目录即可加载。后续游戏小版本更新可直接替换脱壳 IPA 而保留插件与存档。
2. **方式二：图形化注入工具（Windows / macOS，无需 Xcode / LLVM）**
   - 解压 `BazaarPlusPlus-iOS-v0.5.0-plugin.zip`，双击 **`BPP-Injector.bat`**（或执行 `python -B inject_ipa_gui.py`）打开图形界面 → 点击「选择 IPA...」选中干净脱壳游戏包 → 点击「开始注入」；
   - 命令行用户也可执行：
     ```powershell
     python -B inject_ipa.py <干净脱壳游戏.ipa>
     ```
   - 工具自动向游戏主程序写入 `LC_LOAD_DYLIB`、重算 ad-hoc 代码签名，并放入 `Frameworks/BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle`，输出可直接侧载安装的 `.ipa`。
3. **方式三：Sideloadly / ESign / Feather / TrollFools 注入**
   - 直接在签名器或 TrollFools（iOS 14.0 – 17.0）中同时选择 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` 注入干净游戏本体。

## 仓库目录结构

### 自研与适配代码（Git 跟踪）

所有本地开发与适配代码均位于 `src/`、`scripts/` 与 `tests/`，**未直接修改上游 `BazaarPlusPlus` 源码**：

- `VERSION`：当前插件版本号（`0.5.0`）。
- `src/ios/`（27 个文件）：iOS 原生动态库插件与 UIKit / IL2CPP 适配层
  - 入口与资源定位：`Launcher.m`、`PluginBundle.h` / `.m`、`UnityRuntime.h` / `.m`、`UnityRuntimeCache.h` / `.c`
  - 主循环与 Web 宿主：`GameFrameCoordinator.h` / `.m`、`GameFrameSchedule.h` / `.c`、`CoreWebHost.h` / `.m`
  - 图鉴与资源服务：`GameCatalog.h` / `.m`、`CatalogServer.h` / `.m`、`CatalogArtwork.h` / `.m`
  - 事件与物品预览：`GameEncounters.h` / `.m`、`ItemPreviewView.h` / `.m`
  - 战斗状态栏：`CombatStatus.h` / `.m`、`CombatClockView.h` / `.m`
- `src/SharedCatalog/`（2 个文件）：`SharedCatalog.csproj`、`CatalogUnicode.cs`，按固定版本引用上游 `BazaarPlusPlus.Core`（见 `src/CatalogCore/upstream-revision.txt`：`7b58e6a1481b0a9c164b657a70e93b974a1dfe9b`），构建时通过 `scripts/adapt_wasm_search.py` 适配浏览器 NFKC 调用。
- `src/CatalogCore/`（8 个文件）：`CatalogCore.csproj`、`Program.cs`、`Encounters.cs`、`ItemPreviews.cs`、`TenWin.cs`、`JsonContext.cs`、`Linker.xml`、`upstream-revision.txt`，编译为浏览器 WASM 并向面板暴露图鉴、事件、预览与十胜推荐接口。
- `src/panel/`（18 个文件）：打入 `BPPCatalog.bundle/` 的 WebKit 前端资源（`host.html` / `host.mjs` / `core-runtime.mjs`、图鉴 `index.html` / `app.mjs` / `catalog-panel.mjs` / `panel.css` / `catalog-data.mjs` / `card-art.mjs` / `catalog-close.js`、十胜 `ten-win.html` / `ten-win.mjs` / `ten-win-panel.mjs` / `ten-win.css` / `ten-win-close.js`，以及测试壳 `encounter-core.html` / `encounter-core.mjs` / `encounter-client.mjs`）。
- `scripts/`（12 个文件）：构建、导出、注入（含 GUI）与回归脚本（`prepare_panel.ps1`、`export_catalog.py`、`project_catalog.mjs`、`adapt_wasm_search.py`、`panel_manifest.py`、`macho_inject.py`、`build_plugin.py`、`inject_ipa.py`、`inject_ipa_gui.py`、`package_ipa.py`、`preview_live_catalog.py`、`smoke.mjs`）。
- `tests/`：纯 C 原生核测试（`tests/native/test_runtime_and_frame.c`）、Node 图鉴投影测试（`tests/catalog-data.test.mjs`）、Python Mach-O 注入测试（`tests/test_macho_inject.py`）与 GUI/进度注入测试（`tests/test_inject_gui.py`）。

### 文档与规范

- [AGENTS.md](AGENTS.md) · [GLOSSARY.md](GLOSSARY.md)
- [接口文档](docs/接口文档.md)：Android 适配层对照、iPhone 接口实测记录与验收分工
- [iOS 打包流程](docs/iOS打包流程.md)：构建输入、独立插件包构建、IPA 注入校验与真机交接流程
- [图鉴切片构建](docs/图鉴切片构建.md)：面板准备、热更新预览与浏览器回归说明
- [架构决策记录](docs/adr/0003-standalone-dylib-plugin-distribution.md)：[0001](docs/adr/0001-single-core-web-host.md) · [0002](docs/adr/0002-unity-runtime-and-frame-coordinator.md) · [0003](docs/adr/0003-standalone-dylib-plugin-distribution.md)
- [Agent 协作规范](docs/agents/domain.md)

### 本地文件与 `out/`（`.gitignore` 忽略）

- 根目录本地输入：`com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa`（基准脱壳 IPA）、`selfIdentity.plist`、`参考图/`、`.scratch/`。
- `out/` 仅保留当前成品、离线构建缓存与真机验收记录：
  - `out/v0.5.0/`：独立插件包（`BazaarPlusPlus-iOS-v0.5.0-plugin/`、`BazaarPlusPlus-iOS-v0.5.0-plugin.zip`、`.build.json`）与注入后的校验 IPA
  - 本地构建缓存：`upstream/`、`upstream-source.tar.gz`、`catalog-export-deps/`（Python `UnityPy==1.25.4` 等导出依赖）、`nuget/`、`ten-win-builds.json`
  - 真机验收证据：`device-*` 与 `r*-diagnostics`

## 本地构建与打包速查

完整环境要求与校验流程见 [图鉴切片构建](docs/图鉴切片构建.md) 与 [iOS 打包流程](docs/iOS打包流程.md)。注意：`scripts/panel_manifest.py` 要求工作区已跟踪文件无未提交修改，且 `prepare_panel.ps1` 需要指向带 `.git` 的上游目录（如 `D:/BazaarPlusPlus-upstream`）。

```powershell
$tools = Join-Path $env:LOCALAPPDATA 'NS Port Builder'
$dotnet = Join-Path $tools 'tools/dotnet-10.0.403/dotnet.exe'
$sdk = Join-Path $tools 'sdks/iPhoneOS27.2.sdk'
$llvm = Join-Path $tools 'tools/llvm-mingw-20261020/bin'
$cache = Join-Path $env:USERPROFILE 'AppData/LocalLow/Tempo Storm/The Bazaar/prod/cache'
$ipa = (Resolve-Path 'com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa').Path

# 若全局 Python 未安装 UnityPy==1.25.4，可复用本地缓存依赖：
$env:PYTHONPATH = (Resolve-Path 'out/catalog-export-deps').Path

# 1. 准备面板资源与共享 Core WASM
$panel = ./scripts/prepare_panel.ps1 $dotnet 'D:/BazaarPlusPlus-upstream' $ipa $cache -TenWinCorpus 'out/ten-win-builds.json' | Select-Object -Last 1

# 2. 构建独立插件包（BazaarPlusPlus.dylib + BPPCatalog.bundle + inject_ipa.py）
python -B scripts/build_plugin.py $sdk $llvm $panel out/v0.5.0

# 3. 将插件包注入干净脱壳 IPA（也可把插件 zip 发给用户自行在无编译器环境下注入）
python -B scripts/inject_ipa.py $ipa out/v0.5.0/BazaarPlusPlus-iOS-v0.5.0-plugin.zip out/v0.5.0/TheBazaar-1.0.10-13334-BPP-v0.5.0.ipa
```
