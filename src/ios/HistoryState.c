#include "HistoryState.h"

unsigned BPPHistoryObserve(BPPHistoryState *state, BPPHistoryPhase phase, int wins, int losses) {
    if (phase == BPPHistoryDetach) {
        *state = (BPPHistoryState){0};
        return 0;
    }
    if (phase == BPPHistoryInterrupted) {
        state->wins = state->losses = -1;
        return 0;
    }
    if (phase == BPPHistoryGap || phase == BPPHistoryReplay) return 0;
    if (phase == BPPHistoryEnd && (!state->active || wins < 0 || losses < 0 ||
        wins < state->wins || losses < state->losses)) return 0;
    unsigned actions = state->active ? 0 : BPPHistoryStart;
    state->active = true;
    if (phase == BPPHistoryPvp) {
        if (state->pending) return 0;
        state->pending = true;
        state->wins = wins;
        state->losses = losses;
        return actions | BPPHistoryBattle;
    }
    if (state->pending) {
        state->pending = false;
        if (state->wins >= 0 && state->losses >= 0) {
            if (wins - 1 == state->wins && losses == state->losses) actions |= BPPHistoryWon;
            if (losses - 1 == state->losses && wins == state->wins) actions |= BPPHistoryLost;
        }
    }
    if (wins >= 0 && losses >= 0) {
        state->wins = wins;
        state->losses = losses;
    }
    if (phase == BPPHistoryEnd) {
        *state = (BPPHistoryState){0};
        actions |= BPPHistoryFinish;
    }
    return actions;
}
