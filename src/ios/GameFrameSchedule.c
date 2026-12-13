#include "GameFrameSchedule.h"

#include <math.h>
#include <string.h>

HistoryEntry HistoryPath(HistoryAccess access) {
    if (access.blocked || access.playing) return HistoryUnavailable;
    if (access.settingsOpen) return HistoryUnavailable;
    return access.inRun && access.fightMenuOpen ? HistoryFightMenu : HistoryUnavailable;
}

HistoryMenuAction HistoryMenuStep(HistoryMenuState *state, double now, bool open,
                                  bool mounted, bool current, bool tapped) {
    if (mounted && !current) {
        *state = (HistoryMenuState){0};
        return HistoryMenuDiscard;
    }
    // The game's pool animates only its own entries. Fade our sibling independently.
    float step = now > state->lastTick ? (float)((now - state->lastTick) / .25) : 0;
    if (!open || state->consumed) {
        *state = (HistoryMenuState){
            .lastTick = now,
            .alpha = mounted && state->alpha > step ? state->alpha - step : 0,
            .consumed = open && state->consumed,
        };
        return HistoryMenuHide;
    }
    if (mounted) {
        bool accepting = state->shown;
        state->lastTick = now;
        if (accepting) state->alpha += step;
        if (state->alpha > 1) state->alpha = 1;
        state->shown = true;
        if (state->releaseAt > 0 && now >= state->releaseAt) {
            state->consumed = true;
            return HistoryMenuOpen;
        }
        if (accepting && tapped && !state->releaseAt) {
            // A quick down/up can fit in one frame. Let the pressed graphic render first.
            state->releaseAt = now + .075;
            return HistoryMenuPress;
        }
        return HistoryMenuShow;
    }
    state->shown = false;
    if (now < state->retryAt) return HistoryMenuHide;
    state->retryAt = now + .25;
    return HistoryMenuMount;
}

void GameFrameSchedulerInit(GameFrameScheduler *s) {
    if (!s) return;
    memset(s, 0, sizeof(*s));
    s->transitionBackoff = 0.5;
}

GameFrameTickPlan GameFrameScheduleTick(GameFrameScheduler *s, double now, bool fromCanvas, bool canvasHooked) {
    GameFrameTickPlan plan = {false, false, false};
    if (!s) return plan;
    if (fromCanvas) {
        s->lastCanvasAt = now;
        plan.shouldRun = true;
        plan.isFallback = false;
        if (s->lastLowFreqAt <= 0.0 || (now - s->lastLowFreqAt) >= 0.10) {
            s->lastLowFreqAt = now;
            plan.isLowFreq = true;
        }
        return plan;
    }
    plan.isFallback = true;
    if (canvasHooked && s->lastCanvasAt > 0.0 && (now - s->lastCanvasAt) < 0.20) {
        return plan;
    }
    s->lastLowFreqAt = now;
    plan.shouldRun = true;
    plan.isLowFreq = true;
    return plan;
}

bool GameFrameScheduleCanScanTransitions(GameFrameScheduler *s, double now, uint64_t sceneHash,
                                         uintptr_t appStatePtr, bool staticTransitionActive) {
    if (!s) return false;
    bool reset = false;
    if (!s->hasTransitionState) {
        s->hasTransitionState = true;
        reset = true;
    } else if (sceneHash != s->lastSceneHash || appStatePtr != s->lastAppStatePtr ||
               (staticTransitionActive && !s->lastStaticTransitionActive)) {
        reset = true;
    }
    s->lastSceneHash = sceneHash;
    s->lastAppStatePtr = appStatePtr;
    s->lastStaticTransitionActive = staticTransitionActive;
    if (reset) {
        s->transitionBackoff = 0.5;
        s->nextTransitionScanAt = 0.0;
    }
    return now >= s->nextTransitionScanAt;
}

void GameFrameScheduleNoteTransitionScan(GameFrameScheduler *s, double now, bool anyMissing) {
    if (!s) return;
    if (anyMissing) {
        if (s->transitionBackoff < 0.5) s->transitionBackoff = 0.5;
        s->nextTransitionScanAt = now + s->transitionBackoff;
        s->transitionBackoff = fmin(4.0, s->transitionBackoff * 2.0);
    } else {
        s->transitionBackoff = 0.5;
        s->nextTransitionScanAt = now + 0.5;
    }
}

bool GameFrameScheduleShouldScanSettings(GameFrameScheduler *s, double now, bool isMounted,
                                         bool hasPopupManager, bool isSettingsOpen) {
    if (!s || isMounted) return false;
    if (hasPopupManager) {
        if (!isSettingsOpen) return false;
        if (now < s->nextSettingsScanAt) return false;
        s->nextSettingsScanAt = now + 0.5;
        return true;
    }
    if (now < s->nextSettingsScanAt) return false;
    s->nextSettingsScanAt = now + 5.0;
    return true;
}

bool GameFrameScheduleShouldReadVault(GameFrameScheduler *s, double now, bool appearing, bool hasVaultRect) {
    if (!s) return false;
    if (appearing) {
        s->nextVaultReadAt = now + 0.25;
        return true;
    }
    if (now < s->nextVaultReadAt) return false;
    s->nextVaultReadAt = now + (hasVaultRect ? 0.25 : 0.50);
    return true;
}

bool GameFrameScheduleShouldEnforceSpeed(GameFrameScheduler *s, double now, bool speedEventSubscribed, bool forceNow) {
    if (!s) return false;
    double interval = speedEventSubscribed ? 0.35 : 0.10;
    if (forceNow || now >= s->nextSpeedEnforceAt) {
        s->nextSpeedEnforceAt = now + interval;
        return true;
    }
    return false;
}

bool GameFrameScheduleShouldRefreshEncounterInventory(GameFrameScheduler *s, double now, bool inNonCombatRun,
                                                      bool tooltipActive, uintptr_t runPtr, uintptr_t statePtr) {
    if (!s || (!inNonCombatRun && !tooltipActive)) return false;
    double interval = tooltipActive ? 0.35 : 0.50;
    if (runPtr != s->lastInvRunPtr || statePtr != s->lastInvStatePtr ||
        s->lastInvRefreshAt <= 0.0 || (now - s->lastInvRefreshAt) >= interval) {
        s->lastInvRunPtr = runPtr;
        s->lastInvStatePtr = statePtr;
        s->lastInvRefreshAt = now;
        return true;
    }
    return false;
}

bool GameFrameScheduleShouldPrewarmEnchantments(bool enchantAlways, bool sceneEnchantDefault,
                                                bool inCombat, bool hasPopup, bool changing) {
    return (enchantAlways || sceneEnchantDefault) && !inCombat && !hasPopup && !changing;
}

void *GameFrameSelectSceneObject(const UnitySceneCandidate *candidates, size_t count) {
    if (!candidates || !count) return NULL;
    void *fallback = NULL;
    for (size_t i = 0; i < count; i++) {
        if (candidates[i].activeInHierarchy) return candidates[i].object;
        if (!fallback && candidates[i].hasGameObject) fallback = candidates[i].object;
    }
    return fallback;
}

uint64_t GameFrameHashCString(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    if (!s) return h;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        h ^= *p;
        h *= 1099511628211ULL;
    }
    return h;
}
