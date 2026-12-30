#include "PowerGovernorMath.h"

int BPPRequestedFPS(int mode, double idle, BPPDisplayContext context) {
    switch (mode) {
        case BPPFixed30: return 30;
        case BPPAutoFPS:
            if (context == BPPPanel) return 30;
            return context != BPPProtected && idle > 3 ? 30 : 60;
        case BPPFixed60: return 60;
        default: return 0;
    }
}

bool BPPIdleDue(BPPIdleState *idle, double now, double touch, BPPDisplayContext context, uintptr_t state) {
    if (context != idle->context || state != idle->state || (context != BPPPanel && touch > idle->since)) {
        idle->since = context != idle->context || state != idle->state ? now : touch;
        idle->context = context;
        idle->state = state;
        idle->yielded = false;
    }
    if (context == BPPPanel) return now - idle->since >= 0.5;
    return context == BPPLobby && now - idle->since > 5;
}

int BPPIntervalRequest(BPPIdleState *idle, bool due, int fps, int current) {
    if (idle->ownsInterval && current != 2) {
        idle->ownsInterval = false;
        idle->yielded = true;
    }
    if (current < 1) return 0;
    if (!idle->ownsInterval && current > 1) idle->yielded = true;
    bool throttle = due && !idle->yielded && (fps > 30 || (idle->context == BPPPanel && fps == 30));
    if (idle->ownsInterval) return throttle ? 0 : 1;
    return throttle ? 2 : 0;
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

double BPPQualityRequest(BPPQualityOverride *saved, BPPQualityOption option, double current,
                         bool limited, bool priority, int scale, int linear) {
    bool active = option == BPPUpscaling ? scale < 100 : limited || priority;
    if (!active) {
        bool restore = saved->held && current == saved->written;
        saved->held = false;
        return restore ? saved->original : current;
    }
    double target = 0;
    switch (option) {
        case BPPUploadBuffer: target = current > 8 ? 8 : current; break;
        case BPPMipmapLimit: target = current < 1 ? 1 : current; break;
        case BPPUpscaling: target = linear; break;
        case BPPShadows: case BPPShadowDistance: case BPPSSAO: break;
    }
    if (target != current) {
        if (!saved->held) saved->original = current;
        saved->held = true;
        saved->written = target;
    }
    return target;
}
