#include "TooltipPresentationRules.h"
#include <assert.h>

int main(void) {
    assert(BPPTooltipNeedsNative(true, false, false));
    assert(!BPPTooltipNeedsNative(true, false, true));
    assert(!BPPTooltipNeedsNative(true, true, false));
    assert(!BPPTooltipNeedsNative(false, false, false));

    double deadline = BPPTooltipWaitDeadline(0, 10);
    assert(deadline == 10.35);
    assert(BPPTooltipWaitDeadline(deadline, 10.2) == deadline);
    assert(!BPPTooltipWaitExpired(deadline, 10.34));
    assert(BPPTooltipWaitExpired(deadline, 10.35));

    double until = 12;
    assert(BPPTooltipDismissStep(11, until, 7, 7, true, true, false, 1) == BPPDismissWait);
    assert(BPPTooltipDismissStep(11.1, until, 7, 7, true, true, false, 0) == BPPDismissSend);
    assert(BPPTooltipDismissStep(11.2, 0, 7, 7, true, true, false, 0) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(11.2, until, 7, 8, true, true, false, 0) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(11.2, until, 7, 7, false, true, false, 0) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(11.2, until, 7, 7, true, false, false, 0) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(11.2, until, 7, 7, true, true, true, 1) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(12, until, 7, 7, true, true, false, 0) == BPPDismissCancel);
    assert(BPPTooltipDismissStep(11, until, 7, 7, true, true, false, -1) == BPPDismissCancel);
}
