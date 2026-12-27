# 0.5.8 本机历史数据与验收

基线 dc9f30ac75553190ab850949d99a25c4cd440d75。Android 对照 [7b58e6a](https://github.com/BazaarPlusPlus/BazaarPlusPlus/tree/7b58e6a1481b0a9c164b657a70e93b974a1dfe9b/bazaarplusplus-mod/src)，下表路径相对其 bazaarplusplus-mod/src。

- A 为 BazaarPlusPlus.Android/GameInterop/AndroidRunSnapshotProbe.cs 第 9–58 行，R 为同目录 AndroidClientCache.cs 第 40–77 行，P 为 AndroidPvpBattleReads.cs 第 20–148、188–189、218–355 行。
- L 为 BazaarPlusPlus.Core/Game/RunLogging/RunLoggingModule.cs 第 14–23、345–373、515–552 行。Android 有初始化、战斗、战报落盘及段位刷新事件。iOS 只读当前帧，不订阅网络消息，也不取本机账号、对手账号、凭据或历史列表。
- M 表示本机 iOS 1.0.10 (13334) 的 global-metadata.dat 静态类型及 getter/字段，SHA-256 为 1d75b5d6a92f10a60bc873fa179fc10ffc595bf650d00f0b00394b21a1d8e951。编号是该构建类型表序号，仅作核对，不参与运行时绑定。属性使用 get_ 前缀。静态存在不保证对象已加载、数据鲜活或采样时序。
- D 表示[接口文档](../接口文档.md)或既有 v13-device-logs 实测。entered-pvp.txt、after-battle.txt 的 #SCREEN 为 PVPCombatState，postbattle-reward.txt 为 ReplayState，choice-day2.txt 为 ChoiceState。未在设备跑过本版。

## 采集对照

|字段和时点|Android|iOS 运行时证据与实现|验证状态和缺口|
|---|---|---|---|
|局 ID、续局|L 的 RunInitializedObserved、MatchesServerRunId、pendingInterruptedRunId|TheBazaar.Data 1304 的 Run 为 BazaarGameClient.Domain.Models.Run 22503。以 GCHandle 比对对象，局内分配一次本机 UUID，精确匹配才沿用。BPPHistoryResume 只按已知 ID 读未完成摘要与详情|M。Run 与 Data 的字段及 getter 均无 RunId。唯一 RunId 命中为 NetMessageRunInitialized 9581，超出范围。ActiveRun.RunStart 9322 也无可靠当局关联。冷启动和对象重建无法取回已证实 ID，运行时不调用恢复接口猜测，不合并|
|局状态、结束|L 的 RunLifecycleChanged|AppState 1401 的 CurrentState、IsSyncingRun，SceneLoader.ActiveScene、IsTransitioning 和已有帧门控。EndRunVictoryState 1413 与 EndRunDefeatState 1411 经同对象、英雄、日和非倒退双计数确认后写 finished、outcome|M，D 仅覆盖部分场景。短转场和 ReplayState 1432 跳过。后台、帧间隔超过 3 秒、同步中或离开场景中断胜负推断。回大厅解绑并保留未完成记录。换对象、英雄变化、天数或计数回退分局，结算帧矛盾则忽略|
|hero、day、hour、wins、losses、mode、gameModeId|A 的 RunBasicsSnapshot 使用 Data.SelectedPlayMode|Run.Player.Hero、Day、Hour、Victories、Losses、PlayMode、GameModeId。EPlayMode 10169 为 Ranked 或 Unranked，按实际 Run 采样|D 覆盖本方英雄、日时、计数和模式 GUID。PlayMode 为 M|
|firstSeen、time、observedDurationMs|L 注入 utcNow|本机 Unix 毫秒，首次采样至最后变更或结算的墙钟差，含离开时长。负差省略|本机观测，不能声称完整游戏时长，尤其中途启用时|
|firstRank、playerRank、endRank、ratingDelta|A、R 的 ClientCache.Rank，L 等待刷新 15 秒|TheBazaar.ClientCache 1240 静态字段 Rank → Observable 1243 HasData、IsDirty、Value → BazaarGameShared.TempoNet.Models.PlayerRankResponse 9547 的 Rank、Division、Rating、RankPoints、SeasonID。首次可读和每场开场采集。排位结算立即落盘，在同一对象结算页最多 15 秒低频补读。仅同季且 Rating 变化才写末值和差值，按原摘要比对更新|M。仅是观察到的缓存差，不证明官方归因。未刷新、同分、缺赛季、离开页面或读不到对象均不填 0。未实现订阅，后到值可能缺失|
|战斗 id、day、hour、time、wins、losses、result、resultTime|P 的 OpeningNumber 和 Winner/Loser|仅 PVPCombatState 1417 开窗，独立 UUID。保存首帧日时、双计数、Unix 毫秒。回到非战斗有效帧或结算后仅一项加一、另一项不变才判胜负并写确认时间。允许延迟，跨中断、跳分、错过边界保留 unknown|D 仅证明场景，M 支持计数。没有服务器战斗 ID 和精确战斗时钟|
|opponent.hero、name、rank、rating、division、wins、level、prestige|P 的 OpeningText/Number 和 Data.SimPvpOpponent|Run.Opponent 指向 Player 22502，须与本方不同且 CombatantId 为 ECombatantId.Opponent (10151)。读 Hero，仅当 Data.SimPvpOpponent 是 BazaarGameShared.Infra.Messages.GameSimEvents.SimPvpOpponent 9621 且 Hero 一致才取 Name、Rank、Rating、Division、Victories、Level、Prestige|M。没有对手对象就省略 opponent，资料缺失不影响独立棋盘。缓存若残留同英雄旧资料仍有时序风险，需连战验证|
|双方 cards.board、cards.skills、attributes|P 用 Data.Entities、Skills 和对手生成、装备事件，A 取玩家属性|两边分别从 Player.Hand.GetItems() 与 Player.Skills 读取，核对类型及 Owner，物品须为 Hand，技能以该玩家 Skills 为来源，Owner 有冲突时拒绝。Player.Attributes 用 EPlayerAttributeType 原键，含可读的 HealthMax、Prestige、Level、Income、Gold 等|D 覆盖本方容器、部分属性，技能实装及对方均待测。未知区域省略，可读空容器为 []，不以本方替补。未保存仓库和解锁位图|
|卡牌 id、instanceId、order、slot、size、tier、enchantment、type、section、state、tags、hiddenTags|P 的 FromCard、FromOpening|BazaarGameClient.Domain.Models.Cards.Card 22512 的 TemplateId、InstanceId.Value (10137)、LeftSocketId、Size、Tier、Type、Section、State、Tags、HiddenTags，ItemCard 22523 的 Enchantment，SkillCard 22525。order 为物品容器顺序。实例串保留大小写，标签不合成|D 覆盖本方物品模板、实例、格位、尺寸、品阶、附魔。其余为 M。无临时内存地址和推算标签|
|卡牌 attributes、duringCombat|P 快照 Attributes，Android 开场还可合并更新事件|Card.Attributes 逐键取 ECardAttributeType 10142 的有符号或无符号整数。首个有效战斗帧与约 1 秒后仍在同场时的第二帧独立保存双方。含实际读到的 DamageAmount、CooldownMax、Haste、Slow、Freeze、FlatCooldownReduction、Heated 等|D 有本方伤害 15、冷却 7000 样本。临时状态为 M，仅能保留采样点，无法分解光环、来源、持续时间或补齐两帧间变化。只在第二帧出现的资料仅在 duringCombat 内|

### 稳定 ID 复核

Android 的 BazaarPlusPlus.Android/Patches/NetMessageReceivePatch.cs 第 82–87 行把 runInitialized.RunId 传给 RunInitializedObserved，L 以同一服务器 ID 恢复中断。iOS 仅静态找到了 AppState 1401 的 _cachedRunInitialized 和 OnRunInitializedMessage，未找到它与当前 Data.Run 同步更新、清空、重连后复用的时序证据。既有 v10/v12/v13 共 26 份设备文本日志中未找到相应 ID 键。不能用可能残留的初始化缓存认定当前局，也未读取其值。

SystemLoader 3137 的 get_RunToken 返回类型与 CancellationToken 相同，属于异步任务取消令牌。BazaarMatchHistory.MatchId 14080 是历史场次字段，CurrentBoardId、CurrentEncounterId、GameModeId 和 SeedManager 都缺乏稳定且唯一指向整局的证据。不使用账号、棋盘或历史列表拼接身份。

## 数据边界

Application Support/BazaarPlusPlus/history.sqlite 由串行队列独占。user_version 从 0 原子升级到 2。BEGIN IMMEDIATE 内按原列复制 runs_v1 到 runs_v2，再移除旧表、关联索引和两条自动裁剪触发器，建立 seen DESC、id DESC 索引，最后安装 trim_v2 和 trim_updated_v2 再提交。失败回滚，下一次打开重试，未知版本拒绝写入。未解析或重写旧 JSON，无法找回升级前已自动删除的数据。降级旧插件不会读新表。

id 是单局主键，seen 为排序毫秒，finished 为完成标记。summary 保留旧面板字段及 count，detail 保留 latest、battles，新增 schema=2。latest 为最近可用本方采样，战斗 cards 仍表示本方，opponent.cards 独立，duringCombat 结构同当次采样。未来可按 (seen,id) 分页，以局 ID、战斗 ID 关联扩展信息。旧战斗没有 ID，保持原样。未创建附件表、回放、收藏、备注、幽灵或上传逻辑。列表逐行构造，分配或查询失败返回错误，不返回局部结果。当前未分页，超长列表仍有内存开销。保留 0.5.7 的最近 100 局已结算记录策略。迁移、重开及写入未完成记录不裁剪。新插入或更新后 finished=1 时（包括更新已完成摘要），按 seen DESC、id DESC 保留最近 100 条已完成记录，未完成记录不受影响。已有候选版 v2 库重开时补装缺失的触发器，不立即删行。

## 真机验收路径（待授权另行执行）

1. 备份旧库及伴随文件，记录未完成与已完成局的摘要、详情字节。升级后连续启动两次，核对 user_version、行数、逐 ID 原文、排序与旧面板卡牌详情。再用超限旧库副本验证未结算写入不裁剪，下一次结算保留最近 100 条已结算及全部未结算记录。
2. 普通和排位各打一局。记录首帧、进商店、出战前与结算截图时间。离线核对 summary 的日时、模式、英雄、计数、firstRank 和 observedDurationMs。确认结算不重复，比较进入结算及 15 秒后分数，缓存未变时应缺差值。
3. 连战不同及同英雄对手，含双方技能、同模板不同实例、负数或临时增减益。比对双方格位、附魔、等级、名次与两个时间点的属性。遇到对手迟到或不可见场景核对未串边，缺数据不填默认值。
4. 覆盖新日过渡、短后台、重连、奖励回放、结算前退出、重启及相同英雄新局。查 UUID 与 battles 数，确保无回放重复和假结算。分离冷启动样本，后续只有得到可归属的只读局 ID 和真机正反例才启用跨进程自动合并。
5. 记录低端机主线程采样耗时、内存及长局数据库大小，检查退出后未发生读写告警。全程只用本机截图与脱敏库副本，不采集账号或网络消息。
