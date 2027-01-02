#include "NativePresentation.h"
#include <math.h>

bool BPPFontAttempt(FontRetry *retry, double now, bool reset) {
    if (!retry || !isfinite(now)) return false;
    if (reset) *retry = (FontRetry){0};
    if (retry->attempts >= 7 || now < retry->next) return false;
    unsigned n = retry->attempts++;
    retry->next = now + .25 * (1u << (n > 4 ? 4 : n));
    return true;
}

bool BPPFontEligible(bool loaded, bool chineseRule, int mode, int enabled) {
    return loaded && chineseRule && mode == 1 && enabled == 0;
}

// -1 means absent or thrown. One missing getter must not mask the other.
bool BPPHudCovered(int search, int newDay) {
    return search == 1 || newDay == 1;
}

bool BPPHudRefresh(bool periodic, bool changing, bool previous) {
    return periodic || changing != previous;
}
