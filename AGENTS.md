# Repository Guidelines

### Domain Docs

Read [GLOSSARY.md](GLOSSARY.md) and the architecture decision records in [docs/adr/](docs/adr/) before modifying core modules.

### iOS Interop & Device Notes

Read [接口文档](docs/接口文档.md) before modifying IL2CPP hooks or game data adapters. It documents Android adapter counterparts and verified iOS interfaces.

### iOS Packaging

Read [iOS 打包流程](docs/iOS打包流程.md) before building or distributing `BazaarPlusPlus.dylib` and `BPPCatalog.bundle`.

### Remote OTA & Windows/WSL Workflow

- **Remote OTA test pushes always use `--full`**: When publishing Channel B test builds via `scripts/publish_ota.py`, always pass `--full` so remote `latest.json` uses `"mode": "full"` (full `BazaarPlusPlus-iOS-v<VERSION>-plugin.zip`), rather than patch mode. After publishing, read back remote `latest.json` via `gh api` to verify `mode`, `assetName`, `assetSha256`, and `build`. Never read, print, or commit `~/.config/bpp-deploy/bark.env`, and only update `~/.config/bpp-deploy/installed/panel-inputs.json` after real-device acceptance.
- **Windows-first development, minimal WSL footprint**: Keep coding, Git/worktrees, Python/Node/browser tests, `scripts/export_catalog.py` catalog/art exports, and panel baselines under Windows (gitignored `out/`). Use WSL only for iOS `BazaarPlusPlus.dylib` cross-compilation (`apple-toolchain` + `iPhoneOS SDK`), local Clang/GNUstep native tests, and optional USB tools (`bpp-usb-venv`). Do not clone full copies of this repo into WSL or accumulate multiple test build caches inside WSL; write outputs directly to Windows `out/` or a single overwritten temp directory.
- **Real-device diagnostics**: Before iterating on device-only UI or state regressions, enable **诊断调试日志** in plugin settings and inspect `BPPDebug.log` (redacted flags/enums only) instead of shipping blind builds.
