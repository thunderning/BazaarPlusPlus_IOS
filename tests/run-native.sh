#!/usr/bin/env bash
# Run GNUstep-based native fixtures on Linux with Clang.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$(mktemp -d)"
trap 'rm -rf "$output"' EXIT

read -r -a cc <<< "${CC:-clang}"
read -r -a includes <<< "${CPPFLAGS:-}"
read -r -a links <<< "${LDFLAGS:-}"
read -r -a objc <<< "${BPP_OBJC_FLAGS:-$(gnustep-config --objc-flags)}"
read -r -a foundation <<< "${BPP_OBJC_LIBS:-$(gnustep-config --base-libs)}"

# Clang may not discover GCC's Objective-C runtime headers on Ubuntu.
if command -v gcc >/dev/null; then includes+=("-I$(gcc -print-file-name=include)"); fi

run_c() {
    local name="$1"; shift
    "${cc[@]}" "${includes[@]}" -Isrc/ios -D_DEFAULT_SOURCE -std=c11 -Wall -Wextra -Werror \
        "tests/native/test_$name.c" "$@" "${links[@]}" -o "$output/$name"
    "$output/$name"
    printf '%s passed\n' "$name"
}

run_objc() {
    local name="$1"; shift
    "${cc[@]}" "${includes[@]}" "${objc[@]}" -Isrc/ios -fexceptions -fobjc-exceptions \
        -include tests/native/replay_compat.h "tests/native/test_$name.m" "$@" \
        "${links[@]}" "${foundation[@]}" -ldl -lsqlite3 -lcrypto -lm -o "$output/$name"
    "$output/$name"
    printf '%s passed\n' "$name"
}

run_c version_check src/ios/VersionCheckMath.c
run_objc session_health src/ios/SessionHealth.m
run_c rank_display src/ios/RankDisplayMath.c
run_c audio_bank_policy src/ios/AudioBankPolicy.c
run_objc audio_bank_supervisor -D_GNU_SOURCE src/ios/AudioBankPolicy.c src/ios/UnityRuntimeCache.c
run_c collection_filter src/ios/CollectionFilterMath.c -lm
run_objc qol src/ios/QoL.m
run_objc debug_log src/ios/DebugLog.m
BPP_DIAGNOSTIC_SAMPLE="$output/diagnostic.zip" run_objc diagnostic_export src/ios/DiagnosticExport.m -lz
python3 -B - "$output/diagnostic.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    assert archive.testzip() is None
    assert archive.read('BPPDebug.log') == b'a' * (524288 - 4) + b'tail'
    assert archive.read('BPPDebug.prev.log') == '轮转日志\n'.encode()
    assert b'historyRuns=42' in archive.read('summary.txt')
print('diagnostic_export zipfile passed')
PY
run_objc run_skill src/ios/RunSkillStore.m
run_c runtime_and_frame src/ios/UnityRuntimeCache.c src/ios/GameFrameSchedule.c
run_c power_governor src/ios/PowerGovernorMath.c
run_c tooltip_dock src/ios/TooltipDockMath.c -lm
run_c tooltip_presentation
run_c history src/ios/HistoryState.c src/ios/HistoryStore.c -lsqlite3 -lm
run_c native_replay src/ios/NativeReplayStore.c -lz -lcrypto
run_c native_replay_gate src/ios/NativeReplayGate.c
run_objc history_archive src/ios/HistoryArchive.m src/ios/HistoryStore.c
run_objc history_services src/ios/HistoryServices.m src/ios/HistoryArchive.m src/ios/HistoryStore.c
run_objc bundle_v6 src/ios/BundleV6.m src/ios/BundleOutbox.m src/ios/BundleV6MsgPack.c -lz
run_objc end_of_run_screenshot src/ios/EndOfRunScreenshot.m src/ios/BundleV6.m src/ios/BundleV6MsgPack.c -lz
# GNUstep includes objc/blocks_runtime.h, packaged as Block.h on Debian.
mkdir -p "$output/objc"
printf '#include <Block.h>\n' > "$output/objc/blocks_runtime.h"
run_objc bundle_uploader -fblocks -I"$output" src/ios/BundleUploader.m src/ios/BundleV6.m src/ios/BundleOutbox.m src/ios/BundleV6MsgPack.c -lz -lBlocksRuntime
run_objc history_values src/ios/HistoryValues.m
run_objc history_probe src/ios/HistoryProbe.m
run_objc native_replay_cleanup src/ios/NativeReplayCleanup.m src/ios/HistoryStore.c
run_objc native_replay_cold src/ios/NativeReplayCodec.m
run_objc native_replay_preflight src/ios/NativeReplayPreflight.m src/ios/NativeReplayGate.c
run_objc native_replay_engine src/ios/NativeReplayGate.c
