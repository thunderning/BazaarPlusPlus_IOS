# 0.5.9 本机历史面板

基于 96618c193c4c339727f79b6cab96ac17f1df3378 的[阶段 A 数据](历史数据阶段A.md)。只读取本机记录，沿用原清除确认与已结算 100 局保留策略。不同账号共享本机数据库。时间、积分变化均是本机观测值，不能据此断定实际比赛耗时或官方结算归因。

## 入口与证据

Android 对照 [7b58e6a](https://github.com/BazaarPlusPlus/BazaarPlusPlus/tree/7b58e6a1481b0a9c164b657a70e93b974a1dfe9b/bazaarplusplus-mod/src)。iOS 依据[接口记录](接口文档.md)、原有代码与同阶段 A 的 13334 元数据。以下新增路径均待设备确认。

- 大厅左下角沿用 HistoryMenu 的 NavigationMenuController 原生入口。三处打开同一 CoreWebHost。保留 UIKit 关闭按钮、遮罩和双帧揭示。浏览器只模拟桥与安全区。
- 打开游戏设置，滚动到 BazaarPlusPlus，点「打开历史对局」。PopupManager 1666 提供 IsSettingsOpen。OptionsDialogController 629 含 _keywordLegend、_socketEffectLegend 等字段。沿用现有 ScrollSpyController 设置分组与克隆行，分离事件与组，点按后静默复位，不写偏好。控件缺失时不打开。
- 局内打开战斗菜单，在继续按钮旁找「历史对局」。AndroidTouchUi 147–165 与 AndroidFightMenuEntry 用 fightMenuDialog 显隐和 continueButton 定位，TouchPlayState.IsPlaying 覆盖战斗和回放。iOS FightMenuDialog 576 有同名字段及 IsInOptionMenu、SettingButton、BugReportButton。复用项目 HUD 投影与 UIKit 按钮，优先放继续按钮右侧，左侧备选。无安全位置、没有活动菜单或处于选项页时隐藏。点按后下次采样复查锚点与门控。两条新增路径在战斗、回放、转场、结算、查看卡牌或已有面板时禁用。插件不操作原生继续、退出、投降或网络。
- 原有实测仅覆盖部分齿轮锚点、坐标投影、状态和面板行为。字段存在无法证明预制体层次、选择器绑定、PopupManager 时序或触点可用。

## 阵容、详情和分页

TouchHistoryPanel 314–315、498–514、592–615 的双层翻页、上对手下本方与分侧技能，在 iOS 分别使用两个页码和分侧可横滑技能栏。HistoryPanelRows 81–100、149–155、231–238 对应模式、观测时长、段位和逐场资料。缺失的积分变化及胜负保持未知。战斗中资料迟到时可以切换采样，卡牌和技能绑定所在帧的原始对象，不跨侧、跨帧匹配实例。旧记录保留本方，逐场为空时显示最后一次采样。

TouchHistoryInspection 及 AndroidCardTemplateText 41–98、136 起使用 Android 卡牌对象与 Tooltip。iOS 用实录属性区与同品阶图鉴参考区分别展示。CooldownMax 毫秒换算为秒，AmmoMax 对应弹药上限。仅这两个值各自存在时隐藏对应的参考统计。临时状态和其他整数保留原值，无法归因的字段折叠。图鉴效果和附魔说明仍用原 Core、限定标记解析、图标和关键词配色。没有用字符串替换模拟当局 Tooltip，也不推测状态来源与时长。

列表首次打开传 refresh，串行连接创建临时 archive_keys，按 seen DESC、id DESC 固定局 ID 与英雄编号。新局在重开时进入列表。翻页和筛选使用绑定参数、LIMIT 与 OFFSET，每页 6 条，详情按局 UUID 读单行 JSON，原生倒序切出每页 6 场。旧库的追加顺序也适用。没有变更持久表或迁移规则。临时索引首次生成仍需扫描摘要，逐场翻页仍要解析一整局。清除会清掉临时索引。列表与详情回调分别核对请求代次，切换和关闭时丢弃旧结果。

### SQLite 兼容与内存

没有直接的 iOS 15 运行时证据证明系统 SQLite 提供 json_extract 和 json_quote。候选修订改用 Foundation 的 NSJSONSerialization，逐行借用当前 SQLite 摘要缓冲区，在独立自动释放池中解析并核对局 ID。空文本、含 NUL、无法解析、非对象和 ID 不一致的摘要从本次视图跳过，原行保持不变。缺少英雄的有效记录仍在「全部英雄」。英雄选项按首次出现顺序去重。筛选参数绑定为本次视图的整数编号。

每次打开扫描 N 条摘要，临时表保存 O(N) 条短键，原生另存 O(H) 个不同英雄名。临时表随连接保留至刷新、清除或关闭连接。刷新用保存点，SQLite 可能为回滚短时保留旧键页。没有第二份持久库或全量摘要、详情缓存。列表解析峰值还包括最大单行摘要或当前页和 SQLite 页缓存。详情仍读取并解析选中局完整 JSON，内存随单局大小增长。只把当前页、总数和英雄选项或无战斗时的最后采样交给 WebKit。

tests/native/test_history_archive.m 调用实际原生分页读接口。测试用 sqlite3_auto_extension 在连接打开时安装授权回调，禁止 JSON 函数并验证探针失败。覆盖两代库、两级倒序页、空表和坏行、重复刷新和重开，以及 3000 局筛选。WSL 上使用单独的 GNUstep 测试环境，插件仍仅链接原有 iOS 依赖。

## 真机验收与台账

1. 旧库副本冷启和二次启动，确认临时表、英雄筛选、双层翻页、快速换局、回退、清除取消与确认。对比库中原文，记录长局内存与打开耗时。
2. 三入口依次冷开、热开、关闭、切后台和旋转，检查遮罩到原生关闭按钮无跳变，设置行不触发原选项，继续按钮旁无遮挡。战斗、回放、转场、断线与多层弹窗核验禁用及恢复。
3. 同英雄连战、同模板不同实例、满格和多技能、对手晚到、临时数值、缺品阶和缺少图鉴时，逐帧对照双方属性、状态、段位与积分刷新。
4. RunId 仍缺可靠的跨重启只读关联，沿用阶段 A 的分段记录与证据台账。回放、收藏、备注、单删与联网留待 C/D。
