#include "HistoryState.h"
#include <string.h>

bool BPPHistoryNewPeak(const char *mode, int before, int after, int startPeak, int finalPeak) {
    return mode && !strcmp(mode, "Ranked") && before >= 0 && after > before &&
        after == finalPeak && (startPeak < 0 || finalPeak > startPeak);
}

bool BPPHistoryOpponent(bool distinct, const char *combatant) {
    return distinct && combatant && !strcmp(combatant, "Opponent");
}

bool BPPHistoryMetadata(const char *hero, const char *simHero) {
    static const char *const players[] = {
        "Pygmalien", "Vanessa", "Stelle", "Jules", "Dooley", "Mak", "Karnok", "Hero8", "TheDragons"
    };
    if (!hero || !simHero || strcmp(hero, simHero)) return false;
    for (unsigned i=0; i<sizeof(players)/sizeof(*players); i++)
        if (!strcmp(hero, players[i])) return true;
    return false;
}

unsigned BPPHistoryObserve(BPPHistoryState *state, BPPHistoryPhase phase, int wins, int losses) {
    if (phase == BPPHistoryDetach) {
        *state = (BPPHistoryState){0};
        return 0;
    }
    if (phase == BPPHistoryInterrupted) {
        state->interrupted = true;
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
        state->interrupted = false;
        state->wins = wins;
        state->losses = losses;
        return actions | BPPHistoryBattle;
    }
    if (state->pending && !state->interrupted && phase == BPPHistoryPlay &&
        (wins < 0 || losses < 0 || (wins == state->wins && losses == state->losses))) return 0;
    if (state->pending) {
        state->pending = false;
        if (!state->interrupted && state->wins >= 0 && state->losses >= 0 && wins >= 0 && losses >= 0) {
            if (wins - 1 == state->wins && losses == state->losses) actions |= BPPHistoryWon;
            if (losses - 1 == state->losses && wins == state->wins) actions |= BPPHistoryLost;
        }
    }
    state->interrupted = false;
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

unsigned BPPHistoryRecoveredResult(BPPHistoryProgress last, BPPHistoryProgress current) {
    if (last.day < 1 || current.day < last.day || current.day - last.day > 1 ||
        last.wins < 0 || last.losses < 0 || current.wins < 0 || current.losses < 0) return 0;
    if (current.wins - 1 == last.wins && current.losses == last.losses) return BPPHistoryWon;
    if (current.losses - 1 == last.losses && current.wins == last.wins) return BPPHistoryLost;
    return 0;
}

bool BPPHistoryContinues(bool sameRun, BPPHistoryProgress previous, BPPHistoryProgress current) {
    return sameRun && previous.hero && current.hero && *current.hero &&
        !strcmp(previous.hero, current.hero) && current.day >= previous.day &&
        (current.wins < 0 || current.wins >= previous.wins) &&
        (current.losses < 0 || current.losses >= previous.losses);
}

bool BPPHistoryEdge(BPPHistoryEvidence *s, BPPBoundary event, BPPHistoryIdentity sample,
                    bool empty, double now, int day) {
    bool valid = sample.account && (empty != (sample.run != 0));
    bool sameAccount = valid && s->last.account == sample.account;
    bool same = sameAccount && s->last.run == sample.run;
    bool recent = now >= s->since && now - s->since <= 45;
    if (event == BPPBoundaryStart) {
        // A carry across a lobby needs the still-live, previously verified
        // binding and a return transition, even on the first day.
        bool accept = same && sample.run && recent &&
            (s->fresh || (s->bound && s->lobby && s->returning && day >= 1));
        // A foreground gap can erase the edge while the cache still holds
        // the same run. Permit a lookup only, never a new binding on this path.
        bool returning = !accept && valid && sample.run && day > 1 && !s->ambiguous &&
            (!s->last.account || sameAccount) && (!s->last.run || same);
        *s = (BPPHistoryEvidence){.last = valid ? sample : (BPPHistoryIdentity){0},
                                  .bound = accept, .returning = returning};
        return accept;
    }
    if (!valid || event == BPPBoundaryEnd || !sameAccount) {
        *s = (BPPHistoryEvidence){.last = valid ? sample : (BPPHistoryIdentity){0}};
    } else if (!same) {
        bool conflict = sample.run && (s->fresh || s->ambiguous);
        *s = (BPPHistoryEvidence){.last = sample, .since = now,
            .ambiguous = conflict, .fresh = sample.run && !conflict && event == BPPBoundaryTransition};
    } else if (event == BPPBoundaryLobby) {
        s->fresh = s->returning = false;
        if (!s->lobby) s->since = now;
        s->lobby = true;
    } else if (s->lobby) {
        if (!s->returning) s->since = now;
        s->returning = true;
    }
    return false;
}
