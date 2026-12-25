#include "TooltipDockMath.h"
#include <assert.h>
#include <math.h>

static void selection(void) {
    assert(BPPTooltipAuto == 0 && BPPTooltipRight == 1 && BPPTooltipLeft == 2);
    assert(BPPTooltipNextPreset(BPPTooltipAuto) == BPPTooltipRight);
    assert(BPPTooltipNextPreset(BPPTooltipRight) == BPPTooltipLeft);
    assert(BPPTooltipNextPreset(BPPTooltipLeft) == BPPTooltipAuto);
    assert(BPPTooltipNextPreset(99) == BPPTooltipAuto);
    BPPTooltipTap tap = {740, 5};
    assert(BPPTooltipRecent(tap, 5.25) == 740);
    assert(isnan(BPPTooltipRecent(tap, 5.251)));
    assert(isnan(BPPTooltipRecent(tap, 4)));
    assert(isnan(BPPTooltipRecent((BPPTooltipTap){0}, 0)));
    assert(BPPTooltipSelectionX(560, 515, 1000) == 499);
    assert(BPPTooltipSelectionX(480, 485, 1000) == 499);
    assert(BPPTooltipSelectionX(480, 516, 1000) == 516);
    assert(BPPTooltipSelectionX(800, 500, 1000) == 800);
    assert(BPPTooltipSelectionX(800, NAN, 1000) == 800);
    assert(BPPTooltipSelectionX(NAN, 620, 1000) == 620);
    assert(BPPTooltipResolve(NAN, 8) == 8);
    assert(BPPTooltipBoardSelection(3, 5, true, 1000) == 3);
    assert(BPPTooltipBoardSelection(NAN, 5, true, 1000) == 5);
    assert(BPPTooltipBoardSelection(NAN, NAN, true, 1000) == 1000);
    assert(BPPTooltipBoardSelection(NAN, NAN, false, 1000) == 0);
    assert(BPPTooltipDocksLeft(BPPTooltipLeft, NAN, 0));
    assert(!BPPTooltipDocksLeft(BPPTooltipRight, 900, 1000));
    assert(BPPTooltipDocksLeft(BPPTooltipAuto, 500, 1000));
    assert(!BPPTooltipDocksLeft(BPPTooltipAuto, 499, 1000));
    assert(!BPPTooltipDocksLeft(BPPTooltipAuto, INFINITY, 1000));
    assert(!BPPTooltipDocksLeft(BPPTooltipAuto, 500, 0));
}

static void geometry(void) {
    assert(BPPTooltipMirrorDelta(1000, 700, 980) == -680);
    assert(BPPTooltipMirrorDelta(1000, 20, 300) == 0);
    assert(BPPTooltipMirrorDelta(1000, 710, 1010) == -710);
    assert(BPPTooltipMirrorDelta(1000, NAN, 980) == 0);
    assert(BPPTooltipMirrorDelta(1000, 800, 790) == 0);
    BPPTooltipProbes p = BPPTooltipSolveProbes(3, 2, -1, 4, -700);
    assert(3*p.a - p.b == -700 && 2*p.a + 4*p.b == 0);
    p = BPPTooltipSolveProbes(4, 2, 2, 1, 12);
    assert(p.a == 3 && p.b == 0);
    p = BPPTooltipSolveProbes(1, 1, 2, 2.00000001, 12);
    assert(p.a == 0 && p.b == 6);
    p = BPPTooltipSolveProbes(0, 1, 0, 2, 1);
    assert(!p.a && !p.b);
    p = BPPTooltipSolveProbes(1, NAN, 1, 2, 1);
    assert(!p.a && !p.b);
    assert(BPPTooltipDockInsetPixels(0, 0, 1000, .02, .12) == 20);
    assert(BPPTooltipDockInsetPixels(-12, 55, 1000, .02, .12) == 67);
    assert(BPPTooltipDockInsetPixels(-500, 60, 1000, .02, .12) == 120);
    // A native 177px margin already protects the column. Only the ring protrudes.
    assert(BPPTooltipDockInsetPixels(fmin(177, 122), 177, 2400, .02, .12) == 55);
    assert(BPPTooltipDockInsetPixels(177, 177, 2400, .02, .12) == 0);
    assert(BPPTooltipDockInsetPixels(190, 177, 2400, .02, .12) == 0);
    assert(BPPTooltipDockInsetPixels(176.5, 177, 2400, .02, .12) == 0);
    assert(BPPTooltipDockInsetPixels(0, 177, 1000, .02, .12) == 177);
    assert(BPPTooltipDockInsetPixels(10, 5, 1000, .02, .12) == 10);
    assert(BPPTooltipDockInsetPixels(NAN, 5, 1000, .02, .12) == 0);
    assert(BPPTooltipDockInsetPixels(0, 60, 1000, .02, .12) == 60);
    assert(BPPTooltipDockInsetPixels(0, NAN, 1000, .02, .12) == 0);
    assert(BPPTooltipDockInsetPixels(0, 0, 1000, .1, .05) == 50);
    assert(BPPTooltipClockReady(true, 100, 0, 50, 1000));
    assert(BPPTooltipClockReady(false, 900, 950, 1000, 1000));
    assert(!BPPTooltipClockReady(true, 100, -1, 50, 1000));
    assert(!BPPTooltipClockReady(true, 100, 700, 750, 1000));
    assert(!BPPTooltipClockReady(true, 900, 10, 50, 1000));
}

static void board(void) {
    assert(BPPMonsterBoardOffset(1000, 0, 250, 200, 900) == 62);
    assert(BPPMonsterBoardOffset(1000, 40, 250, 200, 900) == 48);
    assert(BPPMonsterBoardOffset(1000, 40, 250, 200, 980) == -32);
    assert(BPPMonsterBoardOffset(1000, 0, 250, 262, 900) == 0);
    assert(BPPMonsterBoardOffset(1000, 0, 250, 900, 900) == 0);
    assert(BPPMonsterBoardOffset(1000, NAN, 250, 200, 900) == 0);
    assert(BPPMonsterBoardIsLeftColumn(1000, 0, 300));
    assert(!BPPMonsterBoardIsLeftColumn(1000, 0, 2));
    assert(!BPPMonsterBoardIsLeftColumn(1000, 400, 600));
    assert(!BPPMonsterBoardShouldRestore(true, .6));
    assert(BPPMonsterBoardShouldRestore(true, .601));
    assert(BPPMonsterBoardShouldRestore(false, 0));
    BPPMonsterBoardShift s = {0};
    assert(!BPPMonsterBoardOwns(s, 0));
    BPPMonsterBoardMove(&s, 10, 30);
    BPPMonsterBoardMove(&s, 30.001, 40);
    assert(s.homeX == 10 && BPPMonsterBoardOwns(s, 40));
    BPPMonsterBoardMove(&s, 20, 50);
    BPPMonsterBoardMove(&s, 50, NAN);
    assert(s.homeX == 20 && s.appliedX == 50);
}

static void fade(void) {
    BPPTooltipFade f = {.closing = true};
    assert(BPPTooltipFadeStep(&f,true,true,true,true,false,.9f,1) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,true,true,false,false,true,.2f,1.2) == BPPDockFreeze);
    f.complete = true;
    assert(BPPTooltipFadeStep(&f,true,true,false,false,false,.02f,1.3) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,true,true,false,false,false,.01f,1.4) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,true,false,true,true,false,.5f,1.4) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,true,true,false,false,false,NAN,1.4) == BPPDockClear);
    // Rebinding while the old animation completes must win in this frame.
    assert(BPPTooltipFadeStep(&f,true,true,true,true,true,.6f,1.4) == BPPDockApply);
    assert(!f.closing && !f.complete && !f.deadline);
    // Losing the bound data while the old card is still visible must not reopen it.
    assert(BPPTooltipFadeStep(&f,true,true,true,false,true,NAN,2) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,true,true,true,true,false,.8f,2.1) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,true,true,false,true,false,.4f,2.59) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,true,true,false,true,false,.4f,2.61) == BPPDockClear);
    f.shown = true;
    assert(BPPTooltipFadeStep(&f,true,true,true,true,false,0,3) == BPPDockApply);
    assert(BPPTooltipFadeStep(&f,false,true,false,true,false,.9f,4) == BPPDockClear);
}

int main(void) {
    fade();
    selection();
    geometry();
    board();
    BPPTooltipDockPace pace = {0};
    BPPTooltipArm(&pace);
    for (int i = 0; i < 36; i++) assert(BPPTooltipAdvance(&pace, true));
    for (int i = 0; i < 14; i++) assert(!BPPTooltipAdvance(&pace, true));
    assert(BPPTooltipAdvance(&pace, true));
    for (int i = 0; i < 60; i++) assert(BPPTooltipAdvance(&pace, false));
    return 0;
}
