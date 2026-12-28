#pragma once
#import "UnityRuntime.h"
#include "TooltipDockMath.h"

BPPTooltipPositionPreset BPPTooltipPreset(void);
void BPPSetTooltipPreset(BPPTooltipPositionPreset preset);
BPPTooltipPositionPreset BPPCycleTooltipPreset(void);
// Mobile position is committed once, after side selection in this canvas frame.
bool BPPTooltipStageEntrance(Object *controller, Object *rect, float showX, float offset);
void BPPTooltipDockBeforeRender(void);
void BPPTooltipDockTick(Object *parent, Object *primary, BOOL visible, double now);
const char *BPPTooltipDockHealthStatus(void);
