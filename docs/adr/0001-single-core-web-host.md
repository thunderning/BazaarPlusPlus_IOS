# 0001 · 统一使用单一 `CoreWebHost` 承载图鉴、手选阵容推荐与事件核心

在运行 3D Unity 游戏的 iPhone 上，此前为隔离页面缩放与滚动而将`图鉴`、`手选阵容推荐`与后台 `encounter-core` 拆为三个独立 `WKWebView`（各自持有独立 `nonPersistentDataStore` 与一套未裁剪 27.5 MB `.NET WASM` 虚拟机，以及两套 `CatalogServer` 实例），在同时保活时带来约 180–350 MB 脏内存与 Jetsam 终止风险。

我们决定将三者收敛到单一 `CoreWebHost` `WKWebView` + 单例 `CatalogServer` + 经 `PublishTrimmed` 裁剪并仅保留 `zh-CN` CJK ICU 的单一 `.NET WASM` 运行时中：对局内仅预热轻量的事件与预览核心，点击`图鉴`或`手选阵容推荐`时再按需加载对应目录，并通过独立的隐藏根容器、样式作用域、`pageZoom = 1.0` 与双 `requestAnimationFrame` 原生遮罩继续保证两块面板的滚动、选中状态与 ~100 ms 热重开；回到大厅或收到内存警告时按分层策略回收隐藏面板或销毁空置宿主，在 `webViewWebContentProcessDidTerminate:` 时按前后台状态自动恢复。

## Considered Options

- **保留三独立 `WKWebView` 仅共享 `CatalogServer`**：风险最低但三者同活时仍保留三份 Mono WASM 堆与三个 WebContent 进程，无法根治内存峰谷。
- **保留独立 `index.html`、`ten-win.html`、`encounter-core.html` 入口（采纳为测试与预览壳）**：与 `host.html` 共用同一套面板模块与 `CatalogCore`，确保现有 `scripts/smoke.mjs` 浏览器回归继续直接覆盖三块功能而不改变验收契约。

## Consequences

- `CatalogOverlay`（`Launcher.m`）与 `EncounterTooltip`（`GameEncounters.m`）不再各自持有 `WKWebView` 或 `CatalogServer`，统一通过 `CoreWebHost` `module` 访问宿主、面板切换与内存警告回收。
- 极端内存压力下若单一 WebContent 进程被系统终止，后台事件核会在对局下一非战斗帧静默重建，前台正在浏览的面板会重新显示加载遮罩并自动重载当前面板。
