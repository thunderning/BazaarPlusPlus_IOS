# BazaarPlusPlus iOS

[![Version](https://img.shields.io/badge/version-0.9.2-6dd9a0?style=flat-square)](VERSION)
[![License](https://img.shields.io/badge/license-MIT-e8c87a?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-iOS%2015%2B%20arm64-c1875a?style=flat-square)](docs/adr/0003-standalone-dylib-plugin-distribution.md)

为 iPhone 版《The Bazaar》打造的独立动态库辅助插件（`BazaarPlusPlus.dylib` + `BPPCatalog.bundle`），通过 iOS 原生 IL2CPP 互操作与 WebAssembly 共享核心，将上游 [BazaarPlusPlus](https://github.com/BazaarPlusPlus/BazaarPlusPlus) 的对局辅助能力带到 iOS 平台。

> [!IMPORTANT]
> - **非官方声明**：本项目为第三方社区移植实现，**并非 [BazaarPlusPlus](https://github.com/BazaarPlusPlus/BazaarPlusPlus) 原作者/官方团队开发或维护**；使用本项目产生的一切问题、故障或风险均与 BPP 原作者无关，遇到 iOS 端问题请勿前往上游仓库反馈或打扰原作者。
> - 本项目**仅做信息增强与界面辅助，遵循上游 BPP 原生设计（不修改游戏平衡或网络包，战斗状态栏仅做减速、不做加速）**；二次开发与使用请遵守《The Bazaar》官方 [Mod Policy](https://www.playthebazaar.com/mod-policy)。
> - 发布包与本仓库**不包含《The Bazaar》游戏本体 IPA**。使用前需要具备 **iOS 侧载能力**并**自行获取干净的原生脱壳版 `.ipa`**（推荐 **LiveContainer + SideStore** 组合）。
> - 由于涉及原生 IPA 脱壳、动态库注入与侧载运行，**无法保证不封号**，请自行权衡风险（**用别怕，怕别用**）。

---

## 实机效果预览

| 物品全附魔预览 | 事件选项与奖励预览 |
| :---: | :---: |
| ![物品附魔预览](docs/images/preview-enchant.jpg) | ![事件选项与奖励预览](docs/images/preview-encounter.jpg) |

| 局内横屏图鉴（含面板自动降帧） | 手选十胜阵容推荐 |
| :---: | :---: |
| ![局内横屏图鉴](docs/images/panel-catalog.jpg) | ![手选十胜阵容推荐](docs/images/panel-tenwin.jpg) |

| 本机历史对局面板 | 游戏原生设置页 & 一键导出诊断包 |
| :---: | :---: |
| ![本机历史对局面板](docs/images/panel-history.jpg) | ![游戏原生设置页与一键导出诊断包](docs/images/settings-bpp.jpg) |

---

## 核心功能

- **卡牌图鉴与热更新**：在主菜单与对局内均可一键打开横屏图鉴；只读读取游戏沙盒缓存 `Documents/prod/cache/GameData.db` 与 `translations/zh-CN.bytes`（不可用时回退包内快照），并按需从 Unity Addressables 实时载入卡图，支持全角/半角兼容搜索、全中文机制筛选（含临时摧毁、摧毁免疫光环、音符多重释放及全量关联词）与多品阶数值对比。
- **事件与英雄等级预览**：长按事件选项、复合事件或英雄等级徽标时，在游戏原生右侧提示框中追加子事件、当日品阶概率（如青铜/白银概率）、指定奖励及库存条件高亮（未满足条件灰显、满足条件高亮）。
- **物品附魔与升级预览**：在物品长按详情栏内嵌入原生的「升级预览」与「附魔预览」开关，支持查看升级前后冷却变化与效果数值对比、全附魔效果滚动浏览，以及在游戏设置中切换「物品详情默认展开附魔预览」。
- **手选十胜阵容推荐**：结合共享 Core 与内置 `ten-win-builds.json` 语料库，在对局中点击十胜快捷入口即可跨棋盘、仓库、商店点选物品，实时匹配并排序十胜推荐阵容。
- **本机历史对局与幽灵对战**：从大厅或对局内非战斗时的战斗菜单查看逐场阵容（底层 SQLite 启用 WAL 模式降低写盘抖动），支持英雄评分、赛季最高（`★`）、非传奇排位分数、双龙（`TheDragons`）头像/筛选兼容与锦标赛模式显示，收藏单场、编辑备注并删除整局；支持拉取当前账号的云端「幽灵」对战记录，并可在「更多」中通过绑定码关联 BazaarDB 账号。在空闲大厅可从场次详情启动原生 3D 回放（带过渡期防误触遮罩），退出后回到原对局、场次与滚动位置。支持《The Bazaar》`1.0.14 (13629)` / `1.0.15 (13671)` 的已采录 PvP。
- **BazaarDB 数据共享与局末结算截图上传**：支持按上游 V6 规范在完整对局结算时自动采集无 UI 遮挡的结算截图（JPEG 自适应压缩 ≤ 1 MiB）并离线打包签名；该功能**默认关闭**，开启后仅在游戏前台、非对局、非 PTR 环境下后台自动上传至 BazaarDB 汇总服务，并可在「历史 → 更多」查看实时待传/已传队列状态（无需绑定网站账号即可共享汇总数据；绑定 `bazaardb.gg` 仅用于在官网认领和查看个人战绩）。
- **技能本局收益 & 详情智能防遮挡**：对局内自动累计技能收益并在悬浮详情与移动端全屏技能弹窗中展示「本局累计」；支持卡牌详情自动左右避让（智能防遮挡、对称滑入滑出）、双语物品名、尚缺类型与任务奖励预览。
- **大厅排位铭牌与原生收藏筛选**：支持 6 档排位显示（含大厅双徽章铭牌及结算页展示），以及在游戏原生「收藏」页面按「全部 / 未拥有 / 已拥有」筛选并显示匹配计数。
- **性能、功耗与音频内存调优**：内置帧率优先、原生下拉「帧率模式」（`游戏默认 / 30 / 自动（触控 60·静止 30）/ 60`）、全屏面板与大厅闲置降帧、iOS 低电量/过热自动降 MSAA 与暂缓后台上传、渲染比例（`100% / 80% / 67% / 50%`）、「预览字号」（`75% / 90% / 100%`，同步作用于事件/等级与物品升级/附魔预览）、真实 Unity 渲染 FPS/内存监控浮窗、以及无 Hook FMOD 音频 Bank 闲置回收（VO LRU `8→4` + 大厅安全卸载闲置音乐/教程 Bank）。
- **版本自检、防盲升提醒与 Hook/会话健康摘要**：在原生「设置 → BazaarPlusPlus」标题下方直观展示插件当前/最新版本与游戏当前/App Store 最新版本及适配状态；空闲大厅异步比对三方版本号（24h 缓存、对局零请求），并在发现新版时给出防盲升轻提示（区分“已适配建议更新脱壳包”与“等待插件适配”）；诊断包 `summary.txt` 同步记录 4 项 Hook 健康状态与跨会话异常退出/内存告警留痕。
- **统一异步诊断日志与一键导出诊断包**：原生设置页提供「诊断调试日志」开关（默认关闭，关闭时零诊断写盘；开启后统一异步落盘至 `BPPDebug.log` 并按 256 KB 自动轮转与正则脱敏）及紧邻其下的原生 **「导出诊断包」** 按钮（不依赖 WebView/历史面板），一键生成带 8 位 SHA-256 后缀的标准 ZIP（`BPPDiag-v0.9.2-<时间>-<8位SHA>.zip`）并调用 iOS 原生分享面板，方便直接发送至反馈群或保存排查。
- **战斗状态栏**：锚定在金币宝箱右侧的纯 UIKit 浮层，提供基于模拟帧的 `m:ss.cc` 停表计时、暂停/继续控制以及加载遮罩避让；遵循上游 BazaarPlusPlus 原生设计，**不做加速功能，仅支持减速（`0.5× / 0.67×`）与原速（`1×`）切换**，可在设置中随时开关。

---

## 插件安装与使用方法

从 `v0.5.3` 起，GitHub Releases 提供两个独立下载包。

- **`BazaarPlusPlus-iOS-v0.9.2-plugin.zip`** 包含 `BazaarPlusPlus.dylib` 和 `BPPCatalog.bundle`。使用 LiveContainer 或支持直接添加插件的签名器时，只需下载此包。
- **`BazaarPlusPlus-iOS-v0.9.2-injector.zip`** 包含桌面图形界面、命令行注入器和 Windows 启动脚本。使用桌面工具时需同时下载插件包。

### 准备工作

1. 确保自身具备 **iOS 侧载环境与能力**（强烈推荐 **LiveContainer + SideStore** 组合，可免电脑无线续签并在游戏更新时直接保留插件）。
2. 从 [GitHub Releases](https://github.com/thunderning/BazaarPlusPlus_IOS/releases/latest) 下载最新版本插件包（使用桌面注入工具时，同时下载同版本的注入工具包）。
3. **自行获取**一份干净、未加密（原生脱壳）的《The Bazaar》iOS `.ipa` 文件（本仓库与插件包均不提供游戏本体）。

---

### 方式一：LiveContainer 独立插件模式（推荐）

无需每次重新打包游戏 `.ipa`，游戏后续更新脱壳包时可直接替换游戏本体并保留插件与本地存档：

1. 在 iPhone 上侧载安装 [LiveContainer](https://github.com/LiveContainer/LiveContainer)（建议配合 SideStore 实现无线续签）。
2. 将干净脱壳版《The Bazaar》`.ipa` 导入 LiveContainer。
3. 解压 `BazaarPlusPlus-iOS-v0.9.2-plugin.zip`，在 LiveContainer 的 **Tweaks** 页面新建文件夹（例如 `BazaarPlusPlus`），将以下**两个条目一并放入**该文件夹：
   - `BazaarPlusPlus.dylib`
   - `BPPCatalog.bundle`
4. 在 LiveContainer 的 Apps 列表长按《The Bazaar》→ **Settings** → **Tweak Folder** 选择刚创建的 `BazaarPlusPlus` 文件夹，直接启动游戏即可。

---

### 方式二：桌面图形化 / 命令行注入工具（Windows / macOS，无需 Xcode / LLVM）

适合习惯使用 Sideloadly、AltStore、SideStore、Feather 等工具直接签名安装独立图标的用户。工具需要 **Python 3.11+**，图形界面还需要 Tkinter。

- **Windows 图形界面（推荐）**：
  1. 解压 `BazaarPlusPlus-iOS-v0.9.2-injector.zip`。插件 ZIP 可以直接选用。
  2. 双击 **`BPP-Injector.bat`**（或直接把干净脱壳 `.ipa` 拖拽到 `BPP-Injector.bat` 上）启动图形界面。
  3. 选择干净脱壳游戏 IPA 和插件 ZIP（或解压后的插件目录），点击「开始注入」。
  4. 等待注入与完整性校验完成（约 20–40 秒），在原 `.ipa` 同目录生成 `<原文件名>-BPP-v0.9.2.ipa`，使用你常用的侧载工具签名安装即可。

- **macOS / Linux / 命令行**：
  ```bash
  # 打开图形界面
  python3 -B inject_ipa_gui.py

  # 或在工具目录运行命令行注入
  python3 -B inject_ipa.py TheBazaar.ipa BazaarPlusPlus-iOS-v0.9.2-plugin.zip

  # 可在最后追加输出路径
  python3 -B inject_ipa.py TheBazaar.ipa BazaarPlusPlus-iOS-v0.9.2-plugin.zip TheBazaar-BPP.ipa
  ```

命令中的文件名可替换为实际路径。图形界面也可通过 `--plugin` 预填插件路径。

注入工具会自动检查主程序是否未加密、是否尚未重复注入，随后向主程序写入 `@rpath/BazaarPlusPlus.dylib` 加载命令（及必要的 `@executable_path/Frameworks` rpath）、重写 ad-hoc 代码签名、放入 `Frameworks/BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle`，并对全包做 ZIP 与 SHA-256 校验。

---

### 方式三：签名器 / TrollFools 直接注入

- **Sideloadly / ESign / Feather**：导入干净脱壳版 `.ipa`，在插件/Tweak 注入选项中**同时添加** `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` 后签名安装。
- **TrollFools（仅限支持该工具的 iOS 14.0 – 17.0 设备）**：直接在手机端选中《The Bazaar》注入 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle`。

### 版本升级与数据保留

- **LiveContainer 独立插件模式**：先完全退出游戏和 LiveContainer，解压新版 `plugin.zip` 后，将新的 `BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` **成对覆盖**原 Tweak 文件夹内的旧文件即可（建议先备份旧两件套）。
- **桌面注入 / 签名器自签模式**：使用新版插件包重新注入干净脱壳 `.ipa` 并保持相同 Bundle ID 覆盖安装即可。
- **数据不会丢失**：本地历史对局数据库、收藏与备注、以及 `BazaarPlusPlus` 插件设置均保存在游戏应用沙盒内，正常升级插件不会清空历史记录或个人配置。

---

### 局内使用指南

- **快捷入口**：游戏加载完成后，在主菜单、英雄选择页及对局内右上角「设置齿轮」旁会出现插件圆框按钮：
  - **图鉴按钮（书页图标）**：主菜单与对局内均可点击打开横屏图鉴；点击右上角关闭或空白返回键可热隐藏（保留上次英雄与列表状态，二次打开约百毫秒级）。
  - **十胜推荐按钮**：仅在对局内显示，点击打开手选十胜阵容推荐面板，按提示点选棋盘/仓库/商店中的物品即可筛选推荐阵容。
- **原生提示与预览**：
  - 长按事件卡、子选项或英雄等级徽标，即可在游戏原生提示框下方直接看到奖励与概率补充说明。
  - 长按物品详情，在次级提示栏顶部可点击 **「升级预览」** 与 **「附魔预览」** 开关；两项开关可同时开启，关闭后物品状态自动复原。
- **插件设置**：打开游戏原生设置面板，可在左侧导航找到 **`BazaarPlusPlus`** 分区（所有开关行均支持点击方框或整行文字切换）：
  - **物品详情默认展开附魔预览**（`Show enchant previews by default`）
  - **战斗计时与变速栏（暂停/减速）**（`Combat status`，控制战斗状态栏显隐）
  - **显示帧率与内存监控浮窗**（`Performance overlay`，控制帧率和内存显示）
  - **自动保存 PvP 战斗回放**（`Record combat replays`，默认开启，设置跨重启保存）
  - **诊断调试日志**（`Diagnostic debug log`，默认关闭）及紧邻其下的原生按钮 **「导出诊断包」**（`Export diagnostics`）
  - **技能本局收益**、**双语物品名**、**帧率优先**，以及原生下拉菜单：**渲染比例**、**卡牌信息位置**、**排位显示**、**帧率模式**、**预览字号**
- **本机历史对局**：打开历史，选中一场带素材的 PvP，再点「回放」。对局内请先回大厅。新 PvP 默认静默采录，可在游戏设置中关闭。清除历史会保留收藏、备注和收藏场次的素材。保留规则和使用方法见 [历史回放](docs/历史回放采录.md)。未完成局的接续条件见 [只读取证](docs/历史只读取证.md)。
- **战斗状态栏**：进入战斗后自动出现在金币宝箱右侧；点击计时器区域可暂停/继续战斗，点击倍速标签可在 `1×` / `0.5×` / `0.67×` 之间循环切换（仅减速，不做加速；偏好自动保存）。

---

## 问题反馈与导出诊断包

欢迎加入公测反馈交流 QQ 群 **`1141866740`**，或在 [GitHub Issues](https://github.com/thunderning/BazaarPlusPlus_IOS/issues) 提交问题（iOS 移植版问题请勿反馈至上游 BazaarPlusPlus 仓库）。

遇到闪退、界面错位、回放异常或功能失效时，推荐按以下步骤一键导出诊断包并随反馈附上：

1. 打开游戏原生 **设置 → BazaarPlusPlus**，勾选开启 **「诊断调试日志」**（默认关闭，开启后后台异步写入并在 256 KB 自动轮转，不卡顿游戏）。
2. 复现一次遇到的问题（即使未开启日志，也可直接导出包含版本、机型与配置状态的基础摘要）。
3. 回到 **设置 → BazaarPlusPlus**，点击紧邻其下的 **「导出诊断包」** 按钮；等待按钮提示 `已导出 <8位SHA>` 并弹出 iOS 原生分享面板。
4. 将生成的 `BPPDiag-v0.9.2-<时间>-<8位SHA>.zip`（自带唯一 SHA 后缀，便于群内区分）直接发送到 QQ 群 **`1141866740`** 或存到「文件」附在 Issue 中，并简述**设备型号、iOS 版本、游戏版本、安装方式（如 LiveContainer）与复现步骤**。

> [!NOTE]
> **隐私说明**：诊断包仅在你主动点击「导出诊断包」时于本地打包生成，绝不静默上传；包内仅包含 `summary.txt`、`BPPDebug.log` 与 `BPPDebug.prev.log`，且已自动脱敏过滤账号凭据、Token、玩家账号 ID、昵称及 URL 查询参数。

---

## 注意事项与常见问题

1. **侧载能力与干净「脱壳版」IPA 需自行解决**：本插件仅适用于已具备 iOS 侧载能力的玩家，且**不会分发游戏本体**；App Store 原版加密包（FairPlay `cryptid != 0`）无法直接注入动态库，已注入过插件的 `.ipa` 也不支持重复注入。强烈推荐使用 **LiveContainer + SideStore** 组合。
2. **`BazaarPlusPlus.dylib` 与 `BPPCatalog.bundle` 必须配套使用**：插件通过 `dladdr()` 定位同级或 `.app` 根目录下的 `BPPCatalog.bundle`。如果只注入 `.dylib` 而遗漏 `BPPCatalog.bundle`，图鉴、十胜面板与 WebAssembly Core 将无法加载。
3. **遵循 BPP 原生设计（仅减速、不加速）**：与上游 BazaarPlusPlus 保持一致，战斗状态栏只提供 `0.5×` / `0.67×` 减速与 `1×` 原速，**不提供任何战斗加速功能**。
4. **机型实测范围与多设备适配说明**：作者手头仅有 **iPhone 15 Pro Max**，目前**一切真机测试与界面适配均仅基于该设备完成**。其余 iPhone 机型或 iPad 在不同分辨率、安全区或刘海/灵动岛布局下如出现显示错位或未知 Bug，排查和修复需要时间；**建议有能力的开发者（或借助 AI 工具）自行排查适配并欢迎提交 PR**。
5. **系统与游戏版本兼容性**：
   - 运行环境要求 **iOS 15.0+（arm64 真机）**。
   - 当前支持《The Bazaar》iOS **`1.0.14 (13629)`** / **`1.0.15 (13671)`**。游戏仅做服务端数据/卡图热更时，插件会自动读取 `Documents/prod/cache` 与 Unity Addressables，无需重装；若游戏客户端发布大版本更新并改动 `UnityFramework` 内部类型、虚表或指令布局，部分 IL2CPP 钩子会触发内置安全守卫并自动降级，需等待插件同步适配。
6. **侧载签名与续签限制**：
   - 使用免费个人 Apple ID 侧载时，受苹果政策限制每 7 天需要续签一次；推荐使用 **LiveContainer + SideStore** 组合实现无线续签并避免频繁重打包。
   - 若直接修改注入版 `.ipa` 后再签名，请使用支持保留动态库与额外 Bundle 资源的签名工具（如 Sideloadly / SideStore / Feather / ESign）。
7. **磁盘空间与耗时提示**：《The Bazaar》原包体积约 2.7 GB，桌面端执行 `inject_ipa` 时需读写并校验全量 ZIP 与 SHA-256，通常耗时 **20–40 秒**，请确保磁盘保留至少 **4–6 GB** 可用空间。
8. **内存占用控制**：插件采用单一 `CoreWebHost` `WKWebView` 与经裁剪的 `.NET WebAssembly` 运行时（仅保留必要中文字符集），在收到系统内存警告或返回大厅时会自动回收隐藏面板，以降低 iOS 3D 游戏场景下的 Jetsam 杀后台风险。
9. **封号与合规风险声明（用别怕，怕别用）**：由于本插件的运行前提涉及**原生 IPA 脱壳、动态库注入与第三方侧载环境**，技术上**无法保证不被官方检测或封号**；使用第三方侧载与游戏辅助插件存在苹果签名失效或游戏官方政策变动风险，请勿用于破坏游戏公平性或违反官方条款的用途，**用别怕，怕别用**，一切后果由使用者自行承担。

---

## 仓库目录与源码构建

### 目录结构

- `VERSION`：当前插件版本号（`0.9.2`）。
- `src/ios/`：iOS 原生 arm64 动态库源码（UIKit 浮层、IL2CPP 缓存互操作、`GameFrameCoordinator`、`CoreWebHost`、`CatalogServer`、`CatalogArtwork`、`GameEncounters`、`ItemPreviewView`、`CombatStatus`、`History`、`BundleUploader`、`PowerGovernorMath`、`AudioBankSupervisor`、`DebugLog`、`DiagnosticExport` 等）。
- `src/SharedCatalog/`：引用上游 `BazaarPlusPlus.Core` 的共享项目配置与 NFKC 适配。
- `src/CatalogCore/`：WebAssembly 桥接入口（`Program.cs`、`Encounters.cs`、`ItemPreviews.cs`、`TenWin.cs` 等）与锁定的上游版本文件 `upstream-revision.txt`。
- `src/panel/`：打包进 `BPPCatalog.bundle/` 的 WebKit 前端资源（图鉴、历史、十胜面板与单宿主运行时）。
- `scripts/`：面板导出、WASM 适配、插件构建（`build_plugin.py`）、注入工具打包（`build_injector.py`）、Mach-O 与 IPA 注入工具（`macho_inject.py`、`inject_ipa.py`、`inject_ipa_gui.py`）以及浏览器回归脚本（`smoke.mjs`）。
- `tests/`：原生 C / Objective-C 单测（26 项套件）、Node 面板与历史测试、Python Mach-O 与 GUI 注入测试。
- `docs/`：[上游对齐追踪](docs/上游对齐追踪.md)、架构决策记录（[ADR 0001](docs/adr/0001-single-core-web-host.md) · [0002](docs/adr/0002-unity-runtime-and-frame-coordinator.md) · [0003](docs/adr/0003-standalone-dylib-plugin-distribution.md)）、[接口文档](docs/接口文档.md)、[iOS 打包流程](docs/iOS打包流程.md) 与 [图鉴切片构建](docs/图鉴切片构建.md)。

### 运行本地自动化测试

```powershell
# Python Mach-O 注入与 GUI 注入测试
python -B -m unittest discover -s tests -p "test_*.py" -v

# Node 图鉴与历史投影测试
node --test tests/*.test.mjs

# 原生 C / Objective-C 全量单测（Linux / WSL GNUstep 环境，26 项套件）
bash tests/run-native.sh
```

Windows 可用 LLVM 构建，macOS 可用 Xcode 构建。面板源码一致时，可以复用正式 Release 的 `BPPCatalog.bundle` 打包。GitHub Actions 会独立上传注入工具 ZIP。macOS 作业运行测试、校验 dylib，并在面板兼容时上传插件 ZIP。

本机构建、Release 面板复用及 CI 产物下载步骤见 [iOS 打包流程](docs/iOS打包流程.md)。重新准备面板数据见 [图鉴切片构建](docs/图鉴切片构建.md)。历史归档交接记录见 [v0.7.0 构建与交接](docs/archive/v0.7.0本地构建与交接.md)。

---

## 上游项目与致谢

本项目的核心逻辑、界面规范与数据体系高度依赖以下优秀的开源上游项目，在此致以诚挚感谢：

- **[BazaarPlusPlus](https://github.com/BazaarPlusPlus/BazaarPlusPlus)**（by Xinyu YANG & BazaarPlusPlus Team · MIT License · [bazaarplusplus.com](https://bazaarplusplus.com)）
  - 提供共享核心 **`BazaarPlusPlus.Core`**（本项目 `src/CatalogCore/upstream-revision.txt` 锁定上游提交 [`fb44014`](https://github.com/BazaarPlusPlus/BazaarPlusPlus/tree/fb4401485db774ad5b9ff6436170ce9f74158f26)，并同步吸收 `v6.8.0` 排位铭牌与原生收藏筛选），承担图鉴搜索/筛选/排序、事件解析、物品附魔/升级数值推演、技能本局收益与十胜推荐核心算法；
  - 提供 Android 端 `BazaarPlusPlus.Android` 适配层作为 iOS IL2CPP 接口移植的重要对照参考；
  - 提供十胜阵容语料数据服务（`cdn.bazaarplusplus.com`）与前端视觉交互设计规范。
- **上游社区启发与数据来源**：
  - [BazaarHelper](https://github.com/Duangi/BazaarHelper)
  - [BazaarPlannerMod](https://github.com/oceanseth/BazaarPlannerMod)
  - [bazaardb.gg](https://bazaardb.gg)
- **构建与运行生态依赖**：
  - [LiveContainer](https://github.com/LiveContainer/LiveContainer)（iOS 免重打包独立 Tweak 运行容器）
  - [.NET WebAssembly](https://dotnet.microsoft.com/)（将共享 C# Core 编译运行于 iOS `WKWebView`）
  - [UnityPy](https://github.com/K0lb3/UnityPy)（离线提取游戏基准卡图资源）

---

## License

本项目采用 [MIT License](LICENSE) 开源；其中引用或打包的上游 `BazaarPlusPlus` 组件同样遵循 MIT 协议。
