# 0002 · 收敛 `UnityRuntime` 缓存互操作层与 `GameFrameCoordinator` 单主循环

在 iPhone 3D Unity 主线程上，原生插件此前由 `GameEncounters.m`、`CombatStatus.m`、`ItemPreviewView.m` 与 `CatalogArtwork.m` 各自通过 `dlsym` 绑定 IL2CPP 符号、零缓存调用 `Method`/`Overload`/`StaticProperty`/`Enum.Parse`/`ToString`、`FindClass` 缺少负缓存且每次分配 `NSString`（以 60–120 Hz 引发每秒数万次程序集表扫描与上千次堆分配）；同时 `GameEncounters.m` 并行以 60–120 Hz `preWillRenderCanvases` 与 10 Hz `NSTimer` 驱动帧更新，导致 `BPPCombatStatusTick` 以 70–130 Hz 重复执行、单帧多次重复读取 `AppState.CurrentState` 与 `Data.CurrentState`、`FindSceneObject` 双重触发全场景 `FindAllObjects` 扫描，以及 `OptionsDialogController` 每 0.75s 持续全表检索。

我们决定：
1. **深化 `UnityRuntime` 为单一 IL2CPP 互操作 `module`**：将所有 `il2cpp_*` 符号绑定、基于纯 C11 开放定址哈希表（`UnityRuntimeCache`）的 O(1) 负缓存类/方法/重载/字段/静态属性查找、无装箱值类型实例字段读取（`Boolean`/`Int32`/`Single`/引用指针）、枚举↔字符串双向缓存表、`UnityObjectsInList` 以及 arm64 13334 委托构造与 ABI 校验统一收敛至 `UnityRuntime`；仅单处使用的 `StartTooltipFadeIn` vtable slot `12` 补丁保留在 `GameEncounters.m`。
2. **在 Unity 渲染回调 `seam` 抽出 `GameFrameCoordinator` `module`**：`UnityEngine.Canvas` 就绪后即挂接 `preWillRenderCanvases` 作为唯一主循环，原有 10 Hz `NSTimer` 仅在帧回调停滞超过 0.20s 时兜底接管；每帧单次采样 `GameFrameSnapshot` 供 `GameEncounters.m` 消费；修复 `FindSceneObject` 单次扫描选择、`OptionsDialogController` 门控到 `PopupManager.IsSettingsOpen`、缺失过渡对象按指数退避（0.5s→4.0s）并在场景/状态/静态标志变化时立即重置；`CombatStatus` 与 `ItemPreviews`/`EncounterInventory` 的低频路径按纯 C11 调度规则（`GameFrameSchedule`）节流并在非战斗/无需求时暂停后台预热。

## Considered Options

- **仅在各调用方原地加静态局部缓存，保留 3,800 行 `GameEncounters.m` 结构**：局部改动小但继续保留 4 份重复 `dlsym`/装箱/arm64 委托代码与双定时器叠加架构，无法提供可单测的纯 C 调度与缓存核。
- **将 `PreviewSettings`、`ItemPreviews`、`TooltipCanvasGate` 一并拆文件**：本轮重点在渲染循环与 IL2CPP 互操作性能收敛，保持原生提示入场/防重入状态机原地消费 `GameFrameSnapshot` 可把真机回归风险降到最低。

## Consequences

- `UnityRuntimeCache.c` 与 `GameFrameSchedule.c` 作为零 Foundation/UIKit 依赖的纯 C11 核，可在本机通过 `clang` 编译自动化单元测试覆盖负缓存、双射、单循环仲裁、指数退避与门控状态转移。
- 所有 arm64 13334 指令序列校验、`Delegate` `0x10`/`0x18` 偏移校验、`StartTooltipFadeIn` slot `12` 守卫、Unity 主线程亲和性，以及 Luna 自动化真机验收工件（`BPPEncounterTooltips.json`、`BPPCombatClock.txt`、`BPPShortcutHud.txt`、`BPPPreviewLayout.txt`、`BPPPreviewSettings.txt`、`BPPTenWin.json`）路径与格式均保持不变。
