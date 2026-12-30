#include "PowerGovernorMath.h"
#include <assert.h>

static void test_quality(void) {
    BPPQualityOverride state = {0};
    assert(BPPQualityRequest(&state, BPPUpscaling, 0, true, true, 100, 1) == 0 && !state.held);
    assert(BPPQualityRequest(&state, BPPUpscaling, 0, false, false, 50, 1) == 1 && state.held);
    assert(BPPQualityRequest(&state, BPPUpscaling, 1, false, false, 80, 1) == 1);
    assert(BPPQualityRequest(&state, BPPUpscaling, 1, true, true, 100, 1) == 0 && !state.held);
    assert(BPPQualityRequest(&state, BPPUpscaling, 2, false, false, 67, 7) == 7);
    assert(BPPQualityRequest(&state, BPPUpscaling, 7, false, false, 100, 7) == 2);
    for (int i = 0; i < 3; i++) {
        bool limited = i != 0, priority = i != 1;
        assert(BPPQualityRequest(&state, BPPUploadBuffer, 4, limited, priority, 100, 0) == 4 && !state.held);
        assert(BPPQualityRequest(&state, BPPMipmapLimit, 3, limited, priority, 100, 0) == 3 && !state.held);
        assert(BPPQualityRequest(&state, BPPSSAO, 0, limited, priority, 100, 0) == 0 && !state.held);
        double original[] = {32, 0, 2, 32.75, 1}, reduced[] = {8, 1, 0, 0, 0};
        for (int j = BPPUploadBuffer; j <= BPPSSAO; j++) {
            assert(BPPQualityRequest(&state, j, original[j], limited, priority, 100, 0) == reduced[j]);
            assert(state.held && state.original == original[j]);
            assert(BPPQualityRequest(&state, j, reduced[j], limited, priority, 100, 0) == reduced[j]);
            assert(BPPQualityRequest(&state, j, reduced[j], false, false, 50, 0) == original[j] && !state.held);
        }
    }
    assert(BPPQualityRequest(&state, BPPUploadBuffer, 16, true, false, 100, 0) == 8);
    assert(BPPQualityRequest(&state, BPPUploadBuffer, 4, false, false, 100, 0) == 4 && !state.held);
}

int main(void) {
    test_quality();
    assert(BPPRenderedFPS(100, 115, .5) == 30);
    assert(BPPRenderedFPS(100, 145, .75) == 60);
    assert(BPPRenderedFPS(100, 100, .5) == 0);
    assert(BPPRenderedFPS(100, 0, .5) < 0);
    assert(BPPRenderedFPS(INT32_MAX, INT32_MIN, .5) < 0);
    assert(BPPRenderedFPS(INT32_MIN, INT32_MAX, .5) < 0);
    assert(BPPRenderedFPS(0, 1000, .5) < 0);
    assert(BPPRenderedFPS(0, 1, 0) < 0);
    assert(BPPRequestedFPS(BPPGameFPS, 0, BPPLobby) == 0);
    assert(BPPRequestedFPS(-1, 0, BPPLobby) == 0);
    assert(BPPRequestedFPS(BPPFixed30, 0, BPPPlaying) == 30);
    assert(BPPRequestedFPS(BPPFixed60, 9, BPPLobby) == 60);
    assert(BPPRequestedFPS(BPPAutoFPS, 3, BPPPanel) == 30);
    assert(BPPRequestedFPS(BPPAutoFPS, 3.01, BPPPanel) == 30);
    assert(BPPRequestedFPS(BPPAutoFPS, 0, BPPPanel) == 30);
    assert(BPPRequestedFPS(BPPAutoFPS, 9, BPPProtected) == 60);

    BPPIdleState idle = {0};
    assert(!BPPIdleDue(&idle, 100, 0, BPPLobby, 1));
    assert(!BPPIdleDue(&idle, 105, 0, BPPLobby, 1));
    assert(BPPIdleDue(&idle, 105.01, 0, BPPLobby, 1));
    assert(BPPIdleFPS(30, 60, 120) == 30);
    assert(BPPIdleFPS(-1, 60, 120) == 60);
    assert(BPPIdleFPS(0, -1, 120) == 120);
    assert(BPPIntervalRequest(&idle, true, BPPIdleFPS(-1, 0, 60), 1) == 2);
    assert(!BPPIntervalRequest(&idle, true, BPPIdleFPS(-1, 30, 120), 1));
    assert(!BPPIntervalRequest(&idle, true, 30, 1));
    assert(BPPIntervalRequest(&idle, true, 60, 1) == 2);
    idle.ownsInterval = true;
    assert(!BPPIntervalRequest(&idle, true, 60, 2));
    assert(BPPIntervalRequest(&idle, true, 30, 2) == 1);
    assert(!BPPIdleDue(&idle, 106, 106, BPPLobby, 1));
    assert(BPPIntervalRequest(&idle, false, 60, 2) == 1);
    idle.ownsInterval = false;
    assert(!BPPIdleDue(&idle, 119, 106, BPPPanel, 1));
    assert(!BPPIdleDue(&idle, 119.49, 119.49, BPPPanel, 1));
    assert(BPPIdleDue(&idle, 119.5, 119.5, BPPPanel, 1));
    assert(!BPPIntervalRequest(&idle, true, 24, 1));
    assert(BPPIntervalRequest(&idle, true, 30, 1) == 2);
    idle.ownsInterval = true;
    assert(!BPPIntervalRequest(&idle, true, 30, 2));
    assert(!BPPIdleDue(&idle, 120, 119.5, BPPLobby, 1));
    assert(BPPIntervalRequest(&idle, false, 60, 2) == 1);
    idle.ownsInterval = false;
    assert(!BPPIdleDue(&idle, 121, 119.5, BPPPanel, 1));
    assert(BPPIdleDue(&idle, 122, 122, BPPPanel, 1));
    assert(BPPIntervalRequest(&idle, true, 120, 1) == 2);
    idle.ownsInterval = true;
    assert(!BPPIdleDue(&idle, 122.1, 122, BPPProtected, 1));
    assert(BPPIntervalRequest(&idle, false, 60, 2) == 1);
    idle.ownsInterval = false;
    assert(!BPPIdleDue(&idle, 123, 122, BPPPanel, 1));
    assert(BPPIdleDue(&idle, 125, 106, BPPPanel, 1));
    assert(!BPPIntervalRequest(&idle, true, 60, 2));
    assert(!BPPIntervalRequest(&idle, false, 60, 2));
    assert(!BPPIdleDue(&idle, 130, 106, BPPPanel, 2));
    assert(BPPIntervalRequest(&idle, true, 60, 1) == 2);
    idle.ownsInterval = true;
    assert(!BPPIntervalRequest(&idle, true, 60, 3) && !idle.ownsInterval);
    assert(idle.yielded && BPPIdleDue(&idle, 131, 131, BPPPanel, 2));
    assert(!BPPIntervalRequest(&idle, true, 60, 1));
    assert(!BPPIdleDue(&idle, 132, 132, BPPPanel, 3));
    assert(BPPIdleDue(&idle, 133, 133, BPPPanel, 3));
    assert(BPPIntervalRequest(&idle, true, 30, 1) == 2);
    idle.ownsInterval = true;
    assert(!BPPIntervalRequest(&idle, true, 30, 1));
    assert(idle.yielded && !idle.ownsInterval);
    assert(!BPPIntervalRequest(&idle, true, 30, 1));
    assert(!BPPIdleDue(&idle, 140, 106, BPPProtected, 2));
    assert(!BPPIdleDue(&idle, 160, 106, BPPProtected, 2));
    assert(!BPPIdleDue(&idle, 161, 106, BPPPlaying, 2));
    assert(!BPPIdleDue(&idle, 171, 106, BPPPlaying, 2));

    for (int minimum = 0; minimum <= 1; ++minimum) {
        BPPSampleOverride saved = {0};
        assert(BPPSampleRequest(&saved, true, 4, minimum) == minimum);
        saved.held = true;
        assert(BPPSampleRequest(&saved, true, minimum, minimum) == minimum);
        assert(BPPSampleRequest(&saved, false, minimum, minimum) == 4);
        assert(BPPSampleRequest(&saved, false, 8, minimum) == 8 && !saved.held);
    }
}
