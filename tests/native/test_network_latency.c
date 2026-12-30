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
    assert(!strcmp(BPPEdgeCity("LAX", BPPSimplified), "\xe6\xb4\x9b\xe6\x9d\x89\xe7\x9f\xb6"));
    assert(!strcmp(BPPEdgeCity("LAX", BPPTraditional), "\xe6\xb4\x9b\xe6\x9d\x89\xe7\xa3\xaf"));
    assert(!strcmp(BPPEdgeCity("GRU", BPPEnglish), "S\xc3\xa3o Paulo"));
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
    BPPLatencyLayout l = BPPComputeLatencyLayout(gear, true, BPPClockVisible, clock, 0, bounds, safe, shortcuts);
    // The hit anchor stays fixed independently of the icon's visual size.
    assert(l.valid && l.hit.x + 28 == 812 && l.hit.y + 16 == 35 && l.hit.width == 32);
    assert(l.card.y >= l.hit.y + 32 && l.card.x >= safe.left && l.card.x + l.card.width <= shortcuts.catalog.x);
    clock.y = .5;
    l = BPPComputeLatencyLayout(gear, true, BPPClockVisible, clock, 0, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 812 && l.hit.y + 16 == 30);
    l = BPPComputeLatencyLayout(gear, true, BPPClockHidden, clock, .7, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 892 && l.hit.y + 16 == 30);
    l = BPPComputeLatencyLayout(gear, true, BPPClockUnknown, clock, .7, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 838);
    clock.x = NAN;
    assert(BPPComputeLatencyLayout(gear, true, BPPClockVisible, clock, 0, bounds, safe, shortcuts).hit.x == l.hit.x);
    gear.width = .03;
    l = BPPComputeLatencyLayout(gear, true, BPPClockUnknown, clock, 0, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 842);
    gear.width = .04;
    l = BPPComputeLatencyLayout(gear, false, BPPClockHidden, clock, .72, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 712 && l.hit.y + 16 == 30);
    l = BPPComputeLatencyLayout(gear, false, BPPClockUnknown, clock, .92, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 892);
    l = BPPComputeLatencyLayout(gear, false, BPPClockHidden, clock, 0, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 28 == 746);
    assert(BPPComputeLatencyLayout(gear, false, BPPClockUnknown, clock, NAN, bounds, safe, shortcuts).hit.x == l.hit.x);
    safe.right = 180;
    l = BPPComputeLatencyLayout(gear, false, BPPClockUnknown, clock, .89, bounds, safe, shortcuts);
    assert(l.valid && l.hit.x + 32 <= 820 && l.card.x + l.card.width <= 820);
    safe.left = 800;
    assert(!BPPComputeLatencyLayout(gear, false, BPPClockUnknown, clock, 0, bounds, safe, shortcuts).valid);
}

static void test_signal_size_and_card(void) {
    BPPRect bounds = {0, 0, 1000, 500}, gear = {.9, .02, .04, .06};
    BPPEdgeInsets safe = {8, 40, 20, 50};
    BPPShortcutsLayoutResult none = {0};
    BPPLatencyLayout l = BPPComputeLatencyLayout(gear, true, BPPClockHidden, (BPPRect){0}, 0, bounds, safe, none);
    assert(l.valid && l.iconSize == 18 && l.hit.width == 32 && l.hit.height == 32);
    assert(l.card.width == 216 && l.card.height == 119 && l.card.y == l.hit.y + 40);
    double x = l.hit.x;
    gear.height = .1;
    l = BPPComputeLatencyLayout(gear, true, BPPClockHidden, (BPPRect){0}, 0, bounds, safe, none);
    assert(l.valid && l.iconSize == 22 && l.hit.x == x);
    gear.height = .16;
    l = BPPComputeLatencyLayout(gear, true, BPPClockHidden, (BPPRect){0}, 0, bounds, safe, none);
    assert(l.valid && l.iconSize == 26 && l.hit.x == x);

    // A tip can appear while the card is open. Reserve headroom for it from the start.
    safe.bottom = 312;
    l = BPPComputeLatencyLayout(gear, true, BPPClockHidden, (BPPRect){0}, 0, bounds, safe, none);
    assert(l.valid && l.card.height == 119 && l.card.y + l.card.height == bounds.height - safe.bottom);
    assert(l.card.y >= l.hit.y + l.hit.height && l.hit.x == x);
    safe.bottom = 316;
    assert(!BPPComputeLatencyLayout(gear, true, BPPClockHidden, (BPPRect){0}, 0, bounds, safe, none).valid);
}

int main(void) {
    test_samples();
    test_edge();
    test_lifecycle();
    test_layout();
    test_signal_size_and_card();
}
