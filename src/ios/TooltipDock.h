#pragma once
#import "UnityRuntime.h"
#include "TooltipDockMath.h"

BPPTooltipPositionPreset BPPTooltipPreset(void);
BPPTooltipPositionPreset BPPCycleTooltipPreset(void);
void BPPTooltipDockTick(Object *parent, Object *primary, BOOL visible, double now);
