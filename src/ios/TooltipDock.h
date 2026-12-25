#pragma once
#import "UnityRuntime.h"
#include "TooltipDockMath.h"

BPPTooltipPositionPreset BPPTooltipPreset(void);
void BPPSetTooltipPreset(BPPTooltipPositionPreset preset);
BPPTooltipPositionPreset BPPCycleTooltipPreset(void);
void BPPTooltipDockTick(Object *parent, Object *primary, BOOL visible, double now);
