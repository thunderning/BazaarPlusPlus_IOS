# iOS 打包流程

当前项目自 `v0.5.0` 起采用「**独立动态库插件包（`BazaarPlusPlus.dylib` + `BPPCatalog.bundle`）+ 零编译依赖原包注入器（`inject_ipa.py` / `inject_ipa_gui.py`）**」的分发架构，彻底解耦插件构建与游戏本体 IPA。

## 使用已有面板资源打包插件

如果面板源码没有变化，可以复用已有面板目录，或从本仓库的正式 Release 插件 ZIP（例如 `v0.5.2`）中解压 `BPPCatalog.bundle`。此流程需要 Git、Python 3.11+ 和 iPhoneOS 工具链。原版 IPA 和游戏缓存用于重新导出图鉴或测试注入。

### Windows

使用 iPhoneOS SDK 和包含 `clang.exe`、`ld64.lld.exe` 的 LLVM 工具链。

```powershell
python -B scripts/build_plugin.py $sdk $llvm $panel out/release --reuse-panel
```

`$panel` 指向已有面板目录或解压后的 `BPPCatalog.bundle`。脚本会核对 `panel-inputs.json` 中的文件哈希、上游 Core 修订，以及面板构建源码是否与当前提交一致。若本地为浅克隆，需要获取该面板记录的 Git 提交。面板源码有变更时，用下面的流程重新准备资源。

在 Windows 上复制或检出 iPhoneOS SDK 时，需要保留 SDK 的符号链接和 framework 重导出库。例如 iOS 26.2 的 UIKit 头文件依赖 `System/Library/SubFrameworks`，链接时还会读取 `System/Library/PrivateFrameworks` 和 `System/Cryptexes` 下的系统库 `.tbd` 存根文件。

### macOS

使用包含 iPhoneOS SDK 的完整 Xcode，并确保 `xcode-select -p` 指向该 Xcode。设置 SDK 与工具链路径后，可以运行实际 iOS dylib 测试并构建插件 ZIP。

```bash
export BPP_IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
export BPP_LLVM_BIN="$(dirname "$(xcrun --sdk iphoneos --find clang)")"
python3 -B -m unittest discover -s tests -p 'test_*.py' -v
python3 -B scripts/build_plugin.py "$BPP_IOS_SDK" "$BPP_LLVM_BIN" \
  /path/to/BPPCatalog.bundle out/release --reuse-panel
```

原生 `ld` 链接后，脚本用 `codesign` 执行并验证 ad-hoc 签名。若工具目录提供 `ld64.lld`，脚本优先使用它的 ad-hoc 签名功能。SDK 版本依次从 `SDKSettings.json` 和 `SDKSettings.plist` 读取，无法读取时使用 `26.2.0`，显式传入的 `--sdk-version` 优先。

### GitHub Actions

[`macOS plugin CI`](../.github/workflows/ci-build-plugin.yml) 在发往 `main` 的 PR、推送到 `main` 和手动运行时启动。工作流用 Xcode 的 iPhoneOS SDK 运行 Python 全量测试（含最小 dylib 验证）、Node 图鉴测试、原生 C11 测试，并构建和验证完整 dylib。

工作流默认获取本仓库最新正式 Release，手动运行时可用 `release_tag` 选择其他正式 Release。它要求该 Release 有唯一匹配的插件 ZIP，只提取其中的 `BPPCatalog.bundle`。面板输入和源码匹配时，完整插件 ZIP 可在对应运行的 **Artifacts** 区域下载（`BazaarPlusPlus-iOS-plugin`）。确认面板源码变化时，日志会列出改动路径并跳过 ZIP，测试和 dylib 构建仍会执行。下载、解压、校验和构建错误会使工作流失败。

## 构建输入与工具链要求

| 项目 | 说明与用途 |
|---|---|
| 基准游戏 IPA | 干净脱壳版《The Bazaar》IPA（例如 `1.0.10 / 13334`）。仅用于提取基准卡图/构建 `BPPCatalog.bundle` 与测试注入，不随插件包分发。 |
| 本机工具链 | Python 3.11+（推荐 3.12+，导出卡图需安装 `UnityPy==1.25.4`）、Node.js 20+、.NET 10 SDK，以及用于构建 arm64 `.dylib` 的 iPhoneOS SDK 和 LLVM（`clang` / `ld64.lld`）或 Xcode（`clang` / `ld` / `codesign`）。 |
| 上游与游戏数据 | 本机游戏缓存 `GameData.db` 与 `translations/zh-CN.bytes`，以及带 `.git` 的上游 `BazaarPlusPlus` 仓库检出（须匹配 `src/CatalogCore/upstream-revision.txt` 记录的提交哈希）。 |
| 用户侧注入工具 | `scripts/inject_ipa_gui.py`、`scripts/inject_ipa.py` 与 `scripts/macho_inject.py`（纯 Python 标准库），在用户电脑上无需 Xcode / LLVM / SDK 即可通过图形界面或命令行将独立插件包注入任意干净脱壳《The Bazaar》IPA。 |

## 构建和校验顺序

1. **确定构建输入。** 核对 `VERSION`、已提交 Git 修订、`src/CatalogCore/upstream-revision.txt`、游戏数据缓存与十胜语料。`scripts/panel_manifest.py` 强制要求工作区已跟踪文件无未提交修改。
2. **运行自动化测试。**
   - 原生 C 核测试：`clang -std=c11 -Wall -Wextra -Werror -O2 tests/native/test_runtime_and_frame.c src/ios/UnityRuntimeCache.c src/ios/GameFrameSchedule.c`
   - Node 图鉴投影测试：`node --test tests/catalog-data.test.mjs`
   - Python Mach-O 注入测试：`python -B -m unittest discover -s tests -p "test_*.py" -v`。设置 `BPP_IOS_SDK` 和 `BPP_LLVM_BIN` 可指定测试使用的 SDK 和 LLVM，启用 arm64 动态库编译验证。
3. **准备面板与共享 Core（`scripts/prepare_panel.ps1`）。** 生成 `BPPCatalog` 面板目录、`catalog.json`、回退卡图、`_framework/*.wasm` 与 `panel-inputs.json` 校验清单。
4. **构建独立插件包（`scripts/build_plugin.py`）。**
   - 将 `src/ios/` 全部 C / Objective-C 模块编译链接为 arm64 动态库 `BazaarPlusPlus.dylib`（`-dylib -install_name @rpath/BazaarPlusPlus.dylib`），并进行 ad-hoc 签名；
   - 通过 `macho_inject.verify_dylib()` 校验 Mach-O 类型、安装名、签名加载命令、零非系统库依赖与构建标记；
   - 组装 `BazaarPlusPlus-iOS-v<VERSION>-plugin/`、`BazaarPlusPlus-iOS-v<VERSION>-plugin.zip` 与 `.build.json`（包含 `BazaarPlusPlus.dylib`、`BPPCatalog.bundle/`、`plugin.json`、`inject_ipa_gui.py`、`inject_ipa.py`、`macho_inject.py`、`BPP-Injector.bat` 与 `INSTALL.md`）。
5. **注入与 IPA 校验（`scripts/inject_ipa.py` 或兼容包装 `scripts/package_ipa.py`）。**
   - 校验目标 IPA 的 `CFBundleIdentifier` 与 `UnityFramework.framework`，确认主程序未加密（`cryptid == 0`）且未重复注入；
   - 向原主程序写入 `LC_LOAD_DYLIB`（`@rpath/BazaarPlusPlus.dylib`）并按 Apple Mach-O 规范重写 SHA-256 ad-hoc 代码签名，将 `BazaarPlusPlus.dylib` 放入 `Frameworks/`、`BPPCatalog.bundle/` 放入 `.app/` 根目录；
   - 校验输出 IPA 的 ZIP 完整性、所有未修改原始条目的 CRC 与大小不变、主程序加载命令与代码签名有效，以及新增文件的逐项 SHA-256，最后写出 `.build.json`。
6. **真机安装与验收。** 将独立插件包放入 LiveContainer Tweaks 目录，或将注入后的 IPA 侧载到配对 iPhone 上启动验证，核对构建标记、原生提示/预览、图鉴、十胜推荐与战斗状态栏表现，并将新接口结论录入 [接口文档](接口文档.md)。

## 构建命令速查

```powershell
$dotnet   = '<PATH_TO_DOTNET_EXE>'       # 例如 .../dotnet-10.0.x/dotnet.exe
$sdk      = '<PATH_TO_IPHONEOS_SDK>'     # 例如 .../sdks/iPhoneOS.sdk
$llvm     = '<PATH_TO_LLVM_BIN>'         # 包含 clang.exe 与 ld64.lld.exe
$upstream = '<PATH_TO_UPSTREAM_REPO>'    # 上游 BazaarPlusPlus Git 检出目录
$cache    = Join-Path $env:USERPROFILE 'AppData/LocalLow/Tempo Storm/The Bazaar/prod/cache'
$ipa      = '<PATH_TO_STOCK_IPA>'        # 干净脱壳原版 IPA

# 1. 准备面板资源与共享 Core WASM
$panel = ./scripts/prepare_panel.ps1 $dotnet $upstream $ipa $cache | Select-Object -Last 1
if ($LASTEXITCODE -ne 0) { throw '面板准备失败' }

# 2. 构建独立插件包
python -B scripts/build_plugin.py $sdk $llvm $panel out/release
if ($LASTEXITCODE -ne 0) { throw '插件包构建失败' }

# 3. 将插件包注入干净脱壳 IPA（可选，验证注入产物）
$ver = (Get-Content VERSION -Raw).Trim()
python -B scripts/inject_ipa.py $ipa "out/release/BazaarPlusPlus-iOS-v$ver-plugin.zip" "out/release/TheBazaar-BPP-v$ver.ipa"
if ($LASTEXITCODE -ne 0) { throw 'IPA 注入失败' }
```
