# iOS 打包流程

当前项目将在 `D:/bazaar_IOS_2` 重新设计和实现产品界面、交互、iOS 适配及共享 Core 接入。`D:/bazaar_ios` 的旧 IPA、面板和脚本属于接口探针，以下记录其已经走通的构建、校验和真机交接流程，供新项目建立自己的打包入口时参考。

## 输入与本机工具

| 项目 | 旧探针流程与本机核对 |
|---|---|
| 游戏输入 | 当前项目根目录的现有基准 IPA。已读取包内版本 1.0.10、构建 13334，包内没有旧探针的面板资源。输出使用独立路径。 |
| 工具链 | Windows 本机 Python 3.12.10、Node.js 24.21.0。iPhoneOS 27.2 SDK 与 LLVM `llvm-mingw-20261020` 位于 `%LOCALAPPDATA%/NS Port Builder`，已确认 SDK、`clang.exe` 和 `ld64.lld.exe` 存在。 |
| 图鉴输入 | 旧流程以本机 `GameData.db` 和 `translations/zh-CN.bytes` 为主要目录数据，以 `D:/bazaar_plugin/bazaar-helper_1/data` 的物品、技能和译名导出补旧模板 ID。两组数据均已检查存在。新项目需单独按目标版本核对卡图和目录覆盖。 |
| 其他资源 | 旧脚本从旧工作区生成面板 HTML，读取旧事件目录及十胜种子。新打包入口使用新项目的功能资源和共享 Core 产物。 |

## 构建和校验顺序

1. **确定构建输入。** 记录游戏版本和构建号、新项目源码版本、上游 Core 版本、目录和十胜数据版本、测试目标。保留基准 IPA，给本轮输出单独命名。
2. **运行产物前检查。** 先核对卡牌目录、译名、卡图与测试数据，运行当前改动的逻辑或资源校验。旧项目的 Node 面板回归在本次复跑时 18 项全通过，可以作为旧探针流程参考。
3. **编译并打包。** 构建 iPhone 的 arm64 产物，使用与目标游戏输入匹配的部署版本。新项目将自身的面板资源、首版所需的数据和共享 Core 构建产物放入测试包。历史脚本是在临时目录完成构建后才输出 IPA。
4. **复核 IPA。** 检查 ZIP 完整性、包内目标游戏版本和新增资源；核对本轮二进制与资源和构建输入相符。旧脚本还检查未改动条目的大小和 CRC。记录产物路径、构建标记、字节数和 SHA-256。
5. **签测与结果回收。** 用本页记录的构建产物交给 Luna 子代理，通过 `bazaar-ios-test` 在配对 iPhone 上安装并验收。主代理核对设备上的构建标记、原生界面、截图和日志。实测接口录入 [接口文档](接口文档.md)，相应用例记入任务单。构建校验和设备验收各自记录结果。

## 旧探针构建参考

旧脚本的参数顺序为 `source output sdk llvm catalog`，可用 `--game-cache` 指定桌面游戏缓存。脚本会从自身所在的旧工程读取面板、事件目录和十胜种子。以下命令用于复现历史探针，当前项目的新打包入口随新实现建立。

```powershell
$toolRoot = Join-Path $env:LOCALAPPDATA 'NS Port Builder'
$sdk = Join-Path $toolRoot 'sdks/iPhoneOS27.2.sdk'
$llvm = Join-Path $toolRoot 'tools/llvm-mingw-20261020/bin'
$cache = Join-Path $env:USERPROFILE 'AppData/LocalLow/Tempo Storm/The Bazaar/prod/cache'
$catalog = 'D:/bazaar_plugin/bazaar-helper_1/data'
$inputIpa = 'D:/bazaar_IOS_2/com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa'
$outputIpa = 'D:/bazaar_ios/TheBazaar-1.0.10-13334-interface-probe-local.ipa'
python -B 'D:/bazaar_ios/build_ios_panel.py' $inputIpa $outputIpa $sdk $llvm $catalog --game-cache $cache
if ($LASTEXITCODE -ne 0) { throw 'IPA 构建失败' }
Get-FileHash -LiteralPath $outputIpa -Algorithm SHA256
```

参考工件为旧项目 `TheBazaar-1.0.10-13334-zhCN-catalog-runtime-probe-v13-r2.ipa`。本轮读取了包内版本和资源清单，文件为 2,791,964,001 字节，SHA-256 为 `92D3769E1F7AC5A2A6D37400BCE2F904B1C291EAEEA17C15B26E0F84BEEB61E4`。本轮验证了脚本参数和工具路径，未执行重新打包或真机安装。 [旧打包脚本](../../bazaar_ios/build_ios_panel.py) · [旧构建条件](../../bazaar_ios/iOS可行性与读取路径分析.md) · [旧打包验收记录](../../bazaar_ios/iOS可行性与读取路径验收报告.md)

