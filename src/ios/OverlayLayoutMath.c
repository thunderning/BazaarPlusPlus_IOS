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

BPPLatencyLayout BPPComputeLatencyLayout(BPPRect gearNorm, bool inRun, BPPClockState clockState,
    BPPRect clockNorm, double currencyLeftNorm, BPPRect bounds, BPPEdgeInsets safe,
    BPPShortcutsLayoutResult shortcuts) {
    BPPRect gear, area, clock, unused;
    if (!geometry(gearNorm, bounds, safe, &gear, &area) || area.width < 160 || area.height < 136)
        return (BPPLatencyLayout){0};
    double edge, center = gear.y + gear.height / 2;
    if (!inRun) {
        edge = currencyLeftNorm > 0 && currencyLeftNorm <= 1
            ? fmin(gear.x, currencyLeftNorm * bounds.width) - 8 : gear.x - gear.width * 3.85;
    } else if (clockState == BPPClockVisible && clockNorm.x >= 0 &&
               geometry(clockNorm, bounds, safe, &clock, &unused)) {
        edge = fmin(gear.x, clock.x) - 8;
        double clockCenter = clock.y + clock.height / 2;
        if (fabs(clockCenter - center) <= gear.height) center = clockCenter;
    } else if (clockState == BPPClockHidden) {
        edge = gear.x - 8;
    } else {
        edge = gear.x - fmax(52, gear.width * 1.4) - 6;
    }
    // Keep the hit target fixed as the centered artwork scales with the gear.
    double iconSize = clamp(gear.height * .44, 18, 26);
    BPPRect hit = {fmin(edge + 4, right(area)) - 32, clamp(center - 16, area.y, bottom(area) - 32), 32, 32};
    if (shortcuts.valid && bottom(hit) > shortcuts.catalog.y && hit.y < bottom(shortcuts.catalog))
        hit.x = fmin(hit.x, shortcuts.catalog.x - hit.width);
    if (!contains(area, hit)) return (BPPLatencyLayout){0};
    double width = fmin(216, area.width), height = 119;
    double anchor = shortcuts.valid ? fmin(right(hit) - 4, shortcuts.catalog.x - 4) : right(hit) - 4;
    BPPRect card = {clamp(anchor - width, area.x, right(area) - width),
                    fmin(bottom(hit) + 8, bottom(area) - height), width, height};
    if (card.y < bottom(hit) || (shortcuts.valid && right(card) > shortcuts.catalog.x))
        return (BPPLatencyLayout){0};
    return (BPPLatencyLayout){true, hit, card, iconSize};
}
