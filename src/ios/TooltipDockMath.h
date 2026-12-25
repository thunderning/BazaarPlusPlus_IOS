#pragma once
#include <stdbool.h>

typedef enum { BPPTooltipAuto, BPPTooltipRight, BPPTooltipLeft } BPPTooltipPositionPreset;
typedef struct { double x, at; } BPPTooltipTap;
typedef struct { bool closing, shown, complete; double deadline; } BPPTooltipFade;
typedef enum { BPPDockUntracked, BPPDockMirrored, BPPDockNative } BPPDockTracking;
typedef enum { BPPDockApply, BPPDockFreeze, BPPDockClear } BPPDockAction;
BPPDockAction BPPTooltipFadeStep(BPPTooltipFade *fade, BPPDockTracking tracking, bool active, bool visible,
                                 bool bound, bool changed, float alpha, double now);
typedef struct { double a, b; } BPPTooltipProbes;
typedef struct { unsigned settle, poll; } BPPTooltipDockPace;
typedef struct { double homeX, appliedX; bool active; } BPPMonsterBoardShift;
enum { BPPTooltipSettleFrames = 36, BPPTooltipPollEveryFrames = 15 };

BPPTooltipPositionPreset BPPTooltipNextPreset(BPPTooltipPositionPreset preset);
double BPPTooltipRecent(BPPTooltipTap tap, double now);
double BPPTooltipSelectionX(double tap, double projected, double width);
double BPPTooltipResolve(double opening, double anchor);
double BPPTooltipBoardSelection(double locked, double opening, bool left, double width);
bool BPPTooltipDocksLeft(BPPTooltipPositionPreset preset, double x, double width);
typedef struct {
    double deadline, start, travel;
    bool switching, pending, fromRight, exposed;
} BPPDockReveal;
BPPDockReveal BPPDockBeginReveal(bool previous, bool wasLeft, bool left, double now);
bool BPPDockConcealed(BPPDockReveal *reveal, bool positioned, double now);
double BPPDockSwitchSlide(BPPDockReveal reveal, double distance, double now);
bool BPPDockIncomingCard(const BPPDockReveal *r, bool visible, bool bound);
double BPPDockLeftTravel(BPPDockReveal *r, double now, double distance, double nativeSlide,
                         double managedSlide, bool hidden, bool closing);
double BPPDockNativeSlide(double anchoredX, double showX);
double BPPDockReadSlide(double x, double showX, double lastWritten, double previous);
double BPPDockSlideX(double restX, double slide, bool left);
double BPPTooltipMirrorDelta(double width, double min, double max);
BPPTooltipProbes BPPTooltipSolveProbes(double ax, double ay, double bx, double by, double dx);
double BPPTooltipDockInsetPixels(double leftEdge, double safeLeft, double width, double floorFraction, double cap);
bool BPPTooltipClockReady(bool left, double columnX, double min, double max, double width);
void BPPTooltipArm(BPPTooltipDockPace *pace);
bool BPPTooltipAdvance(BPPTooltipDockPace *pace, bool hooked);
double BPPMonsterBoardOffset(double width, double safeRight, double right, double min, double max);
bool BPPMonsterBoardIsLeftColumn(double width, double min, double max);
bool BPPMonsterBoardShouldRestore(bool active, double missing);
bool BPPMonsterBoardOwns(BPPMonsterBoardShift shift, double x);
void BPPMonsterBoardMove(BPPMonsterBoardShift *shift, double current, double next);
