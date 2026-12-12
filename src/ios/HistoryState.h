#pragma once
#include <stdbool.h>

typedef enum {
    BPPHistoryDetach, BPPHistoryInterrupted, BPPHistoryGap, BPPHistoryReplay, BPPHistoryPlay, BPPHistoryPvp, BPPHistoryEnd
} BPPHistoryPhase;

typedef enum {
    BPPHistoryStart = 1, BPPHistoryFinish = 2, BPPHistoryBattle = 4,
    BPPHistoryWon = 8, BPPHistoryLost = 16
} BPPHistoryAction;

typedef struct { bool active, pending; int wins, losses; } BPPHistoryState;

unsigned BPPHistoryObserve(BPPHistoryState *state, BPPHistoryPhase phase, int wins, int losses);
