# iOS 打包流程

当前项目自 `v0.5.0` 起采用「**独立动态库插件包（`BazaarPlusPlus.dylib` + `BPPCatalog.bundle`）+ 零编译依赖原包注入器（`inject_ipa.py`）**」的分发架构，彻底解耦插件构建与 2.8 GB 游戏本体。

## 输入与本机工具

| 项目 | 本机环境核对与用途 |
|---|---|
| 游戏输入 | 根目录干净脱壳基准 IPA（如 `1.0.10 / 13334`）。仅用于提取基准卡图/构建 `BPPCatalog.bundle` 与测试注入，不随插件包分发。 |
| 工具链 | Windows 本机 Python 3.12.10、Node.js 24.21.0、.NET 10 SDK（`%LOCALAPPDATA%/NS Port Builder/tools/dotnet-10.0.403/dotnet.exe`）。iPhoneOS 27.2 SDK 与 LLVM `llvm-mingw-20261020` 位于 `%LOCALAPPDATA%/NS Port Builder`，用于编译独立 `BazaarPlusPlus.dylib`。 |
| 图鉴输入 | 本机游戏缓存 `GameData.db` 与 `translations/zh-CN.bytes`，以及带 `.git` 的上游仓库检出（如 `D:/BazaarPlusPlus-upstream`，须匹配 `src/CatalogCore/upstream-revision.txt`）。 |
| 用户侧注入工具 | `scripts/inject_ipa_gui.py`、`scripts/inject_ipa.py` 与 `scripts/macho_inject.py`（纯 Python 标准库），在用户电脑上无需 Xcode/LLVM/SDK 即可通过图形界面或命令行将独立插件包注入任意干净脱壳《The Bazaar》IPA。 |

## 构建和校验顺序

1. **确定构建输入。** 核对 `VERSION`、已提交 Git 修订、`src/CatalogCore/upstream-revision.txt`、游戏数据缓存与十胜语料。`scripts/panel_manifest.py` 强制要求工作区已跟踪文件无未提交修改。
2. **运行自动化测试。**
   - 原生 C 核测试：`clang.exe -std=c11 -Wall -Wextra -Werror -O2 tests/native/test_runtime_and_frame.c src/ios/UnityRuntimeCache.c src/ios/GameFrameSchedule.c`
   - Node 图鉴投影测试：`node --test tests/catalog-data.test.mjs`
   - Python Mach-O 注入测试：`python -B -m unittest discover -s tests -p "test_*.py" -v`
3. **准备面板与共享 Core（`prepare_panel.ps1`）。** 生成 `BPPCatalog` 面板目录、`catalog.json`、回退卡图、`_framework/*.wasm` 与 `panel-inputs.json` 校验清单。
4. **构建独立插件包（`scripts/build_plugin.py`）。**
   - 将 `src/ios/` 全部 C / Objective-C 模块编译链接为 arm64 动态库 `BazaarPlusPlus.dylib`（`-dylib -install_name @rpath/BazaarPlusPlus.dylib -adhoc_codesign`）；
   - 通过 `macho_inject.verify_dylib()` 校验 Mach-O 类型、安装名、ad-hoc 签名、零非系统库依赖与构建标记；
   - 组装 `BazaarPlusPlus-iOS-v<VERSION>-plugin/`、`BazaarPlusPlus-iOS-v<VERSION>-plugin.zip` 与 `.build.json`（包含 `BazaarPlusPlus.dylib`、`BPPCatalog.bundle/`、`plugin.json`、`inject_ipa_gui.py`、`inject_ipa.py`、`macho_inject.py`、`BPP-Injector.bat` 与 `INSTALL.md`）。
5. **注入与 IPA 校验（`scripts/inject_ipa.py` 或兼容包装 `scripts/package_ipa.py`）。**
   - 校验目标 IPA 的 `CFBundleIdentifier` 与 `UnityFramework.framework`，确认主程序未加密（`cryptid == 0`）且未重复注入；
   - 向原主程序写入 `LC_LOAD_DYLIB`（`@rpath/BazaarPlusPlus.dylib`）并按 Apple Mach-O 规范重写 SHA-256 ad-hoc 代码签名，将 `BazaarPlusPlus.dylib` 放入 `Frameworks/`、`BPPCatalog.bundle/` 放入 `.app/` 根目录；
   - 校验输出 IPA 的 ZIP 完整性、所有未修改原始条目的 CRC 与大小不变、主程序加载命令与代码签名有效，以及新增文件的逐项 SHA-256，最后写出 `.build.json`。
6. **签测与结果回收。** 将独立插件包（LiveContainer Tweaks 模式）或注入后的 IPA 交给 Luna 子代理，通过 `bazaar-ios-test` 在配对 iPhone 上安装并验收。主代理核对设备上的构建标记、原生界面、截图和日志，实测接口录入 [接口文档](接口文档.md)。

## 构建命令速查

```powershell
$tools = Join-Path $env:LOCALAPPDATA 'NS Port Builder'
$dotnet = Join-Path $tools 'tools/dotnet-10.0.403/dotnet.exe'
$sdk = Join-Path $tools 'sdks/iPhoneOS27.2.sdk'
$llvm = Join-Path $tools 'tools/llvm-mingw-20261020/bin'
$cache = Join-Path $env:USERPROFILE 'AppData/LocalLow/Tempo Storm/The Bazaar/prod/cache'
$ipa = (Resolve-Path 'com.playthebazaar.TheBazaar_1.0.10_us_iphone_dumpipa.com.ipa').Path
$env:PYTHONPATH = (Resolve-Path 'out/catalog-export-deps').Path

$panel = ./scripts/prepare_panel.ps1 $dotnet 'D:/BazaarPlusPlus-upstream' $ipa $cache -TenWinCorpus 'out/ten-win-builds.json' | Select-Object -Last 1
if ($LASTEXITCODE -ne 0) { throw '面板准备失败' }

python -B scripts/build_plugin.py $sdk $llvm $panel out/v0.5.0
if ($LASTEXITCODE -ne 0) { throw '插件包构建失败' }

python -B scripts/inject_ipa.py $ipa out/v0.5.0/BazaarPlusPlus-iOS-v0.5.0-plugin.zip out/v0.5.0/TheBazaar-1.0.10-13334-BPP-v0.5.0.ipa
if ($LASTEXITCODE -ne 0) { throw 'IPA 注入失败' }
```
