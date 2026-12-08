# BazaarPlusPlus iOS

为 iPhone 版《The Bazaar》（`1.0.10 / 13334`）提供与 Android / 上游 `BazaarPlusPlus.Core` 对齐的局内辅助功能，包含自研 iOS 原生适配层、WebAssembly Core 桥接与本地构建打包脚本。

## 已完成核心功能

- **图鉴与卡图热更**：随对局或主菜单入口打开横屏图鉴，只读读取应用内缓存 `GameData.db` 与 `translations/zh-CN.bytes` 并按需从 Unity Addressables 载入卡图，缓存不可用时回退包内数据。
- **事件与卡牌预览**：支持事件/复合事件详情与奖励展示、卡牌附魔预览与升级预览，并在游戏原生设置面板内提供对应开关。
- **手选十胜阵容推荐**：结合共享 Core 与 `ten-win-builds.json` 语料库，支持跨棋盘、仓库、商店点选物品查询十胜推荐阵容。
- **战斗状态栏**：锚定在金币宝箱右侧的纯 UIKit 浮层，提供基于模拟帧的 `m:ss.cc` 停表计时、`0.5× / 0.67× / 1×` 倍速切换、暂停控制以及加载/过场遮罩门控。

## 仓库目录结构

### 自研与适配代码（Git 跟踪）

所有本地开发与适配代码均位于 `src/` 与 `scripts/`，**未直接修改上游 `BazaarPlusPlus` 源码**：

- `src/ios/`（17 个文件）：iOS 原生注入与 UIKit / IL2CPP 适配层
  - 入口与运行时：`Launcher.m`、`UnityRuntime.h` / `UnityRuntime.m`
  - 图鉴与资源服务：`GameCatalog.h` / `.m`、`CatalogServer.h` / `.m`、`CatalogArtwork.h` / `.m`
  - 事件与物品预览：`GameEncounters.h` / `.m`、`ItemPreviewView.h` / `.m`
  - 战斗状态栏：`CombatStatus.h` / `.m`、`CombatClockView.h` / `.m`
- `src/SharedCatalog/`（2 个文件）：`SharedCatalog.csproj`、`CatalogUnicode.cs`，按固定版本引用上游 `BazaarPlusPlus.Core`（见 `src/CatalogCore/upstream-revision.txt`：`7b58e6a1481b0a9c164b657a70e93b974a1dfe9b`），构建时通过 `scripts/adapt_wasm_search.py` 适配浏览器 NFKC 调用。
- `src/CatalogCore/`（6 个文件）：`CatalogCore.csproj`、`Program.cs`、`Encounters.cs`、`ItemPreviews.cs`、`TenWin.cs`、`upstream-revision.txt`，编译为浏览器 WASM 并向面板暴露图鉴、事件、预览与十胜推荐接口。
- `src/panel/`（12 个文件）：打入 IPA `Payload/TheBazaar.app/BPPCatalog/` 的 WebKit 前端资源（图鉴 `index.html` / `app.mjs` / `panel.css` / `catalog-data.mjs` / `card-art.mjs` / `catalog-close.js`，十胜 `ten-win.html` / `ten-win.mjs` / `ten-win.css` / `ten-win-close.js`，以及后台 Core 载体 `encounter-core.html` / `encounter-core.mjs`）。
- `scripts/`（8 个文件）：构建、导出、打包与浏览器回归脚本（`prepare_panel.ps1`、`export_catalog.py`、`project_catalog.mjs`、`adapt_wasm_search.py`、`panel_manifest.py`、`package_ipa.py`、`preview_live_catalog.py`、`smoke.mjs`）。

### 文档与规范

- [AGENTS.md](AGENTS.md) · [GLOSSARY.md](GLOSSARY.md)
- [接口文档](docs/接口文档.md)：Android 适配层对照、iPhone 接口实测记录与验收分工
- [iOS 打包流程](docs/iOS打包流程.md)：构建输入、产物校验与真机交接流程
- [图鉴切片构建](docs/图鉴切片构建.md)：面板准备、热更新预览与浏览器回归说明
- [Agent 协作规范](docs/agents/domain.md)

### 本地文件与 `out/`（`.gitignore` 忽略）

- 根目录本地输入：`com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa`（基准 IPA）、`selfIdentity.plist`、`参考图/`、`.scratch/`。
- `out/` 仅保留当前最新成品、离线构建缓存与真机验收记录：
  - 最新验收构建：`TheBazaar-1.0.10-13334-combat-clock-r4.ipa`、`TheBazaar-1.0.10-13334-combat-clock-r4.build.json`、`combat-clock-r4-panel/`
  - 本地构建缓存：`upstream/`、`upstream-source.tar.gz`、`catalog-export-deps/`（Python `UnityPy==1.25.4` 等导出依赖）、`nuget/`、`ten-win-builds.json`
  - 真机验收证据：`device-*` 与 `r*-diagnostics`

## 本地构建与打包速查

完整环境要求与校验流程见 [图鉴切片构建](docs/图鉴切片构建.md) 与 [iOS 打包流程](docs/iOS打包流程.md)。注意：`scripts/panel_manifest.py` 要求工作区已跟踪文件无未提交修改。

```powershell
$tools = Join-Path $env:LOCALAPPDATA 'NS Port Builder'
$dotnet = Join-Path $tools 'tools/dotnet-10.0.403/dotnet.exe'
$sdk = Join-Path $tools 'sdks/iPhoneOS27.2.sdk'
$llvm = Join-Path $tools 'tools/llvm-mingw-20261020/bin'
$cache = Join-Path $env:USERPROFILE 'AppData/LocalLow/Tempo Storm/The Bazaar/prod/cache'
$ipa = (Resolve-Path 'com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa').Path

# 若全局 Python 未安装 UnityPy==1.25.4，可复用本地缓存依赖：
$env:PYTHONPATH = (Resolve-Path 'out/catalog-export-deps').Path

$panel = ./scripts/prepare_panel.ps1 $dotnet 'out/upstream' $ipa $cache -TenWinCorpus 'out/ten-win-builds.json' | Select-Object -Last 1
python -B scripts/package_ipa.py $ipa out/TheBazaar-1.0.10-13334-local.ipa $sdk $llvm $panel
```
