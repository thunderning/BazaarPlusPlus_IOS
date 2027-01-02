#include "NativePresentation.h"
#include <assert.h>
#include <math.h>

int main(void) {
    assert(!BPPHudCovered(-1, -1) && !BPPHudCovered(0, -1));
    assert(BPPHudCovered(-1, 1) && BPPHudCovered(1, -1));
    bool previous = false;
    int states[][2] = {{1,0},{1,1},{0,1},{-1,0}};
    for (int i = 0; i < 4; i++) {
        bool hide = BPPHudCovered(states[i][0], states[i][1]);
        assert(BPPHudRefresh(false, hide, previous) == (i == 0 || i == 3));
        assert(BPPHudRefresh(true, hide, previous));
        previous = hide;
    }
    assert(!previous);
    FontRetry r = {0};
    assert(!BPPFontAttempt(&r, NAN, true));
    for (int i = 0; i < 7; i++) {
        assert(BPPFontAttempt(&r, r.next, false));
        assert(!BPPFontAttempt(&r, r.next - .001, false));
    }
    assert(!BPPFontAttempt(&r, 100, false));
    assert(BPPFontAttempt(&r, 100, true) && r.next == 100.25);
    for (int mode = -1; mode <= 2; mode++)
        for (int enabled = -1; enabled <= 1; enabled++)
            assert(BPPFontEligible(true,true,mode,enabled) == (mode == 1 && enabled == 0));
    assert(!BPPFontEligible(false,true,1,0) && !BPPFontEligible(true,false,1,0));
    return 0;
}
