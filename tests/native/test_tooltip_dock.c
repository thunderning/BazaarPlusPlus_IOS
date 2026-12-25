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
    assert(BPPTooltipMirrorDelta(1000, 710, 1010) == -720);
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
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,true,true,false,.9f,1) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,false,true,.2f,1.2) == BPPDockFreeze);
    f.complete = true;
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,false,false,.02f,1.3) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,false,false,.01f,1.4) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,false,true,true,false,.5f,1.4) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,false,false,NAN,1.4) == BPPDockClear);
    // Rebinding while the old animation completes must win in this frame.
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,true,true,true,.6f,1.4) == BPPDockApply);
    assert(!f.closing && !f.complete && !f.deadline);
    // Losing the bound data while the old card is still visible must not reopen it.
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,true,false,true,NAN,2) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,true,true,false,.8f,2.1) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,true,false,.4f,2.59) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,false,true,false,.4f,2.61) == BPPDockClear);
    f.shown = true;
    assert(BPPTooltipFadeStep(&f,BPPDockMirrored,true,true,true,false,0,3) == BPPDockApply);
    assert(BPPTooltipFadeStep(&f,BPPDockUntracked,true,false,true,false,.9f,4) == BPPDockClear);
}

static void rightFade(void) {
    BPPTooltipFade f = {.closing=true};
    // Start/Fade arrives before the old card unbinds. A tap on the right
    // must not reopen that card on the left on the next frame.
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,false,.8f,1) == BPPDockFreeze);
    assert(f.closing && f.deadline > 1);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,false,.6f,1.02) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,false,true,false,.4f,1.04) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,false,false,false,.2f,1.06) == BPPDockFreeze);

    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,false,false,false,.01f,1.08) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,false,true,true,false,.5f,1.08) == BPPDockClear);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,false,NAN,1.61) == BPPDockClear);
    f.complete = true;
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,false,.2f,1.08) == BPPDockClear);

    // A new card wins even on the frame the old fade completes.
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,true,.8f,1.08) == BPPDockApply);
    assert(!f.closing && !f.complete && !f.deadline);
    // Either visibility or binding can drop before the close callback.
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,false,true,false,.8f,2) == BPPDockFreeze);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,true,true,.8f,2.01) == BPPDockApply);
    assert(!f.closing && !f.deadline);
    assert(BPPTooltipFadeStep(&f,BPPDockNative,true,true,false,false,.8f,3) == BPPDockFreeze);
}

static void motion(void) {
    // A fully parked native scroll starts one panel-width beyond its show anchor.
    assert(BPPDockNativeSlide(0,-320) == 320);
    assert(BPPDockNativeSlide(-400,-320) == 0);
    assert(BPPDockNativeSlide(NAN,-320) == 0);
    // A second render pass must not treat our mirrored X as a native reset.
    double slide = BPPDockReadSlide(-240,-320,NAN,0);
    assert(slide == 80);
    double child = BPPDockSlideX(-320,slide,true);
    assert(child == -400 && BPPDockReadSlide(child,-320,child,slide) == 80);
    assert(BPPDockReadSlide(-320,-320,child,slide) == 0);
    // The same displacement applies once whether moving the column or its scroll.
    assert(24 + (child - (-320)) == BPPDockSlideX(24,slide,true));
    assert(BPPTooltipMirrorDelta(1000,1000,1320) == -1320);
    assert(BPPDockSlideX(24,320,true) == -296);
    assert(BPPDockSlideX(24,40,true) == -16);
    assert(BPPDockSlideX(24,0,true) == 24);
    assert(BPPDockSlideX(-320,40,false) == -280);
    BPPTooltipFade closing = {.closing=true};
    double last = 24;
    for (int i = 1; i <= 10; i++) {
        double slide = BPPDockNativeSlide(-320 + i*32,-320);
        double x = BPPDockSlideX(24,slide,true);
        assert(x < last);
        assert(BPPTooltipFadeStep(&closing,BPPDockMirrored,true,false,false,false,.4f,1+i*.01) == BPPDockFreeze);
        last = x;
    }
    assert(last == -296);
    assert(BPPTooltipFadeStep(&closing,BPPDockMirrored,true,false,false,false,0,1.11) == BPPDockClear);
    BPPDockReveal r = BPPDockBeginReveal(true,false,true,2);
    assert(BPPDockConcealed(&r,false,2.01));
    assert(BPPDockSwitchSlide(r,320,2.01) == 0);
    assert(!BPPDockConcealed(&r,true,2.02));
    assert(BPPDockSwitchSlide(r,320,2.02) == 320);
    assert(fabs(BPPDockSwitchSlide(r,320,2.07)-80) < .001);
    assert(BPPDockSwitchSlide(r,320,2.13) == 0);
    r = BPPDockBeginReveal(true,true,false,3);
    assert(BPPDockConcealed(&r,false,3));
    assert(!BPPDockConcealed(&r,false,3.13));
    assert(!r.switching);
    for (int left = 0; left <= 1; left++) {
        r = BPPDockBeginReveal(true,left,left,4);
        assert(!BPPDockConcealed(&r,false,4));
        assert(BPPDockSwitchSlide(r,320,4) == 0);
    }
}

static void closeImmediatelyAfterReveal(void) {
    BPPDockReveal r = BPPDockBeginReveal(true,false,true,1);
    BPPTooltipFade fade = {.closing=true};
    // The previous card's Fade can arrive while the new one is still masked.
    assert(!r.exposed && BPPDockIncomingCard(&r,true,true));
    assert(!BPPDockIncomingCard(&r,false,true));
    assert(!BPPDockIncomingCard(&r,true,false));
    if (BPPDockIncomingCard(&r,true,true)) fade = (BPPTooltipFade){0};
    assert(BPPTooltipFadeStep(&fade,BPPDockMirrored,true,true,true,false,1,1.01) == BPPDockApply);

    BPPDockLeftTravel(&r,1.02,320,0,280,false,false);
    assert(r.exposed);
    // The user taps outside 40 ms later, before visibility and binding change.
    fade.closing = true;
    if (BPPDockIncomingCard(&r,true,true)) fade = (BPPTooltipFade){0};
    assert(BPPTooltipFadeStep(&fade,BPPDockMirrored,true,true,true,false,1,1.06) == BPPDockFreeze);
    assert(fade.closing && fade.deadline > 1.06);
    assert(BPPDockLeftTravel(&r,1.07,320,300,NAN,false,fade.closing) == 300);
}

static void incomingLeft(void) {
    // The departing right panel moves 0 -> 320 -> 0 while the new one opens.
    BPPDockReveal r = BPPDockBeginReveal(true,false,true,1);
    const double old[] = {0,80,160,240,320,320,240,160,80,0};
    double prior = 320;
    for (unsigned i = 0; i < sizeof(old)/sizeof(*old); i++) {
        double t = 1 + .02*i;
        double travel = BPPDockLeftTravel(&r,t,320,old[i],NAN,false,false);
        assert(travel >= 0 && travel <= prior);
        if (i == 0) assert(travel == 320);
        if (i >= 5) assert(travel < .001);
        prior = travel;
    }
    assert(BPPDockLeftTravel(&r,1.3,320,160,NAN,false,true) == 160);

    // A masked controller has no running switch timer. Once ready the cubic
    // trajectory is the only source, including its first nonzero alpha frame.
    r = BPPDockBeginReveal(true,false,true,2);
    assert(BPPDockLeftTravel(&r,2,320,100,NAN,true,false) == 0);
    assert(BPPDockLeftTravel(&r,2.02,320,200,0,true,false) == 0);
    assert(BPPDockLeftTravel(&r,2.04,320,320,320,true,false) == 320);
    assert(!r.exposed && r.pending && r.start == 0);
    assert(BPPDockLeftTravel(&r,2.06,320,300,275,false,false) == 275);
    assert(!r.switching && r.exposed);
    assert(BPPDockLeftTravel(&r,2.08,320,320,190,false,false) == 190);
    assert(BPPDockLeftTravel(&r,2.10,320,320,320,false,false) == 190);
    assert(BPPDockLeftTravel(&r,2.3,320,0,0,false,false) == 0);

    // A late managed entrance cannot replace an already visible OutQuad.
    r = BPPDockBeginReveal(true,false,true,3);
    assert(BPPDockLeftTravel(&r,3,320,0,0,false,false) == 320);
    assert(fabs(BPPDockLeftTravel(&r,3.05,320,200,320,false,false)-80) < .001);
    assert(BPPDockLeftTravel(&r,3.11,320,320,280,false,false) == 0);
    assert(BPPDockLeftTravel(&r,3.12,320,320,250,false,false) == 0);

    // Ordinary native opens retain their original displacement, then stay put.
    r = BPPDockBeginReveal(false,false,true,4);
    assert(BPPDockLeftTravel(&r,4,320,240,NAN,false,false) == 240);
    assert(BPPDockLeftTravel(&r,4.03,320,60,NAN,false,false) == 60);
    assert(BPPDockLeftTravel(&r,4.04,320,180,NAN,false,false) == 60);
    assert(BPPDockLeftTravel(&r,4.1,320,0,NAN,false,false) == 0);
    assert(BPPDockLeftTravel(&r,4.2,320,0,320,false,false) == 0);
    assert(BPPDockLeftTravel(&r,4.3,320,120,NAN,false,true) == 120);
}

int main(void) {
    closeImmediatelyAfterReveal();
    incomingLeft();
    motion();
    fade();
    rightFade();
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
