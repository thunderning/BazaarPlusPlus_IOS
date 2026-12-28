#include "VersionCheckMath.h"
#include <math.h>
#include <string.h>

bool BPPVersionParse(const char *text, uint32_t parts[4]) {
    if (!text) return false;
    uint32_t values[4] = {0};
    for (unsigned i = 0; i < 4; ++i) {
        unsigned digits = 0;
        while (*text >= '0' && *text <= '9') {
            unsigned digit = *text++ - '0';
            if (++digits > 10 || values[i] > (UINT32_MAX - digit) / 10) return false;
            values[i] = values[i] * 10 + digit;
        }
        if (!digits) return false;
        if (!*text) {
            if (!i) return false;
            if (parts) memcpy(parts, values, sizeof(values));
            return true;
        }
        if (*text++ != '.') return false;
    }
    return false;
}

const char *BPPVersionParseTag(const char *tag) {
    if (tag && (*tag == 'v' || *tag == 'V')) ++tag;
    return BPPVersionParse(tag, NULL) ? tag : NULL;
}

static int Compare(const uint32_t a[4], const uint32_t b[4]) {
    for (unsigned i = 0; i < 4; ++i)
        if (a[i] != b[i]) return a[i] > b[i] ? 1 : -1;
    return 0;
}

BPPPluginAdvice BPPVersionEvaluatePlugin(const char *current, const char *latest) {
    uint32_t installed[4], available[4];
    if (!BPPVersionParse(current, installed) || !BPPVersionParse(latest, available))
        return BPPPluginAdviceUnknown;
    return Compare(available, installed) > 0 ? BPPPluginAdviceUpdateAvailable : BPPPluginAdviceUpToDate;
}

const char *BPPPluginAdviceLabel(BPPPluginAdvice advice) {
    switch (advice) {
        case BPPPluginAdviceUpToDate: return "up-to-date";
        case BPPPluginAdviceUpdateAvailable: return "update-available";
        default: return "unknown";
    }
}

bool BPPVersionExceedsSupportLimit(const char *game) {
    uint32_t version[4], limit[4];
    return BPPVersionParse(game, version) && BPPVersionParse(BPP_SUPPORTED_MAX_GAME_VERSION, limit) &&
        Compare(version, limit) > 0;
}

BPPVersionAdvice BPPVersionEvaluate(const char *local, const char *store, const char *supportedMax) {
    uint32_t device[4], available[4], limit[4];
    if (!BPPVersionParse(local, device) || !BPPVersionParse(store, available) ||
        !BPPVersionParse(supportedMax, limit)) return BPPVersionAdviceUnknown;
    if (Compare(available, device) <= 0) return BPPVersionAdviceUpToDate;
    return Compare(available, limit) <= 0 ? BPPVersionAdviceUpdateReady : BPPVersionAdviceWaitPlugin;
}

const char *BPPVersionAdviceLabel(BPPVersionAdvice advice) {
    switch (advice) {
        case BPPVersionAdviceUpToDate: return "up-to-date";
        case BPPVersionAdviceUpdateReady: return "update-ready";
        case BPPVersionAdviceWaitPlugin: return "wait-plugin";
        default: return "unknown";
    }
}

bool BPPVersionShouldFetch(double now, double lastSuccess, double lastFailure) {
    return isfinite(now) && now > 0 &&
        (lastSuccess <= 0 || now < lastSuccess || now - lastSuccess >= BPP_VERSION_CACHE_SECONDS) &&
        (lastFailure <= 0 || now < lastFailure || now - lastFailure >= BPP_VERSION_BACKOFF_SECONDS);
}

bool BPPVersionShouldNotify(BPPVersionAdvice advice, const char *storeVersion, const char *lastNotifiedVersion) {
    if (advice != BPPVersionAdviceUpdateReady && advice != BPPVersionAdviceWaitPlugin) return false;
    uint32_t store[4], previous[4];
    return BPPVersionParse(storeVersion, store) &&
        (!BPPVersionParse(lastNotifiedVersion, previous) || Compare(store, previous) != 0);
}
