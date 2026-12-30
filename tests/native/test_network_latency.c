#include "NetworkLatencyMath.h"
#include "OverlayLayoutMath.h"
#include <assert.h>
#include <math.h>
#include <string.h>

static void test_samples(void) {
    assert(BPPLatencyMilliseconds(-1) == 1 && BPPLatencyMilliseconds(0) == 1);
    assert(BPPLatencyMilliseconds(.1997) == 200 && BPPLatencyMilliseconds(65) == 60000);
    const int ms[] = {-1, 0, 1, 199, 200, 449, 450, 60000};
    const int bars[] = {0, 0, 3, 3, 2, 2, 1, 1};
    for (unsigned i = 0; i < sizeof(ms) / sizeof(*ms); i++)
        assert(BPPLatencyBars(BPPLatencyClassify((BPPLatencySample){.ms = ms[i]})) == bars[i]);
    assert(!BPPLatencyStale((BPPLatencySample){0}, 100));
    for (int f = BPPTimeout; f <= BPPTransport; f++) {
        BPPLatencySample error = {.failure = f, .at = 1};
        assert(BPPLatencyClassify(error) == BPPError && BPPLatencyBars(BPPError) == 0);
        assert(!BPPLatencyStale(error, 45.99) && BPPLatencyStale(error, 46));
    }
}

static void test_edge(void) {
    char code[4];
    const char *bad[] = {NULL, "", "a", "-SIN", "ab-SI", "ab-SINE", "ab-1HK", "a-x-SIN",
                         "ab-S!N", "a-SIN\n", " , a-HKG;, ", "a-SIN bad"};
    for (unsigned i = 0; i < sizeof(bad) / sizeof(*bad); ++i)
        assert(!BPPParseCFRay(bad[i], code) && !code[0]);
    assert(BPPParseCFRay(" , invalid, 0aB3-nRt \t, abc-SIN", code) && !strcmp(code, "NRT"));
    assert(!strcmp(BPPEdgeCity(code, BPPEnglish), "Tokyo"));
    assert(!strcmp(BPPEdgeCity("nrt", BPPSimplified), "东京"));
    assert(!strcmp(BPPEdgeCity("NRT", BPPTraditional), "東京"));
    assert(!strcmp(BPPEdgeCity("IST", BPPTraditional), "伊斯坦堡"));
    assert(BPPParseCFRay("afe-zzz", code) && !strcmp(code, "ZZZ") && !BPPEdgeCity(code, BPPEnglish));
    assert(!BPPEdgeCity(NULL, BPPEnglish) && !BPPEdgeCity("SIN", (BPPLatencyLocale)-1));
}

static void test_lifecycle(void) {
    BPPLatencyState state = {0};
    BPPLatencySample slow = {.ms = 200};
    assert(BPPLatencyTick(&state, 1, true, false) & BPPStartPing);
    assert(BPPLatencyFinish(&state, 1, 1.5, slow));
    assert(!BPPLatencyTick(&state, 1.649, true, false));
    assert(BPPLatencyTick(&state, 1.65, true, false) == BPPStartPing);
    assert(BPPLatencyFinish(&state, 2, 2, slow));
    for (int i = 3; i < 10; ++i) assert(!BPPLatencyTick(&state, i, true, false));
    assert(BPPLatencyTick(&state, 10, true, false) == BPPStartPing);
    assert(!BPPLatencyTick(&state, 12.5, true, false));
    assert(!BPPLatencyFinish(&state, 3, 15.01, slow));
    int restart = BPPStartPing | BPPCancelPing | BPPResetPing;
    assert(BPPLatencyTick(&state, 15.01, true, false) == restart);
    assert(!BPPLatencyFinish(&state, 3, 15.1, slow));
    assert(BPPLatencyTick(&state, 15.2, true, true) == restart);
    assert(!BPPLatencyFinish(&state, 4, 15.3, slow));
    assert(BPPLatencyTick(&state, 15.4, false, false) == (BPPCancelPing | BPPResetPing));
    assert(!BPPLatencyFinish(&state, 5, 15.5, slow));
    assert(BPPLatencyTick(&state, 16, true, false) & BPPStartPing);
    assert(BPPLatencyFinish(&state, 6, 16.1, (BPPLatencySample){.ms = 199}));
    assert(state.nextPing == 24.1);
    assert(BPPLatencyTick(&state, 17, true, true) & BPPStartPing);
    assert(BPPLatencyFinish(&state, 7, 17.1, (BPPLatencySample){.failure = BPPTimeout}));
    assert(state.nextPing == 25.1);
}

static void test_layout(void) {
    BPPRect bounds = {0, 0, 1000, 500}, gear = {.9, .02, .04, .08}, clock = {.82, .05, .06, .04};
    BPPEdgeInsets safe = {8, 40, 20, 50};
    BPPShortcutsLayoutResult shortcuts = BPPComputeShortcutsLayout(gear, bounds, safe, 44, true);
    BPPLatencyLayout l = BPPComputeLatencyLayout(gear, clock, true, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 24 == 812 && l.hit.y + 16 == 35 && l.hit.width >= 32);
    assert(l.card.y >= l.hit.y + 32 && l.card.x >= safe.left && l.card.x + l.card.width <= shortcuts.catalog.x);
    l = BPPComputeLatencyLayout(gear, (BPPRect){0}, true, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 24 == 892 && l.hit.y + 16 == 30);
    assert(BPPComputeLatencyLayout(gear, clock, false, bounds, safe, shortcuts).hit.x == l.hit.x);
    clock.x = NAN;
    assert(BPPComputeLatencyLayout(gear, clock, true, bounds, safe, shortcuts).hit.x == l.hit.x);
    safe.right = 180;
    l = BPPComputeLatencyLayout(gear, clock, false, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 32 <= 820 && l.card.x + l.card.width <= 820);
    safe.left = 800;
    assert(!BPPComputeLatencyLayout(gear, clock, false, bounds, safe, shortcuts).valid);
}

int main(void) {
    test_samples();
    test_edge();
    test_lifecycle();
    test_layout();
}
