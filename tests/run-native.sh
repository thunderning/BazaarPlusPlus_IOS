#!/usr/bin/env bash
# Run Linux GNUstep fixtures by default, or the macOS CI suite with Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$(mktemp -d)"
trap 'rm -rf "$output"' EXIT

if [[ $# == 1 && $1 == --macos-ci ]]; then
    macos=true
    cc=(xcrun --sdk macosx clang)
    includes=(-D_DARWIN_C_SOURCE)
    objc=(-fobjc-arc)
    foundation=(-framework Foundation)
    links=(-O2)
    screenshot=(-fblocks -framework ImageIO -framework CoreGraphics)
    uploader=(-DBPP_UPLOAD_TEST -fblocks)
elif [[ $# == 0 ]]; then
    macos=false
    read -r -a cc <<< "${CC:-clang}"
    read -r -a includes <<< "${CPPFLAGS:-}"
    read -r -a links <<< "${LDFLAGS:-}"
    read -r -a objc <<< "${BPP_OBJC_FLAGS:-$(gnustep-config --objc-flags)}"
    read -r -a foundation <<< "${BPP_OBJC_LIBS:-$(gnustep-config --base-libs)}"

    # Clang may not discover GCC's Objective-C runtime headers on Ubuntu.
    if command -v gcc >/dev/null; then includes+=("-I$(gcc -print-file-name=include)"); fi

    # GNUstep 1.28 returns id for +stringWithFormat:, so Clang cannot type
    # chained .UTF8String access. Adapt only the test compiler's header view.
    for flag in "${objc[@]}"; do
        header="${flag#-I}/Foundation/NSString.h"
        [[ $flag == -I* && -f $header ]] || continue
        if grep -Eq '^\+ *\(id\) *stringWithFormat:' "$header"; then
            mkdir -p "$output/Foundation"
            sed -E '/^\+ *\(id\) *stringWithFormat:/s/\(id\)/(instancetype)/' \
                "$header" > "$output/Foundation/NSString.h"
            objc=(-I"$output" "${objc[@]}")
        fi
        break
    done
    objc+=(-include tests/native/replay_compat.h)
    foundation+=(-ldl -lsqlite3 -lcrypto -lm)
    # Ubuntu 22.04 predates glibc 2.36, which added arc4random_buf.
    if ! printf '#include <stdlib.h>\nint main(void) { char b; arc4random_buf(&b, 1); }\n' |
        "${cc[@]}" -x c - -o "$output/random_probe" 2>/dev/null; then
        objc+=(-include bsd/stdlib.h)
        foundation+=(-lbsd)
    fi
    screenshot=()
    # GNUstep includes objc/blocks_runtime.h, packaged as Block.h on Debian.
    mkdir -p "$output/objc"
    printf '#include <Block.h>\n' > "$output/objc/blocks_runtime.h"
    uploader=(-fblocks -I"$output" -lBlocksRuntime)
else
    echo "Usage: $0 [--macos-ci]" >&2
    exit 2
fi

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
        "tests/native/test_$name.m" "$@" \
        "${links[@]}" "${foundation[@]}" -o "$output/$name"
    "$output/$name"
    printf '%s passed\n' "$name"
}

run_c native_presentation src/ios/NativePresentation.c
run_c haptics_policy src/ios/HapticsPolicy.c
run_c network_latency src/ios/NetworkLatencyMath.c src/ios/OverlayLayoutMath.c -lm
run_c overlay_layout src/ios/OverlayLayoutMath.c -lm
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
run_c native_replay_identity src/ios/NativeReplayIdentity.c
run_c native_replay_gate src/ios/NativeReplayGate.c
if $macos; then export BPP_BUNDLE_SAMPLE="$output/native.bundle"; fi
run_objc bundle_v6 src/ios/BundleV6.m src/ios/BundleOutbox.m src/ios/BundleV6MsgPack.c -lz
if $macos; then python3 -B tests/test_bundle_v6_interop.py; fi
run_objc end_of_run_screenshot src/ios/EndOfRunScreenshot.m src/ios/BundleV6.m src/ios/BundleV6MsgPack.c -lz "${screenshot[@]}"
run_objc bundle_uploader src/ios/BundleUploader.m src/ios/BundleV6.m src/ios/BundleOutbox.m src/ios/BundleV6MsgPack.c -lz "${uploader[@]}"
if $macos; then exit 0; fi

# Apple platforms do not support process-global sqlite3_auto_extension used by history_no_json.h.
run_c history src/ios/HistoryState.c src/ios/HistoryStore.c -lsqlite3 -lm
run_c native_replay src/ios/NativeReplayStore.c -lz -lcrypto
run_objc history_archive src/ios/HistoryArchive.m src/ios/HistoryStore.c
run_objc history_services src/ios/HistoryServices.m src/ios/HistoryArchive.m src/ios/HistoryStore.c
run_objc history_values src/ios/HistoryValues.m
run_objc history_probe src/ios/HistoryProbe.m
# GNUstep 1.28 tests NSComparisonResult for exact +/-1 on equal-date
# tie breaks. Use a sign-only strcmp for this fixture (glibc returns the
# byte difference). Preserve the same lexical order and all assertions.
cat > "$output/compare.h" <<'HEADER'
#include <string.h>
static inline int BPPCompareSign(const char *a, const char *b) {
    int order = strcmp(a, b);
    return (order > 0) - (order < 0);
}
#define strcmp BPPCompareSign
HEADER
run_objc native_replay_cleanup -include "$output/compare.h" src/ios/NativeReplayCleanup.m src/ios/HistoryStore.c
run_objc native_replay_cold src/ios/NativeReplayCodec.m
run_objc native_replay_preflight src/ios/NativeReplayPreflight.m src/ios/NativeReplayGate.c
run_objc native_replay_engine -D_GNU_SOURCE src/ios/NativeReplayIdentity.c src/ios/NativeReplayGate.c
