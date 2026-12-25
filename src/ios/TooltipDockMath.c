#include "TooltipDockMath.h"
#include <math.h>

// Logical visibility can end before the animator has finished drawing the column.
BPPDockAction BPPTooltipFadeStep(BPPTooltipFade *fade, BPPDockTracking tracking, bool active, bool visible,
                                 bool bound, bool changed, float alpha, double now) {
    if (!active) return BPPDockClear;
    if (visible && bound && (fade->shown || changed || !fade->closing)) {
        *fade = (BPPTooltipFade){0};
        return BPPDockApply;
    }
    if (tracking == BPPDockUntracked || alpha <= .01f) return BPPDockClear;
    // A mirrored column must stay left until its last visible pixels fade.
    if (fade->complete && (tracking == BPPDockNative || !isfinite(alpha))) return BPPDockClear;
    if (!fade->closing || !fade->deadline) fade->deadline = now + .6;
    fade->closing = true;
    return now < fade->deadline ? BPPDockFreeze : BPPDockClear;
}

BPPTooltipPositionPreset BPPTooltipNextPreset(BPPTooltipPositionPreset p) {
    return p == BPPTooltipAuto ? BPPTooltipRight : p == BPPTooltipRight ? BPPTooltipLeft : BPPTooltipAuto;
}

double BPPTooltipRecent(BPPTooltipTap tap, double now) {
    return isfinite(tap.x) && tap.x > 0 && now >= tap.at && now - tap.at <= .25 ? tap.x : NAN;
}

double BPPTooltipSelectionX(double tap, double x, double w) {
    if (!isfinite(w) || !(x > 0 && x < w) || fabs(x - tap) > .12*w) return tap;
    return fabs(x - w/2) <= .015*w ? w/2 - 1 : x;
}

double BPPTooltipResolve(double opening, double anchor) {
    return isfinite(opening) ? opening : anchor;
}

double BPPTooltipBoardSelection(double locked, double opening, bool left, double w) {
    return BPPTooltipResolve(locked, BPPTooltipResolve(opening, left ? w : 0));
}

bool BPPTooltipDocksLeft(BPPTooltipPositionPreset p, double x, double w) {
    return p == BPPTooltipLeft || (p == BPPTooltipAuto && isfinite(w) && w > 0 && isfinite(x) && x >= w/2);
}

BPPDockReveal BPPDockBeginReveal(bool previous, bool wasLeft, bool left, double now) {
    bool switching = previous && wasLeft != left;
    return (BPPDockReveal){.deadline = now + .12, .switching = switching,
                           .fromRight = switching && left,
                           .pending = switching || (!previous && left)};
}

bool BPPDockConcealed(BPPDockReveal *r, bool positioned, double now) {
    if (!r->pending) return false;
    if (!positioned && now < r->deadline) return true;
    r->pending = false;
    if (positioned && r->switching) r->start = now;
    else r->switching = false;
    return false;
}

// Card-to-card transitions may only animate alpha. Supply the missing OutQuad
// travel on a side change, never on a same-side refresh.
double BPPDockSwitchSlide(BPPDockReveal r, double distance, double now) {
    if (r.pending || !r.switching || !(distance > 0)) return 0;
    double remaining = fmax(0, 1 - fmax(0, now - r.start) / .1);
    return distance * remaining * remaining;
}

bool BPPDockIncomingCard(const BPPDockReveal *r, bool visible, bool bound) {
    return r->fromRight && !r->exposed && visible && bound;
}

double BPPDockLeftTravel(BPPDockReveal *r, double now, double distance, double nativeSlide,
                         double managedSlide, bool hidden, bool closing) {
    if (closing) return nativeSlide;
    // No switch timer while GameEncounters is still preparing the masked item.
    // NAN denotes no staged entrance, distinct from a staged zero at rest.
    bool managed = isfinite(managedSlide);
    if (hidden && !r->exposed) return managed ? managedSlide : (r->fromRight ? 0 : nativeSlide);
    BPPDockConcealed(r,true,now);
    double travel = managed ? managedSlide : nativeSlide;
    if (r->fromRight) {
        // Never mirror the departing right card's tween. Choose one owner
        // on the first exposed frame, even if a late staged offset follows.
        if (!r->exposed) {
            r->start = now;
            if (managed && managedSlide > 0) r->switching = false;
        }
        if (r->switching) {
            travel = BPPDockSwitchSlide(*r,distance,now);
            if (travel <= .01) r->switching = false;
        } else if (!managed) {
            travel = 0;
        }
    }
    if (r->exposed) travel = fmin(r->travel,travel);
    r->exposed = true;
    return r->travel = travel;
}

double BPPDockNativeSlide(double anchoredX, double showX) {
    return isfinite(anchoredX) && isfinite(showX) ? fmax(0, anchoredX - showX) : 0;
}

double BPPDockReadSlide(double x, double showX, double lastWritten, double previous) {
    return fabs(x - lastWritten) < .01 ? previous : BPPDockNativeSlide(x, showX);
}

double BPPDockSlideX(double restX, double slide, bool left) {
    return restX + (left ? -slide : slide);
}

double BPPTooltipMirrorDelta(double w, double min, double max) {
    if (!isfinite(w) || w <= 0 || !isfinite(min) || !isfinite(max) || max <= min || min + max <= w) return 0;
    double delta = w - max - min;
    return fabs(delta) < 1 ? 0 : delta;
}

BPPTooltipProbes BPPTooltipSolveProbes(double ax, double ay, double bx, double by, double dx) {
    BPPTooltipProbes result = {0};
    if (!isfinite(ax) || !isfinite(ay) || !isfinite(bx) || !isfinite(by) || !isfinite(dx)) return result;
    double det = ax*by - bx*ay;
    if (fabs(det) > 1e-6 * (fabs(ax*by) + fabs(bx*ay) + 1)) {
        result.a = dx*by/det;
        result.b = -dx*ay/det;
    } else if (fabs(ax) >= fabs(bx) && fabs(ax) > 1e-6) {
        result.a = dx/ax;
    } else if (fabs(bx) > 1e-6) {
        result.b = dx/bx;
    }
    return isfinite(result.a) && isfinite(result.b) ? result : (BPPTooltipProbes){0};
}

double BPPTooltipDockInsetPixels(double leftEdge, double safe, double w, double low, double high) {
    if (!isfinite(leftEdge) || !isfinite(safe) || !isfinite(w) || w <= 0 || !isfinite(low) || !isfinite(high)) return 0;
    double floorEdge = fmax(fmax(0, safe), fmax(0, low)*w);
    double needed = floorEdge - leftEdge;
    double cap = fmax(fmax(0, high)*w, fmax(0, safe));
    return needed <= .5 ? 0 : fmin(needed, cap);
}

bool BPPTooltipClockReady(bool left, double x, double min, double max, double w) {
    return isfinite(w) && isfinite(x) && min >= 0 && max <= w && min < max &&
        (x < w/2) == left && (min + max < w) == left;
}

void BPPTooltipArm(BPPTooltipDockPace *p) {
    *p = (BPPTooltipDockPace){BPPTooltipSettleFrames, 0};
}

bool BPPTooltipAdvance(BPPTooltipDockPace *p, bool hooked) {
    if (p->settle) {
        p->settle--;
        return true;
    }
    if (!hooked) return true;
    if (++p->poll < BPPTooltipPollEveryFrames) return false;
    p->poll = 0;
    return true;
}

double BPPMonsterBoardOffset(double w, double safe, double right, double min, double max) {
    if (!isfinite(w) || !isfinite(safe) || !isfinite(min) || !isfinite(max) ||
        !(w > 12 + fmax(0, safe) && right > 0 && right < w && min < max)) return 0;
    return fmin(right + 12 - min, w - fmax(0, safe) - 12 - max);
}

bool BPPMonsterBoardIsLeftColumn(double w, double min, double max) {
    return isfinite(w) && max > min && max > 2 && min >= 0 && min + max < w;
}

bool BPPMonsterBoardShouldRestore(bool active, double missing) {
    return !active || !isfinite(missing) || missing > .6;
}

bool BPPMonsterBoardOwns(BPPMonsterBoardShift shift, double x) {
    return shift.active && fabs(x - shift.appliedX) < .01;
}

void BPPMonsterBoardMove(BPPMonsterBoardShift *s, double current, double next) {
    if (!isfinite(current) || !isfinite(next)) return;
    if (!BPPMonsterBoardOwns(*s, current)) s->homeX = current;
    s->appliedX = next;
    s->active = true;
}
