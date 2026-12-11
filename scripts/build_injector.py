"""Package the desktop IPA injector without the iOS plugin payload."""

import argparse
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

from build_plugin import ROOT, read_plugin_version

INJECTOR_SCRIPTS = ("inject_ipa.py", "inject_ipa_gui.py", "macho_inject.py")

WINDOWS_BAT = r"""@echo off
setlocal
where pythonw >nul 2>nul
if %errorlevel%==0 (
    if "%~1"=="" (
        start "" pythonw -B "%~dp0inject_ipa_gui.py"
    ) else (
        start "" pythonw -B "%~dp0inject_ipa_gui.py" "%~1"
    )
    exit /b 0
)
where python >nul 2>nul
if %errorlevel%==0 (
    if "%~1"=="" (
        python -B "%~dp0inject_ipa_gui.py"
    ) else (
        python -B "%~dp0inject_ipa_gui.py" "%~1"
    )
    if errorlevel 1 pause
    exit /b %errorlevel%
)
chcp 65001 >nul
echo 未检测到 Python 3。请先安装 Python 3.11+ 后再双击运行 BPP-Injector.bat。
pause
exit /b 1
"""

README = """# BazaarPlusPlus iOS 桌面注入工具 v{version}

从同一 GitHub Release 下载 `BazaarPlusPlus-iOS-v{version}-plugin.zip`，并准备干净脱壳版《The Bazaar》IPA。工具需要 Python 3.11+，图形界面另需 Tkinter。

1. 解压工具包。Windows 上双击 `BPP-Injector.bat`，也可把原版 IPA 拖到该批处理文件上。macOS 或 Linux 上运行 `python3 -B inject_ipa_gui.py`。
2. 在图形界面选择原版 IPA 和插件 ZIP。也可以选择已解压的插件目录。
3. 点击「开始注入」，完成后用侧载工具签名安装输出的 IPA。

也可在工具目录执行命令行注入，替换示例中的 IPA 与插件 ZIP 路径。

```bash
python3 -B inject_ipa.py TheBazaar.ipa BazaarPlusPlus-iOS-v{version}-plugin.zip
```

默认在原版 IPA 所在目录生成 `<原文件名>-BPP-v{version}.ipa`。可在命令末尾追加输出路径。
"""


def build_injector(output_dir):
    version = read_plugin_version()
    output_dir = output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    zip_path = output_dir / f"BazaarPlusPlus-iOS-v{version}-injector.zip"

    with tempfile.TemporaryDirectory(dir=output_dir) as temporary:
        staged_zip = Path(temporary) / zip_path.name
        with ZipFile(staged_zip, "w", ZIP_DEFLATED, compresslevel=6) as archive:
            for filename in INJECTOR_SCRIPTS:
                archive.write(ROOT / "scripts" / filename, filename)
            archive.write(ROOT / "LICENSE", "LICENSE")
            archive.writestr("BPP-Injector.bat", WINDOWS_BAT.replace("\n", "\r\n"))
            archive.writestr("README.md", README.format(version=version))
        with ZipFile(staged_zip) as archive:
            bad_entry = archive.testzip()
            if bad_entry:
                raise ValueError(f"Injector ZIP integrity check failed: {bad_entry}")
        staged_zip.replace(zip_path)

    return zip_path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output_dir", type=Path)
    args = parser.parse_args()
    try:
        print(build_injector(args.output_dir))
    except (OSError, ValueError) as error:
        parser.exit(1, f"Injector build failed: {error}\n")


if __name__ == "__main__":
    main()
