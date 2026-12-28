#pragma once
#include <stdbool.h>
#include <stdint.h>

#define BPP_SUPPORTED_MAX_GAME_VERSION "1.0.15"
#define BPP_VERSION_CACHE_SECONDS 86400
#define BPP_VERSION_BACKOFF_SECONDS 3600

typedef enum {
    BPPVersionAdviceUnknown,
    BPPVersionAdviceUpToDate,
    BPPVersionAdviceUpdateReady,
    BPPVersionAdviceWaitPlugin
} BPPVersionAdvice;

// Missing trailing components compare as zero. Pass NULL to validate only.
bool BPPVersionParse(const char *text, uint32_t parts[4]);
BPPVersionAdvice BPPVersionEvaluate(const char *local, const char *store, const char *supportedMax);
const char *BPPVersionAdviceLabel(BPPVersionAdvice advice);
bool BPPVersionShouldFetch(double now, double lastSuccess, double lastFailure);
bool BPPVersionShouldNotify(BPPVersionAdvice advice, const char *storeVersion, const char *lastNotifiedVersion);
