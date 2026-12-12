#pragma once
#import "UnityRuntime.h"

// Called only by the existing Unity frame coordinator.
void BPPHistoryMenuTick(Object *menu, NSTimeInterval now, BOOL lowFrequency);
