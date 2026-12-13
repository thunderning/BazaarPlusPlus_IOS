#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef enum {
    BPPHistoryDetach, BPPHistoryInterrupted, BPPHistoryGap, BPPHistoryReplay, BPPHistoryPlay, BPPHistoryPvp, BPPHistoryEnd
} BPPHistoryPhase;

typedef enum {
    BPPHistoryStart = 1, BPPHistoryFinish = 2, BPPHistoryBattle = 4,
    BPPHistoryWon = 8, BPPHistoryLost = 16
} BPPHistoryAction;

typedef struct { bool active, pending, interrupted; int wins, losses; } BPPHistoryState;

unsigned BPPHistoryObserve(BPPHistoryState *state, BPPHistoryPhase phase, int wins, int losses);

bool BPPHistoryOpponent(bool distinct, const char *combatant);
bool BPPHistoryMetadata(const char *hero, const char *simHero);

typedef struct { const char *hero; int day, wins, losses; } BPPHistoryProgress;
bool BPPHistoryContinues(bool sameRun, BPPHistoryProgress previous, BPPHistoryProgress current);

// No saved battle has a verified playback source on this build.
const char *BPPHistoryReplayBlock(bool transitioning, bool postcombat, bool replaying, bool active);

// Local keyed digests only. A missing read differs from a verified null reference.
typedef struct { uint64_t run, account; } BPPHistoryIdentity;
typedef struct {
    BPPHistoryIdentity last;
    bool fresh, bound, lobby, returning, ambiguous;
    double since;
} BPPHistoryEvidence;
typedef enum { BPPBoundaryLobby, BPPBoundaryTransition, BPPBoundaryStart, BPPBoundaryEnd } BPPBoundary;
bool BPPHistoryEdge(BPPHistoryEvidence *state, BPPBoundary event, BPPHistoryIdentity sample,
                    bool empty, double now, int day);
