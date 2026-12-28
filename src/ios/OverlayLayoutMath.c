#include "OverlayLayoutMath.h"
#include <math.h>

static double right(BPPRect r) { return r.x + r.width; }
static double bottom(BPPRect r) { return r.y + r.height; }

static bool usable(BPPRect r) {
    return r.width > 0 && r.height > 0 && isfinite(r.x) && isfinite(r.y) &&
        isfinite(right(r)) && isfinite(bottom(r));
}

static bool contains(BPPRect area, BPPRect r) {
    return r.x >= area.x && r.y >= area.y && right(r) <= right(area) && bottom(r) <= bottom(area);
}

static double clamp(double value, double low, double high) {
    return fmax(low, fmin(value, high));
}

static bool geometry(BPPRect norm, BPPRect bounds, BPPEdgeInsets safe,
                     BPPRect *anchor, BPPRect *area) {
    if (!usable(norm) || !usable(bounds) ||
        safe.top < 0 || safe.left < 0 || safe.bottom < 0 || safe.right < 0) return false;

    *anchor = (BPPRect){norm.x * bounds.width, norm.y * bounds.height,
                        norm.width * bounds.width, norm.height * bounds.height};
    *area = (BPPRect){bounds.x + safe.left, bounds.y + safe.top,
                      bounds.width - safe.left - safe.right, bounds.height - safe.top - safe.bottom};
    return usable(*anchor) && usable(*area);
}

BPPCombatClockLayoutResult BPPComputeCombatClockLayout(BPPRect vaultNorm, BPPRect bounds,
                                                       BPPEdgeInsets safe) {
    BPPRect vault, area;
    if (!geometry(vaultNorm, bounds, safe, &vault, &area)) return (BPPCombatClockLayoutResult){0};

    double preferred = right(vault) + 5;
    double width = fmin(area.width, clamp(right(area) - preferred, 96, 116));
    double left = clamp(preferred, area.x, right(area) - width);
    double plaqueBottom = fmin(bottom(vault) + 4, bottom(bounds) - 6);
    double top = fmax(area.y, fmin(vault.y + 2, plaqueBottom - 92));
    double maxHeight = fmax(0.0, bottom(bounds) - 6 - area.y);
    double plaqueHeight = fmin(maxHeight, fmax(plaqueBottom - top, 78));
    // The plaque keeps a six-point margin while the hit area reaches the window bottom.
    if (top + plaqueHeight > bottom(bounds) - 6)
        top = fmax(area.y, bottom(bounds) - 6 - plaqueHeight);
    double viewHeight = fmax(plaqueHeight, bottom(bounds) - top);
    return (BPPCombatClockLayoutResult){true, {left, top, width, viewHeight}, plaqueHeight};
}

BPPShortcutsLayoutResult BPPComputeShortcutsLayout(BPPRect gearNorm, BPPRect bounds,
                                                   BPPEdgeInsets safe, double minTarget, bool wantTenWin) {
    BPPRect gear, area;
    if (!geometry(gearNorm, bounds, safe, &gear, &area) || !isfinite(minTarget) || minTarget < 0)
        return (BPPShortcutsLayoutResult){0};

    double target = fmax(minTarget, fmax(gear.width, gear.height));
    double size = fmin(target, fmin(area.width, area.height));
    double x = clamp(gear.x + gear.width * 0.5 - size * 0.5, area.x, right(area) - size);
    double y = clamp(bottom(gear) + 4, area.y, bottom(area) - size);
    BPPRect catalog = {x, y, size, size};
    BPPRect tenWin = {x, bottom(catalog) + 4, target, target};
    return (BPPShortcutsLayoutResult){true, wantTenWin && contains(area, tenWin), catalog, tenWin};
}

BPPFightHistoryLayoutResult BPPComputeFightHistoryLayout(BPPRect fightNorm, BPPRect bounds,
                                                         BPPEdgeInsets safe) {
    BPPRect fight, area;
    if (!geometry(fightNorm, bounds, safe, &fight, &area)) return (BPPFightHistoryLayoutResult){0};

    BPPRect frame = {right(fight) + 12, fight.y + fight.height * 0.5 - 22, 94, 44};
    if (!contains(area, frame)) frame.x = fight.x - 106;
    if (!contains(area, frame)) return (BPPFightHistoryLayoutResult){0};
    return (BPPFightHistoryLayoutResult){true, frame};
}
