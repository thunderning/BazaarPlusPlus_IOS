# 0.5.11 历史服务与 A–D 验收

基线 8ca4f20638de47989b0ec5ecbd758658646e7469。锁定 [Android、站点及服务端 7b58e6a](https://github.com/BazaarPlusPlus/BazaarPlusPlus/tree/7b58e6a1481b0a9c164b657a70e93b974a1dfe9b)，仅检查本机 Git 归档。此处描述该提交的契约，未向在线服务验证部署情况。

**本机历史无需登录。** 更多页可查看本地数据库状态、保存 BazaarDB 上传偏好（默认关）及经原生确认在系统浏览器前往 BPP 官网。插件内无法绑定、查询绑定状态或解绑，无法同步幽灵或发送对局包。登录官网后由网站提供绑定状态和解绑。插件不会收到登录结果。开启本机偏好不会发送数据，也不授权未来版本自动发送。没有游戏网络操作、游戏凭据读取、日志上报或自动探活。

## 服务边界

以下 S 为 bazaarplusplus-server，M 为 bazaarplusplus-mod/src/BazaarPlusPlus.ModApi，A 为同级 BazaarPlusPlus.Android，C 为同级 BazaarPlusPlus.Core，H 为 C/Game/HistoryPanel，T 为同级 BazaarPlusPlus.Mobile/History。

|核查项|锁定契约与证据|本版处理|
|---|---|---|
|BPP 绑定|S/docs/adr/0007、0008，S/src/http/schemas.ts 259–268，M/Clients/BppAccountClient.cs 20–43、89–105，T/TouchHistoryDialogs.cs 214–295。网站生成八位码，POST /account/bind 要求 bind_code、game_token、game_account_id、platform、flavor。服务端需向游戏方验证，成功只返回昵称和打码邮箱|禁止读取或转发游戏令牌。无独立授权换码，无绑定输入框，无本地绑定标志|
|状态、登录、退出和解绑|bazaarplusplus-site/docs/adr/0003，S/src/modules/web-account-api.ts 33–81、477–515、592–621、790–810、848–860。网站同源 POST /api/login 需要 Turnstile，网页会话为 HttpOnly Cookie。GET /api/me 只给邮箱及 game 昵称、关联时间。POST /api/unlink 保留网页会话，/api/logout 结束会话，删除账号另有路由|仅用户确认后外开 https://bazaarplusplus.com/account 。无 Cookie 复制、密码采集、模拟 Origin 或站点会话复用。ADR 0008 已移除设备令牌、/account/devices、/account/me 和影子鉴权，不能沿用早期 ADR 0006|
|幽灵归属|A/AndroidComposition.cs 309–354、Host/AndroidHistoryPorts.cs 16–20、GameInterop/AndroidClientCache.cs 9 起。Android 用 Profile.AccountId，独立于网站绑定。S/src/modules/ghost-battle-discovery.ts 73–137 仅按查询参数筛选，未给插件提供证明本人归属的会话|iOS 13334 静态元数据中 ClientCache 1240 有 Profile 和 PlayerProfile，Observable 1243 有 HasData、IsDirty、Value，PlayerProfile 1245 有 AccountId。字段同名无法证明时序、归属、切号清空或授权。没有读取其值，禁止手填任意 ID。缺可信本机账号来源或服务方支持的本人授权|
|幽灵拉取和详情|M/ModApiUploadDefaults.cs、ModApiRoutes.cs、Clients/GhostBattleClient.cs 21–78、156–212，H/Ghost/GhostBattleSyncService.cs 17–80、104–130、264–303，Storage/History/Ghost/GhostBattleLocalProjector.cs 35–96。GET /ghost-battles 传 player_account_id、limit，最多 200 条，服务端窗口五天。Android 另验签名下载链接、Bundle 和战斗归属|仅离线构造固定 HTTPS 请求。五分钟内抑制重复拉取。按 opponent.account_id 精确匹配本方，排除自己挑战自己，按 battle_id 去重，挑战者胜负反转，按时间倒序，每页六条。保留最近一次有效摘要集合，错误不覆盖。详情为双方摘要，未下载或解码战斗包，缺阵容、回放、幽灵收藏及胜负筛选|
|BazaarDB 账号|M/Clients/BazaarDbLinkClient.cs 50–108，H/HistoryPanelDecisions.cs 的 ResolveAccountLinkGate。非 PTR 且已开共享才允许兑换，https://bazaardb.gg/api/profile/link/redeem 接受 code 和 account_id|这是绑定兑换，不能用作上传或 BPP 登录。缺可验证账号和实际共享能力，不采集兑换码|
|上传|C/Config/BppSettings.cs 252–255，A/AndroidComposition.cs 141，S/docs/bazaardb-integration.md，S/src/bundle/open.ts 321–430，M/Bundle/BundleLimitsV6.cs，M/Clients/BundleUploadClient.cs 33–144。用户上传到 BPP，BazaarDB 用服务级权限拉取含结算截图的 Bundle|缺可靠 RunId、本人归属、合法 V6 Run 段及结算截图来源。禁止把普通本机 JSON、收藏、备注或假图直接发送。缺口补齐后仍需单独授权，不能使用服务级密钥|

## 离线实现与验证边界

- 原生 HistoryQueue 串行处理。HistoryServices 的生产实例不安装账号提供方、传输或上传生产者。桥只允许查询服务状态、写布尔偏好、按偏移读取幽灵摘要。官网入口为单独固定地址，原生确认后仍核对面板代次。UI 参照「历史对局绑定账号」的更多、本地状态、BazaarDB、BPP 层次，无测试账号入口。
- 仅本机偏好落在 Application Support/BazaarPlusPlus/history.sqlite.services.choice。普通 SQLite 仍为版本 3，无新增表。队列授权独立，偏好开启不触发入队。无授权时队列及缓存文件不生成。
- 原生离线桩模拟受信提供方完成登录，不模拟服务器绑定成功。登录单飞，取消、切号、退出后旧请求票据失效。授权记录整体替换，失败保留原会话。Apple 适配器用单个 ThisDeviceOnly、解锁时可读的 Keychain 项，更新时不先删旧项。生产无可用授权，不启用该适配器。GNUstep 用内存保险库，重建对象验证恢复，未实测 Keychain、锁屏或跨进程持久化。
- 缓存和队列用随机会话范围隔离，原子写入后才发布。切号或本机移除会话后丢弃旧状态并尝试删除旧文件，删除失败时新范围拒读旧内容。退出本机桩不表示服务端解绑。缓存仅保留时间、天时、结果、英雄、挑战者显示名、段位积分及本方进度。丢弃账号 ID、签名 URL 和任意扩展字段。读取再次校验字段。验收使用虚构标识。
- 请求模板限定 https://mod-api-v6.bazaarplusplus.com ，无 Cookie、Authorization 或实际传输。上传模板 POST /bundles 仅设 application/x-bpp-bundle-v6、长度和 Content-Digest，调用方必须提供经校验的不可变 V6 二进制，不能将队列元数据当请求体。V6 要求 16 字节前缀、清单、Run 段及投影、各段摘要，共享还需 JPEG/WebP 截图。未生成或上传这些字节。
- 队列以 run_id 和 bundle_id 去重，仅存引用、状态、重试次数和到期时间。同一时间只允许一个在途任务。中断后复用原 ID，201 stored 或 200 duplicate 必须双 ID 对应。409 run_already_bundled 视为已存在，bundle_id_conflict 和明确的永久错误停发。其余错误含回执不符按 30 秒起指数退避，最高一小时，支持 Retry-After（上限一天）。关闭授权清未完成任务，保留完成标记至会话移除。未做真实后台定时发送、远端投递确认或跨账号全局去重。
- 本地验证接口为原生会话、投影、队列和 SQLite 归档，浏览器只测解包页面与外置模拟桥。macOS 可用 `clang -fobjc-arc -Isrc/ios tests/native/test_history_services.m src/ios/HistoryServices.m src/ios/HistoryArchive.m src/ios/HistoryStore.c -framework Foundation -framework Security -lsqlite3 -o /tmp/history-services && /tmp/history-services`。测试不访问网络。

## A–D 全量对标总表

详见 [A 采集与字段台账](历史数据阶段A.md)、[B 入口与面板](历史面板阶段B.md)、[C 收藏、删除与回放](历史收藏阶段C.md) 以及上面的 D 契约。表中本机实现均需真机复核，桩验证不代表线上可用。

|阶段|Android 7b58e6a 能力|iOS 0.5.11 结果与差异|
|---|---|---|
|A|RunInitialized、服务器 RunId、续局|部分。对象与本机 UUID，换对象或重启分段，不猜测合并|
|A|生命周期、模式、英雄、日时、胜负、时长、结算|本机帧采样，观测时长，结算校验。跨中断不推断结果|
|A|段位、分区、积分变化|首读、开场及结算页最多 15 秒补读，同赛季有变化才记差值|
|A|PvP 开窗、战斗 ID、战果|本机独立 ID，连续帧单项计数增加才确认，缺证显示未知|
|A|对手姓名、英雄、段位、等级、声望、胜场|部分。对象和英雄校验，晚到资料独立保留，有同英雄残留风险|
|A|双侧棋盘、技能、玩家属性、卡牌实例、附魔、格位、标签|采样可读字段，不混用两侧，缺失不补。无仓库与解锁位图|
|A|战斗动态更新、临时属性|开场和约一秒后两帧，不含完整事件或状态来源|
|A/B|存储和保留|本机共享，保留 100 局已结算，未完成独立保存。0.5.7 旧表、0.5.8/9 v2 升至 v3，0.5.10 v3 直读|
|B|大厅、设置、战斗菜单入口|三处复用同一 CoreWebHost，原生触点和转场待验|
|B|普通对局、筛选、逐场翻页|本机离线，英雄筛选、局和场各六条、会话代次防迟到，清除确认|
|B|上对手下本方、技能、逐帧切换|本地可用，旧记录可仅有本方，无战斗回退最后采样|
|B|卡牌、技能详情及 Tooltip|[单卡说明](历史面板阶段B.md)采用同品阶图鉴、附魔与可确认的实录冷却和弹药上限，属性表限取证时查看|
|C|收藏和星标|本机 PvP 独立副本，倒序分页。原局删除、清除或裁剪后保留，未做幽灵收藏|
|C|备注和移除|500 UTF-16 单元，编辑、清空、失败重试和取消收藏确认|
|C|删除|确认删除整局，当前采集局保护，不支持删局内单场|
|C|回放采集、压缩、清单和素材|不可用。两帧快照不够重建，无授权本地导出和旧场载入契约|
|C|回放门控、播放、返回|仅显示阻塞原因，桥拒绝启动。无播放、录屏、恢复和返回链|
|D|更多页、数据库和服务状态|本机状态、共享偏好、官网入口。无远程健康探测|
|D|BPP 登录、绑定、状态、解绑、持久化|外部官网管理状态及解绑。插件内不可用。原生会话生命周期与 Keychain 适配仅离线验证或编译|
|D|幽灵同步、缓存和账号隔离|无真实拉取。离线验证请求、过滤、反转、缓存、切号与迟到丢弃|
|D|幽灵列表、详情、阵容及回放|独立页签及阻塞原因，摘要分页和详情用桩验证。无真实下载、阵容、回放|
|D|BazaarDB 开关、绑定和上传|独立本机偏好默认关，状态显示未发送。无兑换、截图、封包或外发|
|D|发送队列、重试和去重|原生离线桩验证入队、回执匹配、重启、退避和撤销。未接线上投递|

## 统一真机清单（均待另行授权）

1. 备份四代数据库与伴随文件的副本，各冷启两次。按局核对摘要、详情字节、顺序、未完成、星标、收藏备注，覆盖无 JSON 扩展、读写失败、满盘、升级回滚、裁剪与清除。用脱敏证据，勿导出账号值。
2. 断网、未登录时从大厅、设置、战斗菜单分别冷开、热开、快速关闭重开，验证原按钮不误触，原生关闭槽、安全区、横竖屏、后台、内存压力、大库翻页、英雄切换与慢响应。
3. 普通和排位对照每日日时、模式、计数、观测时长、结算、段位与积分补读。连战同英雄，验证双方、技能、格位、同模板不同实例、临时负增益、晚到资料、图鉴缺失和奖励场景。测主线程耗时、长局内存和库大小。
4. 星标、备注、中文输入法、键盘压缩、500 单元、取消与保存失败、源局清除后收藏保留、末页删除和当前局保护。重启确认持久化，取消收藏后核对原局。
5. 更多与幽灵应明确不可用，开关默认关，取消不修改，重启保留选择但不发包。官网确认框只验取消。检查脱敏本地文件，确认没有凭据、截图和上传文件。若将来获原生授权，在隔离测试环境用桩验证 Keychain 锁屏、重签名、原子替换、并发登录、退出、切号、旧响应与队列重启。禁止向真实服务发测试数据。
6. **跨重启 RunId 专项**。仅在获准的只读本地接口上，记录开局、跨日、断线恢复、重新创建对象、杀进程重进同局、结算回大厅、同英雄同模式新局的时点及候选标识相等性。正例必须同局稳定，反例必须新局不同，退出清空且无旧缓存误配。不得使用初始化消息、网络、凭据、时间或英雄拼接。当前 Data.Run 未证实该标识，保留分段。
7. **真实回放专项**。对连续两场、奖励态、用户点原生重播、返回、次日、大厅和冷启，只观察授权的按钮状态、场景、播放事件和生命周期。须取得离线导出、素材版本与场次对应、完整性、任意旧场只读载入与安全返回证据。当前仅验禁用。具备受支持的本地入口后另验损坏、取消、重复启动、转场、回滚、恢复原选择和无重复采集。不得读取原始消息、重放网络包或改写游戏状态。
