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

typedef enum {
    BPPPluginAdviceUnknown,
    BPPPluginAdviceUpToDate,
    BPPPluginAdviceUpdateAvailable
} BPPPluginAdvice;

// Missing trailing components compare as zero. Pass NULL to validate only.
bool BPPVersionParse(const char *text, uint32_t parts[4]);
// Returns the validated version inside tag, without an optional v/V, or NULL.
const char *BPPVersionParseTag(const char *tag);
BPPPluginAdvice BPPVersionEvaluatePlugin(const char *current, const char *latest);
const char *BPPPluginAdviceLabel(BPPPluginAdvice advice);
bool BPPVersionExceedsSupportLimit(const char *game);
BPPVersionAdvice BPPVersionEvaluate(const char *local, const char *store, const char *supportedMax);
const char *BPPVersionAdviceLabel(BPPVersionAdvice advice);
bool BPPVersionShouldFetch(double now, double lastSuccess, double lastFailure);
bool BPPVersionShouldNotify(BPPVersionAdvice advice, const char *storeVersion, const char *lastNotifiedVersion);
