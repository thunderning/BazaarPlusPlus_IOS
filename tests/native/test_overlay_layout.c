#include "OverlayLayoutMath.h"
#include <assert.h>
#include <math.h>

static const BPPRect phone = {0, 0, 932, 430};
static const BPPEdgeInsets safe = {0, 59, 21, 59};
static const BPPRect vault = {0.75, 0.25, 0.0625, 0.25};
static const BPPRect gear = {0.125, 0.0625, 0.03125, 0.0625};
static const BPPRect fight = {0.25, 0.375, 0.125, 0.125};

static void exact(BPPRect r, double x, double y, double w, double h) {
    assert(r.x == x && r.y == y && r.width == w && r.height == h);
}

static BPPCombatClockLayoutResult checkLegacyClock(BPPRect norm) {
    BPPCombatClockLayoutResult clock = BPPComputeCombatClockLayout(norm, phone, safe);
    double y = norm.y * phone.height;
    double bottom = fmin(y + norm.height * phone.height + 4, phone.height - 6);
    double top = fmax(safe.top, fmin(y + 2, bottom - 92));
    double plaqueHeight = fmax(bottom - top, 78);
    assert(clock.valid && clock.frame.y == top);
    assert(clock.plaqueHeight == plaqueHeight);
    assert(clock.frame.height == fmax(plaqueHeight, phone.height - top));
    return clock;
}

static void baseline(void) {
    BPPCombatClockLayoutResult clock = checkLegacyClock(vault);
    assert(clock.plaqueHeight == 109.5);
    exact(clock.frame, 762.25, 109.5, 110.75, 320.5);
    // Saved replay uses a synthetic vault at the upper right.
    clock = checkLegacyClock((BPPRect){0.98, 0.02, 0.02, 0.22});
    exact(clock.frame, 777, 10.6, 96, 419.4);
    assert(fabs(clock.plaqueHeight - 96.6) < 1e-9);

    clock = checkLegacyClock((BPPRect){0.75, 0.875, 0.0625, 0.125});
    exact(clock.frame, 762.25, 332, 110.75, 98);
    assert(clock.plaqueHeight == 92 && clock.frame.y + clock.plaqueHeight == 424);

    BPPShortcutsLayoutResult buttons = BPPComputeShortcutsLayout(gear, phone, safe, 44, true);
    assert(buttons.valid && buttons.showTenWin);
    exact(buttons.catalog, 109.0625, 57.75, 44, 44);
    exact(buttons.tenWin, 109.0625, 105.75, 44, 44);
    assert(!BPPComputeShortcutsLayout(gear, phone, safe, 44, false).showTenWin);

    BPPFightHistoryLayoutResult history = BPPComputeFightHistoryLayout(fight, phone, safe);
    assert(history.visible);
    exact(history.frame, 361.5, 166.125, 94, 44);
    BPPRect edge = {0.875, fight.y, fight.width, fight.height};
    history = BPPComputeFightHistoryLayout(edge, phone, safe);
    assert(history.visible);
    exact(history.frame, 709.5, 166.125, 94, 44);
    assert(!BPPComputeFightHistoryLayout((BPPRect){0.1, 0.4, 0.8, 0.1}, phone, safe).visible);
    assert(!BPPComputeFightHistoryLayout((BPPRect){0.2, 0, 0.1, 0.01}, phone, safe).visible);
}

static void inside(BPPRect r, BPPRect bounds, BPPEdgeInsets insets) {
    assert(r.width > 0 && r.height > 0 && r.x >= insets.left && r.y >= insets.top);
    assert(r.x + r.width <= bounds.width - insets.right);
    assert(r.y + r.height <= bounds.height - insets.bottom);
}

static void device(BPPRect bounds, BPPEdgeInsets insets, bool tiny) {
    BPPRect corner = {0.96, 0.96, 0.04, 0.04};
    BPPCombatClockLayoutResult clock = BPPComputeCombatClockLayout(corner, bounds, insets);
    assert(clock.valid && clock.plaqueHeight > 0 && clock.plaqueHeight <= clock.frame.height);
    BPPEdgeInsets clockInsets = insets;
    clockInsets.bottom = 0;
    inside(clock.frame, bounds, clockInsets);
    assert(clock.frame.y + clock.plaqueHeight <= bounds.height - 6);
    assert(clock.frame.y + clock.frame.height == bounds.height);
    BPPShortcutsLayoutResult buttons = BPPComputeShortcutsLayout(corner, bounds, insets, 44, true);
    assert(buttons.valid && !buttons.showTenWin);
    inside(buttons.catalog, bounds, insets);
    buttons = BPPComputeShortcutsLayout(gear, bounds, insets, 44, true);
    assert(buttons.valid && buttons.showTenWin == !tiny);
    inside(buttons.catalog, bounds, insets);
    if (buttons.showTenWin) inside(buttons.tenWin, bounds, insets);
    BPPFightHistoryLayoutResult history = BPPComputeFightHistoryLayout(fight, bounds, insets);
    assert(history.visible == !tiny);
    if (history.visible) inside(history.frame, bounds, insets);
}

static void invalid(BPPRect anchor, BPPRect bounds, BPPEdgeInsets insets) {
    assert(!BPPComputeCombatClockLayout(anchor, bounds, insets).valid);
    assert(!BPPComputeShortcutsLayout(anchor, bounds, insets, 44, true).valid);
    assert(!BPPComputeFightHistoryLayout(anchor, bounds, insets).visible);
}

int main(void) {
    baseline();
    device((BPPRect){0, 0, 667, 375}, (BPPEdgeInsets){0}, false);
    device((BPPRect){0, 0, 844, 390}, (BPPEdgeInsets){0, 47, 21, 47}, false);
    device((BPPRect){0, 0, 1024, 768}, (BPPEdgeInsets){0, 0, 20, 0}, false);
    device(phone, (BPPEdgeInsets){200, 460, 210, 460}, true);
    device(phone, (BPPEdgeInsets){0, 460, 0, 460}, true);
    invalid((BPPRect){0}, phone, safe);
    invalid(gear, (BPPRect){0}, safe);
    invalid((BPPRect){NAN, 0, 1, 1}, phone, safe);
    invalid(gear, (BPPRect){0, 0, 100, INFINITY}, safe);
    invalid(gear, phone, (BPPEdgeInsets){NAN, 0, 0, 0});
    invalid(gear, phone, (BPPEdgeInsets){0, 466, 0, 466});
    assert(!BPPComputeShortcutsLayout(gear, phone, safe, NAN, true).valid);
    return 0;
}
