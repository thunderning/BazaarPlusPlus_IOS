#include "PowerGovernorMath.h"

int BPPRequestedFPS(int mode, double idle, BPPDisplayContext context) {
    switch (mode) {
        case BPPFixed30: return 30;
        case BPPAutoFPS: return context != BPPProtected && idle > 3 ? 30 : 60;
        case BPPFixed60: return 60;
        default: return 0;
    }
}

bool BPPIdleDue(BPPIdleState *idle, double now, double touch, BPPDisplayContext context, uintptr_t state) {
    if (context != idle->context || state != idle->state || touch > idle->since) {
        idle->since = context != idle->context || state != idle->state ? now : touch;
        idle->context = context;
        idle->state = state;
        idle->yielded = false;
    }
    return (context == BPPLobby || context == BPPPanel) && now - idle->since > 5;
}

int BPPIntervalRequest(BPPIdleState *idle, bool due, int fps, int current) {
    if (current < 1) return 0;
    if (idle->ownsInterval && current != 2) {
        idle->ownsInterval = false;
        idle->yielded = true;
    }
    if (idle->ownsInterval) return due && fps > 30 ? 0 : 1;
    if (current > 1) idle->yielded = true;
    return due && fps > 30 && !idle->yielded ? 2 : 0;
}

int BPPSampleRequest(BPPSampleOverride *saved, bool limited, int current, int minimum) {
    // Drop ownership if the game has replaced our value.
    if (current != minimum) saved->held = false;
    if (limited && current > minimum) {
        saved->original = current;
        return minimum;
    }
    return !limited && saved->held ? saved->original : current;
}
