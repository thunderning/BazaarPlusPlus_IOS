#import "UnityRuntime.h"
#include "PowerGovernorMath.h"

// UIKit and the frame coordinator both run on the main thread.
void BPPDisplayTouch(BOOL active);
void BPPDisplayCancelTouch(void);
void BPPDisplayTick(NSArray<NSValue *> *(*findAll)(ClassInfo *), double now,
                    BPPDisplayContext context, uintptr_t state);
