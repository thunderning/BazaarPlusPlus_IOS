#ifndef BPP_OVERLAY_LAYOUT_MATH_H
#define BPP_OVERLAY_LAYOUT_MATH_H

#include <stdbool.h>

typedef struct { double x, y, width, height; } BPPRect;
typedef struct { double top, left, bottom, right; } BPPEdgeInsets;

typedef struct {
    bool valid;
    BPPRect frame;
    double plaqueHeight;
} BPPCombatClockLayoutResult;

typedef struct {
    bool valid, showTenWin;
    BPPRect catalog, tenWin;
} BPPShortcutsLayoutResult;

typedef struct {
    bool visible;
    BPPRect frame;
} BPPFightHistoryLayoutResult;

BPPCombatClockLayoutResult BPPComputeCombatClockLayout(BPPRect vaultNorm, BPPRect bounds,
    BPPEdgeInsets safe);
BPPShortcutsLayoutResult BPPComputeShortcutsLayout(BPPRect gearNorm, BPPRect bounds,
    BPPEdgeInsets safe, double minTarget, bool wantTenWin);
BPPFightHistoryLayoutResult BPPComputeFightHistoryLayout(BPPRect fightNorm, BPPRect bounds,
    BPPEdgeInsets safe);

typedef enum { BPPClockUnknown, BPPClockHidden, BPPClockVisible } BPPClockState;
typedef struct { bool valid; BPPRect hit, card; double iconSize; } BPPLatencyLayout;
BPPLatencyLayout BPPComputeLatencyLayout(BPPRect gearNorm, bool inRun, BPPClockState clockState,
    BPPRect clockNorm, double currencyLeftNorm, BPPRect bounds, BPPEdgeInsets safe,
    BPPShortcutsLayoutResult shortcuts);

#endif
