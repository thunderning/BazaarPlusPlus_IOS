#include "VersionCheckMath.h"
#include <assert.h>
#include <string.h>

int main(void) {
    uint32_t parts[4];
    assert(BPPVersionParse("1.02", parts));
    assert(parts[0] == 1 && parts[1] == 2 && !parts[2] && !parts[3]);
    assert(BPPVersionParse("0.0.14.4294967295", parts));
    assert(parts[2] == 14 && parts[3] == UINT32_MAX);
    const char *invalid[] = {NULL, "", ".", "1", ".1.2", "1..3", "1.2.", "1.2.3.4.5", "1.2beta",
        "1.-2", "+1.2", " 1.2", "1.2\n", "1.4294967296", "1.00000000000", "1.2.3.4."};
    for (size_t i = 0; i < sizeof(invalid)/sizeof(*invalid); ++i) {
        assert(!BPPVersionParse(invalid[i], NULL));
        assert(!BPPVersionParseTag(invalid[i]));
    }
    assert(!BPPVersionParse("v0.9.1", NULL));
    assert(!strcmp(BPPVersionParseTag("v0.9.1"), "0.9.1"));
    assert(!strcmp(BPPVersionParseTag("V1.2.3.4"), "1.2.3.4"));
    assert(!strcmp(BPPVersionParseTag("0.9"), "0.9"));
    const char *badTags[] = {"v", "V", "vv1.0", "Vv1.0", "v 1.0", "v1.0-rc1", "v1.0+1",
        "v1.0\n", "v1.00000000000", "v4294967296.0", "v1.2.3.4.5"};
    for (size_t i = 0; i < sizeof(badTags)/sizeof(*badTags); ++i) assert(!BPPVersionParseTag(badTags[i]));
    assert(BPPVersionEvaluatePlugin(NULL, "0.9") == BPPPluginAdviceUnknown);
    assert(BPPVersionEvaluatePlugin("0.9", "0.9.x") == BPPPluginAdviceUnknown);
    assert(BPPVersionEvaluatePlugin("0.9.1", "0.9.1.0") == BPPPluginAdviceUpToDate);
    assert(BPPVersionEvaluatePlugin("1.0", "0.9.9") == BPPPluginAdviceUpToDate);
    assert(BPPVersionEvaluatePlugin("0.9.9", BPPVersionParseTag("v0.9.10")) == BPPPluginAdviceUpdateAvailable);
    assert(!strcmp(BPPPluginAdviceLabel(BPPPluginAdviceUnknown), "unknown"));
    assert(!strcmp(BPPPluginAdviceLabel(BPPPluginAdviceUpToDate), "up-to-date"));
    assert(!strcmp(BPPPluginAdviceLabel(BPPPluginAdviceUpdateAvailable), "update-available"));
    const char *limit = BPP_SUPPORTED_MAX_GAME_VERSION;
    assert(!strcmp(limit, "1.0.15"));
    assert(!BPPVersionExceedsSupportLimit(NULL));
    assert(!BPPVersionExceedsSupportLimit("1.0.15.0"));
    assert(BPPVersionExceedsSupportLimit("1.0.16"));
    assert(BPPVersionEvaluate("1.0.16", "1.0.16", limit) == BPPVersionAdviceUpToDate);
    assert(BPPVersionEvaluate(NULL, "1.0", limit) == BPPVersionAdviceUnknown);
    assert(BPPVersionEvaluate("1.0", "1.", limit) == BPPVersionAdviceUnknown);
    assert(BPPVersionEvaluate("1.0", "2.0", "") == BPPVersionAdviceUnknown);
    assert(BPPVersionEvaluate("1.0.15", "1.0.15.0", limit) == BPPVersionAdviceUpToDate);
    assert(BPPVersionEvaluate("2.0", "1.9", limit) == BPPVersionAdviceUpToDate);
    assert(BPPVersionEvaluate("1.0.9", "1.0.10", limit) == BPPVersionAdviceUpdateReady);
    assert(BPPVersionEvaluate("1.0.14", "1.0.15", limit) == BPPVersionAdviceUpdateReady);
    assert(BPPVersionEvaluate("1.0.14", "1.0.15.1", limit) == BPPVersionAdviceWaitPlugin);
    assert(BPPVersionEvaluate("1.0", "1.1", limit) == BPPVersionAdviceWaitPlugin);
    const char *labels[] = {"unknown", "up-to-date", "update-ready", "wait-plugin"};
    for (int i = 0; i < 4; ++i) assert(!strcmp(BPPVersionAdviceLabel(i), labels[i]));
    assert(BPPVersionShouldFetch(1, 0, 0));
    assert(!BPPVersionShouldFetch(86499, 100, 0));
    assert(BPPVersionShouldFetch(86500, 100, 0));
    assert(!BPPVersionShouldFetch(86500, 100, 82901));
    assert(BPPVersionShouldFetch(86500, 100, 82900));
    assert(BPPVersionShouldFetch(100, 200, 300));
    assert(!BPPVersionShouldNotify(BPPVersionAdviceUnknown, "1.1", NULL));
    assert(!BPPVersionShouldNotify(BPPVersionAdviceUpToDate, "1.1", NULL));
    for (int i = BPPVersionAdviceUpdateReady; i <= BPPVersionAdviceWaitPlugin; ++i) {
        assert(BPPVersionShouldNotify(i, "1.1", NULL));
        assert(BPPVersionShouldNotify(i, "1.1", "1.0"));
        assert(!BPPVersionShouldNotify(i, "1.1", "1.1"));
        assert(!BPPVersionShouldNotify(i, "1.1", "1.1.0"));
        assert(!BPPVersionShouldNotify(i, "bad", NULL));
    }
    return 0;
}
