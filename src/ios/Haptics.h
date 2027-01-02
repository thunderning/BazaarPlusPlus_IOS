#pragma once
#include "HapticsPolicy.h"

// Main thread only. No session configuration or audio playback.
typedef struct {
    bool supported, running, fallback;
} BPPHapticsHealth;

void BPPHapticsRegisterLifecycle(void);
void BPPHapticsSetActive(bool active);
void BPPHapticsCancelPlaying(void);
void BPPHapticsPlay(HPCue cue, bool prepare);
void BPPHapticsBeat(HPBeat beat, bool prepare);
BPPHapticsHealth BPPHapticsGetHealth(void);
