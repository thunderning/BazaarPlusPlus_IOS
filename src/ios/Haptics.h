#pragma once
#include "HapticsPolicy.h"

// Main thread only. No session configuration or audio playback.
typedef struct {
    bool supported, running, fallback;
} BPPHapticsHealth;

void BPPHapticsSetActive(bool active);
void BPPHapticsPlay(HPCue cue, bool prepare);
BPPHapticsHealth BPPHapticsGetHealth(void);
