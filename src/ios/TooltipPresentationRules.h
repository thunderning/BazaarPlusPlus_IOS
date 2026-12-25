#pragma once

#include <stdbool.h>
#include <stdint.h>

static inline bool BPPTooltipNeedsNative(bool event, bool level, bool hasPassiveText) {
    return event && !level && !hasPassiveText;
}

static inline double BPPTooltipWaitDeadline(double deadline, double now) {
    return deadline > 0 ? deadline : now + 0.35;
}

static inline bool BPPTooltipWaitExpired(double deadline, double now) {
    return deadline > 0 && now >= deadline;
}

typedef enum {
    BPPDismissCancel,
    BPPDismissWait,
    BPPDismissSend
} BPPDismissAction;

static inline BPPDismissAction BPPTooltipDismissStep(double now, double until,
        uintptr_t dismissalTouch, uintptr_t currentTouch, bool sameTarget,
        bool selected, bool dragging, int touches) {
    if (until <= now || dismissalTouch != currentTouch || !sameTarget ||
        !selected || dragging || touches < 0) return BPPDismissCancel;
    return touches ? BPPDismissWait : BPPDismissSend;
}
