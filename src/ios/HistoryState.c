#include "HistoryState.h"
#include <string.h>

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

bool BPPHistoryContinues(bool sameRun, BPPHistoryProgress previous, BPPHistoryProgress current) {
    return sameRun && previous.hero && current.hero && *current.hero &&
        !strcmp(previous.hero, current.hero) && current.day >= previous.day &&
        (current.wins < 0 || current.wins >= previous.wins) &&
        (current.losses < 0 || current.losses >= previous.losses);
}

const char *BPPHistoryReplayBlock(bool transitioning, bool postcombat, bool replaying, bool active) {
    if (transitioning) return "transition";
    if (postcombat) return replaying ? "replaying" : "postcombat";
    if (active) return "active";
    return "missing";
}

bool BPPHistoryEdge(BPPHistoryEvidence *s, BPPBoundary event, BPPHistoryIdentity sample,
                    bool empty, double now, int day) {
    bool valid = sample.account && (empty != (sample.run != 0));
    bool sameAccount = valid && s->last.account == sample.account;
    bool same = sameAccount && s->last.run == sample.run;
    bool recent = now >= s->since && now - s->since <= 45;
    if (event == BPPBoundaryStart) {
        // A carry across a lobby needs the still-live, previously verified
        // binding, a return transition and progress beyond a new game's day.
        bool accept = same && sample.run && recent &&
            (s->fresh || (s->bound && s->lobby && s->returning && day > 1));
        *s = (BPPHistoryEvidence){.last = valid ? sample : (BPPHistoryIdentity){0}, .bound = accept};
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
        s->returning = true;
    }
    return false;
}
