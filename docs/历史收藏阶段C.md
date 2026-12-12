# 0.5.10 本机收藏与战斗回放核查

基于阶段 B 验收提交 a50a3c70a4d059ed4399252674e6d4ab42e045c3。沿用[阶段 A 采集](历史数据阶段A.md)和[阶段 B 面板](历史面板阶段B.md)。本版可收藏单场 PvP、查看双方已有采样、编辑收藏备注、删除单局。**历史回放无可验证的本地采录与载入接口，所有场次均禁用**。本版未实现录制、历史回放文件、启动或返回链，未修改游戏状态、网络、凭据、跨重启 RunId 或云端数据。

## Android 对照

取本机 Git [7b58e6a](https://github.com/BazaarPlusPlus/BazaarPlusPlus/tree/7b58e6a1481b0a9c164b657a70e93b974a1dfe9b/bazaarplusplus-mod/src) 归档逐项核查。下列文件相对 bazaarplusplus-mod/src，各项均为 .cs。A 为 BazaarPlusPlus.Android，M 为 BazaarPlusPlus.Mobile，S 为 BazaarPlusPlus.Storage，C 为 BazaarPlusPlus.Core，P、R、H 分别为 C/Game 下的 PvpBattles、CombatReplay、HistoryPanel。

|环节|上游文件与行号|行为与 iOS 处理|
|---|---|---|
|入口|A/Host/AndroidTouchUi 147–165、AndroidHostRuntime 382，A/Settings/AndroidSettingsDock 162–165，M/History/TouchHistoryPanel 78–82、309–319、353–360、572–589|大厅、设置、战斗菜单进入同一面板。按选中战斗触发回放，录屏参数为 false。iOS 复用 HistoryMenu.m 337–342、GameEncounters.m 1379–1387、GameFrameCoordinator.m 635–670 及 CoreWebHost.m 562–595 的打开、桥接及会话隔离。|
|采集|A/AndroidComposition 90–97，A/Patches/NetMessageReceivePatch 58–96，A/CombatReplay/AndroidReplayGuard 24–38，A/GameInterop/AndroidPvpBattleCapture 76–95，P/PvpBattleCaptureWindow 44–122、147–164、266 起、547–597|Android 排除回放期间的采集，按 PvP 开窗、一次 CombatSim、关闭消息组装，缺失、重复或失败会放弃窗口或素材。来源为接收消息，iOS 不使用该路径。|
|格式与落盘|A/GameInterop/AndroidPvpBattleReads 142–157、189–196，AndroidReplayMessages 10–47，P/PvpReplayPayload 4–25、PvpReplayPayloadCodec 6–16，BazaarPlusPlus.ModApi/MessagePackGzipCodec 7–31，R/CombatReplayPayloadStore 9–43，C/Infrastructure/FileBackedPayloadStore 84，A/GameInterop/AndroidPvpBattleCapture 145–191|游戏序列化的 spawn、combat、despawn 三段非空数据，BattleId、Version=1 和可选玩家属性、仓库、解锁格位。外层 contractless MessagePack + gzip，独立 .payload.mpack.gz 文件原子写入。清单与素材分离，素材写入失败仍能记战斗。iOS 原有两帧不具备以上语义。|
|启动门控|H/HistoryPanelCoordinator 259–271、303–325、466–467，H/HistoryPanelReplayService 71–107、132–156，R/SavedReplayPlayback 96–137、172–194、261–276，R/SavedReplayCatalog 21–59，A/CombatReplay/AndroidSavedReplayHost 46–68|选中、资源可用、运行时可用、非局内、非回放、无重复启动。异步读受租约保护，已载入路径再检查。Android 关闭录屏。iOS 主线程帧标注转场或场景未知、结算、回放态、局内，详情与收藏查询返回当时的阻塞原因。全部保留缺少素材提示，无可点击回放或桥命令，重复请求同样拒绝。|
|播放与返回|R/SavedReplayPlayback 314–400、457–585、605–622，A/CombatReplay/AndroidSavedReplayHost 72–108、179–213，AndroidCombatReplayLoader 10–27，Bootstrap/AndroidReplayBootstrap 18–74、100–134、146–239，A/Patches/AndroidReplayPatches 46–68，H/HistoryPanelCoordinator 74–101、466–467，M/History/TouchHistoryPanel 162–165、236–255|Android 还原消息序列、初始化场景和对手、恢复棋盘技能、进入 ReplayState、等待展示就绪并启动。失败清理和回滚，退出后等待会话结束并返回大厅，再打开历史并恢复选择。依赖消息处理器和游戏状态写入，不能直接用于 iOS。|
|收藏范围|H/HistoryPanelCoordinator.Favorites 16–49、72–145，H/Favorites/HistoryFavoriteService 119–133、164–266、270–329，FavoriteBattlePayloadStore 23–49，S/History/HistoryPanelRepository.Favorites 20–57、82–122、155–178，HistoryPageQuery 89–101，S/RunLog/RunLogSchema 251 起、343–344|以战斗为单位独立复制，允许无回放收藏。本机共享，按收藏时间倒序独立分页，英雄筛选仅作用于原对局。Android 的 200 条为推荐标记读取限制，收藏夹查询不加该限制。iOS 仅含本机 PvP，未接入幽灵。原局和逐场列表均有星标。|
|备注与移除|H/HistoryPanelCoordinator.Favorites 147–202 起，H/Favorites/HistoryFavoriteService 134–160，S/RunLog/RunLogSchema 13，S/History/HistoryPanelRepository.Favorites 123–153|备注归收藏，CRLF 转 LF，去首尾空白，上限 500 个 UTF-16 单元。Web textarea 限长，原生拒绝超限或内嵌 NUL，显示用 textContent，清空后需保存。失败保留草稿。允许从原场次直接编辑或移除。|
|删除|H/HistoryPanelDecisions 145–195，HistoryPanelCoordinator 486–550 起，HistoryPanelViewModelBuilder 133–146，S/History/HistoryPanelRepository 478–550|普通页删整局，收藏页取消选中收藏，均单独确认。Android 五秒二次点按在 iOS 改为阻塞式确认框。原局删除或裁剪不影响收藏。无单独删除局内一场、云封存和上传。|

## 本机数据与限制

HistoryStore 在 BEGIN IMMEDIATE 内把 user_version 0 的 runs_v1 原列迁至 runs_v2，版本 2 直接保留原表，再建 favorites、排序索引和版本 3，沿用两条保留最近 100 局已结算记录的触发器。建表、索引或提交失败回滚，未知版本拒绝打开。无需 SQLite JSON 函数，不改旧摘要及详情字节。降级旧插件无法读取版本 3。

HistoryArchive 从数据库读取源战斗，使用局 UUID 与只追加数组中的原始下标作联合主键，兼容 0.5.7 缺少场次 ID。收藏保存点按时的独立 JSON、英雄、收藏时间和备注。未结算时收藏可能缺后到结果或采样。副本不随源更新，直到取消收藏。收藏不自动裁剪，磁盘占用随数量增加。每页至多六场，内存包含当前页副本。备注与战斗同一行，取消一次删除。单局所有关联场次都在同一行 detail，单语句原子删除。刷新列表、重算页界并选中有效页首条，窄屏返回列表。

当前采集中 UUID 由主线程持有，桥无法指定豁免，单删时再核对。转场保留保护，明确脱离、换局或结算后解除。旧版的未完成仅表示没有确认结算，不能证明仍在玩。清除全部沿用原行为，临时索引与历史一起在保存点内清除。当前局后续采样仍可写回。收藏和备注保留，多个账号共用设备时注意隐私。取消或关闭编辑器会丢弃未保存草稿。

## iOS 回放证据与待授权真机验收

本机 1.0.10 (13334) global-metadata.dat SHA-256 为 1d75b5d6a92f10a60bc873fa179fc10ffc595bf650d00f0b00394b21a1d8e951。静态类型序号只用于核查。BoardManager 353 有 RecapReplayButtons、OnBoardRecapReplayButtonsReplayClicked 和 _lastCombatSim，Events 1098 有 ReplayStarted/Ended。Data 1304 有 IsInPostCombat 和 SequenceProcessor，AppState 1401 有 _cachedCombatSim。ReplayState 1432 有 _sequence、_combatCollection、IsReplaying、OnCombatSequenceCreated、Replay、Exit。ReplayCardCollection 1433 有卡牌变化字段。BoardRecapReplayButtonsController 1816 有 AllowInteraction、ShownReplay、Replay、Back。Run 22503 未见历史回放读写。未读取原始消息缓存。既有真机记录只确认战后奖励可处于 ReplayState，不能据此认定正在播放或支持任意历史场次。没有证实可独立持久化的本地素材、格式版本、场次关联或只读载入入口。

1. 获授权后，在连续两场 PvP（含同英雄）、战后奖励、用户自行点原生重播、返回、下一天、回大厅、冷启等时点，记录脱敏截图和同一时间基准。仅观察允许的场景、状态、按钮可见及交互布尔值、播放开始结束和对象生命周期。确认奖励页与真正播放的区别。
2. 查游戏自身是否提供离线保存和选择旧战斗的界面或受支持的本地接口。只在有授权的非网络本地素材上核对版本、场次唯一对应、完整性、跨重启有效性和返回路径。若仅能重播刚结束一场，历史播放继续禁用。不得采集消息、凭据、网络包或写入游戏处理器。
3. 有真实本地入口证据后，再验大厅、活跃局、转场、重复点按、加载中关闭、素材缺失或损坏、失败回滚、返回原页原选择及无重复入库。当前包只能验禁用。
4. 备份旧库副本，验升级两次、未完成与已结算、收藏跨重启、原局裁剪、清除与取消收藏。三个入口冷开热开，横竖屏刘海安全区、系统键盘和中文输入法、500 单元边界、保存失败重试、末页删除、当前局保护、切后台及内存压力均待真机。浏览器只执行包内网页与模拟桥，GNUstep 覆盖原生数据库接口。
