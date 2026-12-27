# iOS 打包流程

从 `v0.5.3` 起，同一版本发布两个独立 ZIP，版本号取自仓库的 `VERSION`。

| 发布资产 | 内容与用途 |
|---|---|
| `BazaarPlusPlus-iOS-v<VERSION>-plugin.zip` | `BazaarPlusPlus.dylib`、`BPPCatalog.bundle/`、`plugin.json`、安装说明和许可证。LiveContainer 或直接注入时使用此包。 |
| `BazaarPlusPlus-iOS-v<VERSION>-injector.zip` | 图形界面、命令行注入器、Windows 启动脚本及使用说明。运行时选择单独下载的插件 ZIP 或已解压的插件目录。 |

## 新版脱壳 IPA 的离线 IL2CPP 自检

在仓库根目录用 Python 3.11+ 运行 `python -B scripts/check_il2cpp_compat.py "新版.ipa"`，也可传入已解压的 `.app` 或包含 `UnityFramework` 和 `global-metadata.dat` 的目录。仅使用标准库，按需读取这两个文件和 `Info.plist`。若 IPA 中央目录损坏，会提示并尝试按本地文件头验证三项的长度与 CRC，结果仅适用于这三项，不能据此认定整包完整。

`--json` 输出明细到标准输出，`--json report.json` 保存明细。退出码 `0` 表示通过，`1` 表示解析、加密、核心依赖或指纹检查失败，`2` 表示只有可选依赖缺失（`--strict-optional` 将其升为 `1`）。当前支持 arm64 和 metadata v39。按源码检查 `BindUnity` 的 45 个必选导出及 6 个可选导出（含回放反射接口）。方法按名称和参数个数匹配。委托代码可能位于 `__TEXT,il2cpp`，因此与 `__TEXT,__text` 分节统计。指纹命中只证明序列存在，方法入口、实际签名和对象布局仍需真机核验。

## 双通道部署与白天远程测试更新

两条通道都使用下文 `build_plugin.py` 的产物，面向 **LiveContainer 独立插件**。私仓补丁仅供测试，不改变正式 Release 的两个 ZIP。先在 LiveContainer → Tweaks 创建 `bazaar`，长按游戏 → Settings → Tweak Folder 选它。**每次更新前完全退出游戏和 LiveContainer，备份旧的两件套到 Tweaks 外**。首次安装、无法确认手机基线、漏装过数据更新或更新中断时，先装完整包。以下真机、GitHub 发布及 Bark 跳转流程待 Gate-CI-wsl 首测，耗时受网络和系统授权影响。

### 通道 A · 晚上在家用 USB

Gate-CI-wsl 使用已配对并信任电脑的解锁 iPhone。Windows 的 Apple 设备服务须可从 WSL 的 `127.0.0.1:27015` 访问，无需将端口开放到局域网。下面以支持 FUSE 的 WSL 和单台设备为例，先用 [libusbmuxd](https://github.com/libimobiledevice/libusbmuxd#environment) 和 [ideviceinstaller](https://github.com/libimobiledevice/ideviceinstaller) 核对设备和**实际签名后的** LiveContainer 应用 ID。

```bash
export USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015
ideviceinfo -k DeviceName
ideviceinstaller list | grep -i LiveContainer
```

[ifuse 的 --documents](https://github.com/libimobiledevice/ifuse#usage) 直接挂载该应用的 Documents。手机目标是 `/Documents/Tweaks/bazaar`，挂载点下不要再加 Documents。先确认已有备份、目标目录专用于 BPP，再在仓库根目录执行下列子 shell。示例将旧目录移出 Tweaks，整包换新，卸载再挂载回读，防止旧图或 WASM 残留。

```bash
(
set -eu
app='替换为上一步的实际应用ID'
src="$PWD/out/release/BazaarPlusPlus-iOS-v$(tr -d '[:space:]' < VERSION)-plugin"
mnt=$(mktemp -d)
sums=$(mktemp)
trap 'if mountpoint -q "$mnt"; then fusermount3 -u "$mnt"; fi; rmdir "$mnt"; rm -f "$sums"' EXIT
(cd "$src" && find BazaarPlusPlus.dylib BPPCatalog.bundle -type f -exec sha256sum {} +) > "$sums"
test -s "$sums"
ifuse --documents "$app" "$mnt"
mountpoint -q "$mnt"
dest="$mnt/Tweaks/bazaar"
test -d "$dest"
mv "$dest" "$mnt/bazaar-backup-$(date +%s)"
mkdir "$dest"
cp -R "$src/BazaarPlusPlus.dylib" "$src/BPPCatalog.bundle" "$dest/"
fusermount3 -u "$mnt"
ifuse --documents "$app" "$mnt"
mountpoint -q "$mnt"
(cd "$dest" && sha256sum --check --quiet "$sums")
echo '回读 SHA-256 全部通过'
)
```

只在核验通过后启动游戏。若断连、无 Documents 权限或比对失败，停下并从备份恢复整个 `bazaar`。保留本次已装版本的 `panel-inputs.json` 独立副本，作为下一次增量的基线。

### 通道 B · 白天用私有 Release、Bark 与快捷指令

#### 发布机一次性配置

1. 使用 Python 3.11+ 和已登录 github.com 的 GitHub CLI。发布账号需要私仓 `thunderning/bpp-ios-private-transfer` 的 Release 与默认分支 Contents 写权限，仓库须已初始化。手机使用另一枚只读令牌。
2. 在 Bark 中复制本机的 HTTPS 推送地址。用编辑器在仓库外填写以下两行，不把真实地址放进命令历史、日志、截图或 Git。参见 [Bark JSON POST 参数](https://github.com/Finb/Bark/blob/master/docs/tutorial.md)。

```bash
umask 077
mkdir -p ~/.config/bpp-deploy
touch ~/.config/bpp-deploy/bark.env
chmod 600 ~/.config/bpp-deploy/bark.env
nano ~/.config/bpp-deploy/bark.env
```

```dotenv
BPP_BARK_URL=https://api.day.app/替换为你的设备密钥
BPP_SHORTCUT_NAME=更新BPP
```

`--bark-env 路径` 改配置文件，两项同名环境变量分别优先。只写 `键=值`，无需 source。未配地址或 POSIX 文件对组/其他人开放时跳过推送。`--no-bark` 完全跳过配置。通知含版本、大小、说明和资产 API URL，说明中勿写敏感内容。通知失败不会撤销发布，可手动运行快捷指令。

#### 从已验收的手机基线生成和发布

```bash
build="out/release/BazaarPlusPlus-iOS-v$(tr -d '[:space:]' < VERSION)-plugin.build.json"
base="$HOME/.config/bpp-deploy/installed/panel-inputs.json"
# 推荐：日常远程测试默认统一走 --full 全量包（避免基线漂移与残留）
python3 -B scripts/publish_ota.py "$build" --full --dry-run
python3 -B scripts/publish_ota.py "$build" --full --notes '本次测试说明'
# 发布后务必回读远端 latest.json，确认 mode=full、assetName、assetSha256 与 build 标记
gh api repos/thunderning/bpp-ios-private-transfer/contents/latest.json --jq '.content' | base64 -d
```

> [!IMPORTANT]
> 日常远程测试推包**默认一律使用 `--full`**（确认远端 `latest.json` 为 `"mode": "full"`），不要默认发 `patch` 增量包（含 `--upload-full` 也会把主入口写成 `patch`）。仅在明确需要离线核验补丁体积时才使用 `--base-manifest`。

- 输入为当前 `*.build.json`，保留其引用的原始插件目录及 ZIP。基线首选上次**手机验收通过**后从对应构建复制的 `BPPCatalog.bundle/panel-inputs.json`。也可给旧的 bundle `build.json`（保留同目录匹配的 `panel-inputs.json`）或旧 `*.build.json`（保留其原路径、原摘要对应的完整 ZIP）。单独的 build 元数据不足以证明资源未变。不要用新清单覆盖旧基线后再比较。无基线只允许离线测量补丁或走全量。
- 默认写入 `out/ota/`，可用 `--output` 修改。补丁包括 dylib、plugin.json、bundle 一级文件（默认略过两份大数据）和 patch.json。后者记录载荷逐项 SHA-256 与两棵省略目录的文件数、汇总摘要。0.6.0 离线样本小于 1 MB，超过或等于 2 MB 会提示。`catalog.json` 或 `ten-win-builds.json` 变化必须加 `--include-data` 同带两份或走全量。`art/` 或 `_framework/` 增改删均须 `--full`。实物与当前清单不符时先重建。增量只覆盖，不删除旧一级文件，需清理时走全量。
- `--upload-full` 在增量旁附完整包，主入口仍为 patch。`--full` 仅发完整 plugin.zip，入口为 full。`--repo` 锁定上述私仓。标签由版本和构建来源前九位组成，如 `v0.6.0-f2b40c4c0`。同标签只补缺失资产，已有同名文件须大小、SHA-256 一致。若冲突，换新源码提交重新构建。脚本从 Release API 核对精确资产 URL、状态及摘要，再用 [Contents API](https://docs.github.com/en/rest/repos/contents) 更新默认分支根目录 latest.json，最后推送。若中途失败，检查远端 Release 与 latest 后再重试，不要并行发布。
- 验收后将已安装构建目录下的 `BPPCatalog.bundle/panel-inputs.json` 复制到上例 `$base`（先 `mkdir -p "$(dirname "$base")"`）。仅上传成功时不要移动基线。

#### iPhone 三步配置「更新BPP」

1. **导入签名件。** 在 GitHub Actions 手动运行 [Build BPP iOS Shortcut](../.github/workflows/build-shortcut.yml)，下载 `BPP-iOS-Shortcut`，解压后在 iPhone 打开 **更新BPP.shortcut**。也可按下方命令在 Mac 签名后传到手机。保留名称「更新BPP」，核对来源和两个请求地址。未签名文件只供构建。
2. **粘贴只读 PAT。** 在 [GitHub Fine-grained tokens](https://github.com/settings/personal-access-tokens) 生成短期令牌，Resource owner 选 `thunderning`，Only select repositories 仅勾 `bpp-ios-private-transfer`，仅授予 **Contents → Read-only** 和必需的 Metadata 读取权限。粘贴到导入问题，若未弹出或日后换令牌，编辑首个「文本」。令牌明文可见，注意 iCloud 同步，切勿分享已配置的指令、截图或重新签名上传，泄露立即撤销。
3. **选两个目录。** 编辑指令，按底部注释依次将两个「存储文件」设为「我的 iPhone/LiveContainer/Tweaks/bazaar」及其 **BPPCatalog.bundle** 子目录，两处均关闭「询问存储位置」、开启「覆盖现有文件」。保留上方完整包的询问开关。目录授权无法随文件分发，未选好不要运行。

每次先退出游戏和 LiveContainer，备份旧两件套。首次手动运行并授权，之后可点 Bark。核对版本、模式和说明再确认。旧通知会停止，手动运行可取最新。**full** 请选择 Tweaks 外的暂存目录保存 BPP.zip，在「文件」App 手动解压，移走旧两件，换入新 dylib 和整个 bundle（含 art 和 _framework）。**patch** 只覆盖清单中的插件与资源，保留卡图和 WASM。更新后核对目录、build.json，冷启动检查面板、卡图和十胜数据，再更新发布机基线。

<details>
<summary>Mac 签名、实现依据与首测边界</summary>

在仓库根目录使用 Python 3 和带「快捷指令」的 macOS。Apple 签名时会接收模板副本，仅使用未填令牌的模板。

```bash
python3 -B scripts/build_shortcut.py --output out/ota/更新BPP.unsigned.shortcut
shortcuts sign --mode anyone --input out/ota/更新BPP.unsigned.shortcut --output out/ota/更新BPP.shortcut
```

- Apple 说明了 [命令行签名](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac)、[导入问题](https://support.apple.com/guide/shortcuts/add-import-questions-to-shared-shortcuts-apdf330fd3a0/ios)、[URL 传入文本](https://support.apple.com/guide/shortcuts/run-a-shortcut-from-a-url-apd624386f42/ios) 和 [获取 URL 内容](https://support.apple.com/guide/shortcuts/request-your-first-api-apd58d46713f/ios)。plist 结构、客户端元数据和参数参考 [Cherri 结构记录](https://github.com/electrikmilk/cherri/blob/c50f7fca4ad075878e4c52cba999b7328ad432ae/.claude/skills/shortcut-format/SKILL.md)、[shortcut.go](https://github.com/electrikmilk/cherri/blob/c50f7fca4ad075878e4c52cba999b7328ad432ae/shortcut.go)、[动作定义](https://github.com/electrikmilk/cherri/tree/c50f7fca4ad075878e4c52cba999b7328ad432ae/actions) 和 [ScPL 旧版动作元数据](https://github.com/pfgithub/scpl/blob/master/src/Data/OutActions.json)。这些社区资料不能证明各 iOS 版本兼容。
- 通知地址和清单地址均须完整匹配目标仓库的资产 API。指令只向固定 latest.json API 和用数字 ID 重拼的资产 API 添加授权，验证 ZIP 的 SHA-256 后才存储或解压。[资产 API](https://docs.github.com/en/rest/releases/assets#get-a-release-asset) 可返回 302，重定向由系统处理，指令不会另行给外域加授权。WSL 无法验证系统的跨域请求头处理。不要手动转发 PAT。
- 本地仅检查二进制 plist 和离线逻辑。`AEA1` 只是文件头检查。托管 Mac 的签名权限、iOS 17/18/26 导入、Bark 跳转、目录选择及覆盖均待实测。若「文件」无法展开 bundle、返回路径无法核验或权限不足，停止并走 USB。保存后才可核对路径后缀和返回文件摘要，无法辨别同名目录或保证原子替换。若误选目录、写入中断或校验失败，先检查错误位置、恢复备份或重装完整包，再启动游戏。

</details>

## 单独打包桌面注入工具

仅需 Python 3.11+。构建脚本将现有工具脚本、Windows 启动脚本、说明和许可证打入 ZIP，并校验 ZIP 完整性。

```bash
python3 -B scripts/build_injector.py out/release
```

## 使用已有面板资源打包插件

如果面板源码没有变化，可以复用已有面板目录，或从本仓库的正式 Release 插件 ZIP（例如 `v0.5.2`）中提取 `BPPCatalog.bundle`。此流程只需要 Git、Python 3.11+、iPhoneOS SDK 与对应平台的 Clang / LLD（或 macOS Xcode）工具链，**不需要** Node.js、.NET、PowerShell 或游戏本体 IPA。原版 IPA 和游戏缓存仅在从源重新导出面板或测试 IPA 注入时使用。

### 主机环境要求与平台差异对照

| 主机环境 | 验证状态 | 复用同版本面板所需工具与输入 | 备注 |
|---|---|---|---|
| **Windows 原生** | 沿用既有流程（本次未实测） | Windows Git、Python 3.11+、`clang.exe`、`ld64.lld.exe`、iPhoneOS SDK、兼容面板 | 复制或检出 SDK 时须保留符号链接及 framework 重导出存根。 |
| **Windows 下 WSL2** | **已实测通过**（Ubuntu 26.04.1 LTS，WSL2 x86_64，ext4 工作区，基于 `1836b0da54e34bc685d0f063584d1dadadddd16c` / `v0.5.2`） | Linux Git、Python 3.11+、匹配主机架构的 Linux `clang` 与 `ld64.lld`（LLD Mach-O 驱动）、WSL 可读的 iPhoneOS SDK、兼容面板 | WSL 可直接读取 Windows 侧的 `/mnt/c/.../iPhoneOS.sdk`，无需复制到 ext4。 |
| **独立原生 Linux** | **仅脚本静态检查，未实测** | Linux Git、Python 3.11+、匹配主机架构的 Linux `clang` 与 `ld64.lld`、iPhoneOS SDK、兼容面板 | `build_plugin.py` 对 Linux 用户态的调用逻辑与 WSL2 一致，但尚未在独立原生 Linux 主机验证。 |
| **macOS** | **CI 持续验证**（`macos-26-intel`） | Git、Python 3.11+、完整 Xcode（含 `clang`、`ld`、`codesign` 与 iPhoneOS SDK）、兼容面板 | 若工具目录同时提供 `ld64.lld`，`build_plugin.py` 优先使用其 `-adhoc_codesign`；否则使用 `ld` + `codesign`。 |

**依赖分界说明（复用面板 vs 从源重建面板）**：
- **仅复用同版本 Release 面板构建插件包**：只需上表所列工具与面板目录，**无需** Node.js、.NET、PowerShell 或游戏 IPA。
- **从源重建面板（`scripts/prepare_panel.ps1`）**：除上述基础工具外，另需 PowerShell（`pwsh`）、Node.js 20+、.NET 10 SDK / WASM 工具链、本地游戏数据输入（`GameData.db`、`translations/zh-CN.bytes`、干净脱壳 IPA）及匹配 `src/CatalogCore/upstream-revision.txt` 的上游 `BazaarPlusPlus` Git 检出。

---

### Windows

使用 iPhoneOS SDK 和包含 `clang.exe`、`ld64.lld.exe` 的 LLVM 工具链。

```powershell
python -B scripts/build_plugin.py $sdk $llvm $panel out/release --reuse-panel
```

`$panel` 指向已有面板目录或解压后的 `BPPCatalog.bundle`。脚本会核对 `panel-inputs.json` 中的文件哈希、上游 Core 修订，以及面板构建源码是否与当前提交一致。若本地为浅克隆，需要获取该面板记录的 Git 提交。面板源码有变更时，用后文的完整流程重新准备资源。

在 Windows 上复制或检出 iPhoneOS SDK 时，需要保留 SDK 的符号链接和 framework 重导出库。例如 iOS 26.2 的 UIKit 头文件依赖 `System/Library/SubFrameworks`，链接时还会读取 `System/Library/PrivateFrameworks` 和 `System/Cryptexes` 下的系统库 `.tbd` 存根文件。

---

### WSL2 / Linux

以下流程在 Windows 下 WSL2（Ubuntu 26.04.1 LTS x86_64，工作区位于 ext4 文件系统）实测通过；独立原生 Linux 主机依据脚本静态检查需要同类环境与匹配主机架构的二进制工具，但尚未在独立原生 Linux 主机实测。

#### 1. 常见缺失项与工具链补齐

干净的 WSL2 / Linux 发行版通常缺少：
- **构建必需项**：`clang`、`ld64.lld`（LLD Mach-O 驱动）、iPhoneOS SDK、可复用的 `BPPCatalog.bundle`。
- **可选扩展项**：
  - `tkinter`（Tcl/Tk）：仅在运行 GUI 注入器（`scripts/inject_ipa_gui.py`）或完整 Python 单元测试（`tests/test_inject_gui.py`）时需要；Ubuntu 可通过 `sudo apt install -y python3-tk` 补齐。
  - `node`（Node.js 20+）：仅在运行 `tests/catalog-data.test.mjs` 或从源重建面板时需要。
  - `dotnet`（.NET 10 SDK）、`pwsh`（PowerShell）：仅在从源重建面板时需要。

Linux Clang / LLD 提供两种安装方式：

- **方式 A：常规系统安装（有 `sudo` 权限，推荐）**

  ```bash
  sudo apt update
  sudo apt install -y clang lld
  ```

  确认 `clang` 与 `ld64.lld` 位于同一工具目录（例如 `/usr/bin`），设置 `export BPP_LLVM_BIN=/usr/bin` 即可。

- **方式 B：无 root / 不改动系统环境的工作区提取（实测 Clang 21.1.8 / LLD 21.1.8）**

  若不希望修改系统全局环境，可使用 `apt-get download` + `dpkg-deb -x` 将对应版本的 `.deb` 包提取到工作区目录（以下示例以 Ubuntu `clang-21` / `lld-21` 为例，实际包名与版本号请按当前发行版仓库调整）：

  ```bash
  bpp_inputs="$PWD/out/wsl-inputs"
  mkdir -p "$bpp_inputs/debs" "$bpp_inputs/llvm"
  (
    cd "$bpp_inputs/debs"
    apt-get download clang-21 lld-21 \
      libclang-cpp21 libclang-common-21-dev \
      llvm-21-linker-tools libclang1-21
    for pkg in ./*.deb; do
      dpkg-deb -x "$pkg" "$bpp_inputs/llvm"
    done
  )
  export LD_LIBRARY_PATH="$bpp_inputs/llvm/usr/lib/x86_64-linux-gnu:$bpp_inputs/llvm/usr/lib/llvm-21/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  export BPP_LLVM_BIN="$bpp_inputs/llvm/usr/lib/llvm-21/bin"
  "$BPP_LLVM_BIN/clang" --version
  "$BPP_LLVM_BIN/ld64.lld" --version
  ```

#### 2. iPhoneOS SDK 路径与结构要求

- **路径配置**：通过环境变量 `BPP_IOS_SDK`（或直接传入路径 `/path/to/iPhoneOS.sdk`）指定 SDK 目录。在 WSL2 下，**可直接读取 Windows 侧路径**（例如 `/mnt/c/.../iPhoneOS.sdk`），无需复制到 ext4。
- **结构要求**：SDK 必须包含完整的框架头文件（如 `System/Library/Frameworks/UIKit.framework/Headers/UIKit.h`、`WebKit` 等 framework headers，以及存在时的 `System/Library/SubFrameworks`）与链接存根（`.tbd`、`libSystem`、`System/Library/PrivateFrameworks`、`System/Cryptexes` 等）。解压或复制 SDK 时**必须保留符号链接及 framework 重导出结构**。
- **SDK 版本读取说明**：`scripts/build_plugin.py` 的 `resolve_sdk_version()` 会依次读取 SDK 目录下的 `SDKSettings.json` 与 `SDKSettings.plist` 中的 `Version` 字段（均不可读时回退默认值 `26.2.0`，显式传入 `--sdk-version` 优先）。实测中部分 Theos SDK 检出目录名虽标为 `iPhoneOS16.5.sdk`，但其 `SDKSettings.json` / `SDKSettings.plist` 及最终编译出的 Mach-O 实际记录 SDK 版本均为 `16.4`（以 `SDKSettings` 为准）。

```bash
export BPP_IOS_SDK="/path/to/iPhoneOS.sdk"
test -f "$BPP_IOS_SDK/System/Library/Frameworks/UIKit.framework/Headers/UIKit.h"
```

#### 3. 提取并校验复用面板（Release `BPPCatalog.bundle`）

当本地仓库面板源码与目标 Release 一致时，可直接下载对应版本的插件 ZIP，校验 SHA-256 后仅提取 `BPPCatalog.bundle/`，并调用仓库自带的 `scripts/panel_manifest.py` 与 `scripts/build_plugin.py` 完成校验：

```bash
bpp_inputs="${bpp_inputs:-$PWD/out/wsl-inputs}"
mkdir -p "$bpp_inputs"
curl -fsSL --retry 2 -o "$bpp_inputs/release-v0.5.2.zip" \
  https://github.com/thunderning/BazaarPlusPlus_IOS/releases/download/v0.5.2/BazaarPlusPlus-iOS-v0.5.2-plugin.zip
sha256sum "$bpp_inputs/release-v0.5.2.zip"
```

> [!TIP]
> 可将 `sha256sum` 输出与 GitHub Release API（`https://api.github.com/repos/thunderning/BazaarPlusPlus_IOS/releases/tags/v0.5.2`）中对应资产的 `digest` 字段核对，确认下载包完整无误。

随后使用内联 Python 脚本安全提取 `BPPCatalog.bundle/`，并调用 `panel_manifest.committed_source()` 与 `build_plugin.validate_panel(..., reuse=True)` 校验全部文件哈希、面板修订与上游 Core 修订（如目标目录已存在可先清理后提取）：

```bash
export BPP_PANEL="$bpp_inputs/release-panel/BPPCatalog.bundle"
rm -rf "$bpp_inputs/release-panel"
PYTHONPATH=scripts python3 -B - "$bpp_inputs/release-v0.5.2.zip" "$BPP_PANEL" <<'PY'
import shutil
import stat
import sys
from pathlib import Path
from zipfile import ZipFile

from build_plugin import validate_panel
from panel_manifest import committed_source

archive_path = Path(sys.argv[1])
panel = Path(sys.argv[2])
panel.mkdir(parents=True)

with ZipFile(archive_path) as archive:
    prefix = "BPPCatalog.bundle/"
    for entry in archive.infolist():
        if not entry.filename.startswith(prefix):
            continue
        relative = entry.filename.removeprefix(prefix).removesuffix("/")
        if not relative and entry.is_dir():
            continue
        parts = relative.split("/")
        if any(part in ("", ".", "..") or "\\" in part for part in parts):
            raise ValueError(f"Unsafe panel archive path: {entry.filename!r}")
        file_type = stat.S_IFMT(entry.external_attr >> 16)
        expected_type = stat.S_IFDIR if entry.is_dir() else stat.S_IFREG
        if file_type not in (0, expected_type):
            raise ValueError(f"Unsupported panel archive entry: {entry.filename!r}")
        target = panel.joinpath(*parts)
        if entry.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as src, target.open("xb") as dst:
                shutil.copyfileobj(src, dst)

source_revision = committed_source()
inputs, catalog, corpus = validate_panel(panel, source_revision, reuse=True)
print(
    f"Verified panel: {len(inputs['files'])} files, "
    f"panelRevision={inputs['sourceRevision'][:9]}, "
    f"coreRevision={inputs['coreRevision'][:9]}, "
    f"cards={len(catalog['cards'])}"
)
PY
```

#### 4. 构建独立插件包

前置检查要点：
- **Git 跟踪文件干净**：`panel_manifest.committed_source()` 要求仓库已跟踪文件无未提交修改（否则报错退出）。
- **面板与上游 Core 一致性**：`validate_panel(..., reuse=True)` 会核对 `panel-inputs.json` 中所有文件哈希、`src/CatalogCore/upstream-revision.txt` 记录的上游 Core 修订，以及 `PANEL_SOURCES` 路径自面板记录提交以来无源码差异。
- **链接期 ad-hoc 签名**：在 Linux / WSL2 / Windows 上使用 `ld64.lld` 时，`build_plugin.py` 会在链接命令中自动传入 `-adhoc_codesign` 生成 `LC_CODE_SIGNATURE`。

执行构建：

```bash
python3 -B scripts/build_plugin.py "$BPP_IOS_SDK" "$BPP_LLVM_BIN" "$BPP_PANEL" out/release --reuse-panel
```

#### 5. 产物校验与可选单元测试

构建完成后，`out/release/` 下会生成 `BazaarPlusPlus-iOS-v<VERSION>-plugin/`、`BazaarPlusPlus-iOS-v<VERSION>-plugin.zip` 与 `BazaarPlusPlus-iOS-v<VERSION>-plugin.build.json`。可执行以下内联校验命令，复核 ZIP 完整性、arm64 Mach-O（`verify_dylib` / `parse_macho`）、ad-hoc `CS_CodeDirectory` 逐页 SHA-256，以及外部 `.build.json` 与内部 `plugin.json` / `BPPCatalog.bundle/build.json` 的一致性：

```bash
PYTHONPATH=scripts python3 -B - out/release/BazaarPlusPlus-iOS-v"$(tr -d '[:space:]' < VERSION)"-plugin.build.json <<'PY'
import hashlib
import json
import struct
import sys
from pathlib import Path
from zipfile import ZipFile

import macho_inject
from panel_manifest import digest

build_json_path = Path(sys.argv[1])
build_record = json.loads(build_json_path.read_text(encoding="utf-8"))
zip_path = Path(build_record["zipPath"])
plugin_dir = Path(build_record["pluginDir"])
dylib_path = plugin_dir / build_record["dylib"]

assert zip_path.stat().st_size == build_record["zipBytes"]
assert digest(zip_path) == build_record["zipSha256"]
assert dylib_path.stat().st_size == build_record["dylibBytes"]
assert digest(dylib_path) == build_record["dylibSha256"]

with ZipFile(zip_path) as archive:
    bad = archive.testzip()
    if bad is not None:
        raise ValueError(f"Corrupt ZIP entry: {bad}")
    names = archive.namelist()
    plugin_json = json.loads(archive.read("plugin.json").decode("utf-8"))
    bundle_build = json.loads(archive.read("BPPCatalog.bundle/build.json").decode("utf-8"))

for key in ("name", "version", "build", "minIOS", "sdkVersion", "dylibInstallName",
            "dylibBytes", "dylibSha256", "bundleFileCount", "sourceRevision", "coreRevision"):
    assert build_record[key] == plugin_json[key], f"Mismatch on {key}"
assert build_record["bundleManifest"] == bundle_build

binary = dylib_path.read_bytes()
info = macho_inject.verify_dylib(
    binary,
    expected_install_name=build_record["dylibInstallName"],
    expected_marker=build_record["build"],
)
sig_meta = info["code_signature"]
sig = binary[sig_meta["dataoff"]:sig_meta["dataoff"] + sig_meta["datasize"]]
magic, _total_len, count = struct.unpack_from(">3I", sig, 0)
assert magic == macho_inject.CSMAGIC_EMBEDDED_SIGNATURE and count >= 1
cd_off = next(
    off for slot_type, off in (struct.unpack_from(">2I", sig, 12 + i * 8) for i in range(count))
    if slot_type == macho_inject.CSSLOT_CODEDIRECTORY
)
cd_magic, _cd_len, version, flags, hash_off, _ident_off, _n_special, n_code, code_limit, \
    hash_size, hash_type, _platform, page_shift, _spare2 = struct.unpack_from(">9I4BI", sig, cd_off)
assert cd_magic == macho_inject.CSMAGIC_CODEDIRECTORY and version >= 0x20400
assert (flags & macho_inject.CS_ADHOC) != 0
assert hash_size == 32 and hash_type == macho_inject.CS_HASH_TYPE_SHA256
assert code_limit == sig_meta["dataoff"]
page_size = 1 << page_shift
for page in range(n_code):
    start = page * page_size
    end = min(start + page_size, code_limit)
    expected = hashlib.sha256(binary[start:end]).digest()
    actual = sig[cd_off + hash_off + page * 32:cd_off + hash_off + (page + 1) * 32]
    assert actual == expected, f"CodeDirectory page {page} SHA-256 mismatch"

print(
    f"Verified ZIP ({len(names)} entries, {build_record['zipBytes']} bytes), "
    f"arm64 MH_DYLIB (platform={info['build_version'][0]}, min={info['build_version'][1]}, "
    f"sdk={info['build_version'][2]}), ad-hoc signature ({n_code} pages), "
    f"marker={build_record['build']}"
)
PY
```

可选运行单元测试（设置 `BPP_IOS_SDK` 与 `BPP_LLVM_BIN` 后，`tests/test_macho_inject.py` 会启用实际 arm64 最小动态库编译与签名验证）：

```bash
# Python Mach-O 注入、面板清单与 GUI 注入测试
python3 -B -m unittest discover -s tests -p "test_*.py" -v

# Node 图鉴数据投影测试（需 Node.js 20+）
node --test tests/catalog-data.test.mjs

# 原生 C11 缓存与调度核心测试（需本机 clang）
"$BPP_LLVM_BIN/clang" -std=c11 -Wall -Wextra -Werror -O2 \
  tests/native/test_runtime_and_frame.c src/ios/UnityRuntimeCache.c \
  src/ios/GameFrameSchedule.c -o out/test_native
./out/test_native
```

---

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

---

### GitHub Actions

[`iOS package CI`](../.github/workflows/ci-build-plugin.yml) 在发往 `main` 的 PR、推送到 `main` 和手动运行时启动。Ubuntu 作业独立打包桌面工具，并上传为 `BazaarPlusPlus-iOS-injector`。macOS 作业用 Xcode 的 iPhoneOS SDK 运行 Python 全量测试（含最小 dylib 验证）、Node 图鉴测试、原生 C11 测试，并构建和验证完整 dylib。

工作流默认获取本仓库最新正式 Release，手动运行时可用 `release_tag` 选择其他正式 Release。它要求该 Release 有唯一匹配的插件 ZIP，只提取其中的 `BPPCatalog.bundle`。面板输入和源码匹配时，完整插件 ZIP 可在对应运行的 **Artifacts** 区域下载（`BazaarPlusPlus-iOS-plugin`）。确认面板源码变化时，日志会列出改动路径并跳过 ZIP，测试和 dylib 构建仍会执行。下载、解压、校验和构建错误会使工作流失败。

### 发布 GitHub Release

更新 `VERSION` 和用户文档，将提交推送到 `main`，等待该提交对应的 **iOS package CI** 运行通过。然后从 `main` 手动运行 [Publish iOS release](../.github/workflows/publish-release.yml)，填入该次 CI 的运行 ID 和 Markdown 发布说明。发布作业会核对 CI 提交与版本，将两个 ZIP 附到同一个 Release，并从构建提交创建对应标签。发布说明列出两个包的用途和桌面注入时需同时下载的文件。

面板源码变更导致 CI 跳过插件 ZIP 时，须先为该提交重建面板和插件包，并通过 GitHub 手动创建对应 Release、上传两个 ZIP。

---

### WSL2 实测结果与未覆盖边界

- **WSL2 实测汇总**：在 Ubuntu 26.04.1 LTS（WSL2 x86_64，工作区位于 ext4）使用 Clang 21.1.8 / LLD 21.1.8 与 Theos `iPhoneOS.sdk`（`SDKSettings` 版本 `16.4`），基于提交 `1836b0da54e34bc685d0f063584d1dadadddd16c`（`v0.5.2`）复用官方 Release `BPPCatalog.bundle` 完成构建与校验：
  - 生成完整插件 ZIP（2,006 个条目，无 SDK/头文件/存根/游戏 IPA 残留）；
  - 产出 arm64 `MH_DYLIB`（安装名 `@rpath/BazaarPlusPlus.dylib`，最低 iOS `15.0.0`，全系统库依赖，链接器 `-adhoc_codesign` 逐页 SHA-256 签名与构建标记均通过 `verify_dylib` 及逐页校验）；
  - 外部 `.build.json` 与 ZIP 内 `plugin.json`、`BPPCatalog.bundle/build.json` 的公共字段及文件哈希一致；
  - Python 单元测试 16 项中 15 项通过（仅跳过因工作区缺少原版 IPA 的测试），Node 图鉴测试 9 项通过，原生 C11 测试通过。
- **未覆盖边界**：真实游戏 IPA 注入、iOS 真机安装与运行、以及独立原生 Linux 主机的完整构建均**未实测**。

---

v0.7.0 的迁移清单、面板输入复用、全量测试以及真机回滚步骤见 [v0.7.0 本地构建与交接](archive/v0.7.0本地构建与交接.md)。

## 构建输入与工具链要求

| 项目 | 说明与用途 |
|---|---|
| 基准游戏 IPA | 干净脱壳版《The Bazaar》IPA（例如 `1.0.10 / 13334`）。仅用于提取基准卡图/构建 `BPPCatalog.bundle` 与测试注入，不随插件包分发。 |
| 本机工具链 | 仅复用面板构建插件时，需 Python 3.11+、iPhoneOS SDK 及 LLVM（`clang` / `ld64.lld`）或 Xcode（`clang` / `ld` / `codesign`）。从源重建面板或导出卡图时，另需 PowerShell、Node.js 20+、.NET 10 SDK 与 `UnityPy==1.25.4`。 |
| 上游与游戏数据 | 仅从源重建面板时需要：本机游戏缓存 `GameData.db` 与 `translations/zh-CN.bytes`，以及带 `.git` 的上游 `BazaarPlusPlus` 仓库检出（须匹配 `src/CatalogCore/upstream-revision.txt` 记录的提交哈希）。 |
| 用户侧注入工具 | `scripts/inject_ipa_gui.py`、`scripts/inject_ipa.py` 与 `scripts/macho_inject.py`（纯 Python 标准库），在用户电脑上无需 Xcode / LLVM / SDK 即可通过图形界面或命令行将独立插件包注入任意干净脱壳《The Bazaar》IPA。 |

## 构建和校验顺序

1. **确定构建输入。** 核对 `VERSION`、已提交 Git 修订、`src/CatalogCore/upstream-revision.txt`、游戏数据缓存与十胜语料。`scripts/panel_manifest.py` 强制要求工作区已跟踪文件无未提交修改。
2. **运行自动化测试。**
   - 原生 C 核测试：`clang -std=c11 -Wall -Wextra -Werror -O2 tests/native/test_runtime_and_frame.c src/ios/UnityRuntimeCache.c src/ios/GameFrameSchedule.c`
   - Node 图鉴投影测试：`node --test tests/catalog-data.test.mjs`
   - Python Mach-O 注入测试：`python -B -m unittest discover -s tests -p "test_*.py" -v`。设置 `BPP_IOS_SDK` 和 `BPP_LLVM_BIN` 可指定测试使用的 SDK 和 LLVM，启用 arm64 动态库编译验证。
3. **准备面板与共享 Core（`scripts/prepare_panel.ps1`）。** 生成 `BPPCatalog` 面板目录、`catalog.json`、回退卡图、`_framework/*.wasm` 与 `panel-inputs.json` 校验清单（若复用同版本 Release 面板，可跳过此步）。
4. **构建独立插件包（`scripts/build_plugin.py`）。**
   - 将 `src/ios/` 全部 C / Objective-C 模块编译链接为 arm64 动态库 `BazaarPlusPlus.dylib`（`-dylib -install_name @rpath/BazaarPlusPlus.dylib`），并进行 ad-hoc 签名；
   - 通过 `macho_inject.verify_dylib()` 校验 Mach-O 类型、安装名、签名加载命令、零非系统库依赖与构建标记；
   - 组装 `BazaarPlusPlus-iOS-v<VERSION>-plugin/`、`BazaarPlusPlus-iOS-v<VERSION>-plugin.zip` 与 `.build.json`。
5. **打包桌面注入工具（`scripts/build_injector.py`）。** 此步可独立执行，输出版本相同的 `BazaarPlusPlus-iOS-v<VERSION>-injector.zip`。
6. **注入与 IPA 校验（`scripts/inject_ipa.py` 或兼容包装 `scripts/package_ipa.py`）。**
   - 校验目标 IPA 的 `CFBundleIdentifier` 与 `UnityFramework.framework`，确认主程序未加密（`cryptid == 0`）且未重复注入；
   - 向原主程序写入 `LC_LOAD_DYLIB`（`@rpath/BazaarPlusPlus.dylib`）并按 Apple Mach-O 规范重写 SHA-256 ad-hoc 代码签名，将 `BazaarPlusPlus.dylib` 放入 `Frameworks/`、`BPPCatalog.bundle/` 放入 `.app/` 根目录；
   - 校验输出 IPA 的 ZIP 完整性、所有未修改原始条目的 CRC 与大小不变、主程序加载命令与代码签名有效，以及新增文件的逐项 SHA-256，最后写出 `.build.json`。
7. **真机安装与验收。** 将独立插件包放入 LiveContainer Tweaks 目录，或将注入后的 IPA 侧载到配对 iPhone 上启动验证，核对构建标记、原生提示/预览、图鉴、十胜推荐与战斗状态栏表现，并将新接口结论录入 [接口文档](接口文档.md)。

## 构建命令速查（从源重建面板 + 打包 + 注入）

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

# 3. 单独打包桌面注入工具
python -B scripts/build_injector.py out/release
if ($LASTEXITCODE -ne 0) { throw '注入工具包构建失败' }

# 4. 将插件包注入干净脱壳 IPA（可选，验证注入产物）
$ver = (Get-Content VERSION -Raw).Trim()
python -B scripts/inject_ipa.py $ipa "out/release/BazaarPlusPlus-iOS-v$ver-plugin.zip" "out/release/TheBazaar-BPP-v$ver.ipa"
if ($LASTEXITCODE -ne 0) { throw 'IPA 注入失败' }
```

## Windows 主开发 + WSL 轻量化协作与游戏版本静态图鉴更新

### 1. Windows 与 WSL 职责边界（防止虚拟盘膨胀）

| 环节 | 推荐运行环境 | 产物 / 缓存位置 |
|---|---|---|
| 日常编码、Git / worktree、`gh` PR 与 CI | **Windows 原生** | 仓库目录及独立 worktree |
| Python 单测、Node 单测、浏览器回归、`export_catalog.py` 导出新版图鉴 | **Windows 原生** | 仓库 `out/`（已 `.gitignore`，不占系统盘） |
| 静态图鉴基线（`catalog.json`、`art/`、`_framework/`） | **Windows 原生** | `out/panel-baseline/` |
| iOS `BazaarPlusPlus.dylib` 本地交叉编译、Clang/GNUstep 原生单测、按需 USB 工具 | **WSL（最小保留）** | 仅保留 `apple-toolchain`、`iPhoneOS SDK`、`bpp-usb-venv` 与 `~/.config/bpp-deploy` |

- **禁止向 WSL 克隆多份完整 Git 仓库或按提交累加测试构建目录**：WSL2 `ext4.vhdx` 默认只增不减，反复克隆大仓库和滞留构建包会迅速撑爆系统盘。
- 若使用 WSL2，建议将数据盘作为存放位置并开启稀疏自动回收（需要 WSL 2.x/3.x）：

```powershell
wsl --shutdown
wsl --manage <DistroName> --move D:\WSL\<DistroName>
wsl --manage <DistroName> --set-sparse true
```

### 2. 游戏版本更新时仅刷新静态图鉴与卡图（复用现有 `_framework` WASM）

当游戏本体小版本更新新增卡牌（例如 `1.0.14 / 13629`），而 `src/CatalogCore/upstream-revision.txt` 锁定的上游 Core 无需同步升级时，可在 **Windows 原生环境** 仅更新 `catalog.json` 与 `art/` 并复用现有 `_framework/`（通过 `panel_manifest.py` 与 `build_plugin.py` 全部校验，无需重编 .NET WASM）：

1. **在 `out/` 下建隔离 Python 虚拟环境**（不污染全局 Python，也不占 C 盘）：
   ```powershell
   $env:PIP_CACHE_DIR = "$PWD\out\.pip-cache"
   $env:TMP = "$PWD\out\.tmp"; $env:TEMP = "$PWD\out\.tmp"
   New-Item -ItemType Directory -Force -Path $env:TMP | Out-Null
   python -m venv out\.venv-catalog
   out\.venv-catalog\Scripts\python.exe -m pip install --no-cache-dir "UnityPy==1.25.4" Pillow
   ```
2. **浅拉上游仓库按钮资源**（`export_catalog.py` 仅调用 `git -C <upstream> show HEAD:...` 读取少量静态按钮 PNG，无需检出完整代码）：
   ```powershell
   $rev = (Get-Content src\CatalogCore\upstream-revision.txt -Raw).Trim()
   git clone --filter=blob:none --no-checkout https://github.com/BazaarPlusPlus/BazaarPlusPlus.git out\upstream-bpp
   git -C out\upstream-bpp fetch --depth=1 origin $rev
   git -C out\upstream-bpp update-ref HEAD FETCH_HEAD
   ```
3. **导出新版 `catalog.json` 与 `art/` 并核验零缺失**：
   ```powershell
   out\.venv-catalog\Scripts\python.exe scripts\export_catalog.py `
     "<脱壳新版IPA>" "out\device-<ver>\cache" "out\panel-export-<ver>" "out\upstream-bpp"
   python -c "import json,pathlib; r=pathlib.Path('out/panel-export-<ver>'); d=json.loads((r/'catalog.json').read_text(encoding='utf-8')); m=[c['art'] for c in d['cards'] if c.get('art') and not (r/c['art']).is_file()]; print('cards=',len(d['cards']),'missing_art=',len(m))"
   ```
4. **合并进 `out/panel-baseline/` 并打包发布 `--full`**：
   - 将导出目录中的 `catalog.json` 和整份 `art/`（先删旧 `art/` 避免残留）覆盖进 `out/panel-baseline/`（保留 `_framework/` 和十胜语料），再将当前提交的 `src/panel/` 同步覆盖过去；
   - 依次运行 `python3 -B scripts/panel_manifest.py <panel> <core_rev>`、`python3 -B scripts/build_plugin.py <sdk> <llvm> <panel> <out_release>`，最后按上文通道 B 用 **`--full`** 发布并回读远端 `latest.json`；
   - 真机验收通过后，再将验收版的 `catalog.json`/`art/` 保留为新的 `out/panel-baseline/`，并将 `BPPCatalog.bundle/panel-inputs.json` 同步到 `~/.config/bpp-deploy/installed/panel-inputs.json`。
