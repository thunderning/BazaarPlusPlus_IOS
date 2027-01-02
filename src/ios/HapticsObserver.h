#pragma once
#import "GameFrameCoordinator.h"
#import "Haptics.h"

void BPPHapticsSilence(void);
void BPPHapticsTick(GameFrameSnapshot *frame);
void BPPHapticsActivate(BOOL foreground);
void BPPHapticsTouchBegan(void);
void BPPHapticsSetEnabled(BOOL enabled);
void BPPHapticsTap(HPCue cue);
unsigned BPPHapticsHookMask(void);
unsigned BPPHapticsListenerCount(void);
