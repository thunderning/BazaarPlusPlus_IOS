#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool shouldRun;
    bool isLowFreq;
    bool isFallback;
} GameFrameTickPlan;

typedef struct {
    void *object;
    bool activeInHierarchy;
    bool hasGameObject;
} UnitySceneCandidate;

typedef struct {
    double lastCanvasAt;
    double lastLowFreqAt;
    uint64_t lastSceneHash;
    uintptr_t lastAppStatePtr;
    bool lastStaticTransitionActive;
    bool hasTransitionState;
    double transitionBackoff;
    double nextTransitionScanAt;
    double nextSettingsScanAt;
    double nextVaultReadAt;
    double nextSpeedEnforceAt;
    uintptr_t lastInvRunPtr;
    uintptr_t lastInvStatePtr;
    double lastInvRefreshAt;
} GameFrameScheduler;

typedef struct {
    double retryAt, lastTick, releaseAt;
    float alpha;
    bool shown, consumed;
} HistoryMenuState;

typedef enum {
    HistoryMenuHide, HistoryMenuMount, HistoryMenuShow, HistoryMenuPress, HistoryMenuOpen, HistoryMenuDiscard
} HistoryMenuAction;

typedef struct {
    bool settingsOpen, fightMenuOpen, inRun, playing, blocked;
} HistoryAccess;

typedef enum { HistoryUnavailable, HistorySettings, HistoryFightMenu } HistoryEntry;
HistoryEntry HistoryPath(HistoryAccess access);

HistoryMenuAction HistoryMenuStep(HistoryMenuState *state, double now, bool open,
                                  bool mounted, bool current, bool tapped);

void GameFrameSchedulerInit(GameFrameScheduler *s);

GameFrameTickPlan GameFrameScheduleTick(GameFrameScheduler *s, double now, bool fromCanvas, bool canvasHooked);

bool GameFrameScheduleCanScanTransitions(GameFrameScheduler *s, double now, uint64_t sceneHash,
                                         uintptr_t appStatePtr, bool staticTransitionActive);

void GameFrameScheduleNoteTransitionScan(GameFrameScheduler *s, double now, bool anyMissing);

bool GameFrameScheduleShouldScanSettings(GameFrameScheduler *s, double now, bool isMounted,
                                         bool hasPopupManager, bool isSettingsOpen);

bool GameFrameScheduleShouldReadVault(GameFrameScheduler *s, double now, bool appearing, bool hasVaultRect);

bool GameFrameScheduleShouldEnforceSpeed(GameFrameScheduler *s, double now, bool speedEventSubscribed, bool forceNow);

bool GameFrameScheduleShouldRefreshEncounterInventory(GameFrameScheduler *s, double now, bool inNonCombatRun,
                                                      bool tooltipActive, uintptr_t runPtr, uintptr_t statePtr);

bool GameFrameScheduleShouldPrewarmEnchantments(bool enchantAlways, bool sceneEnchantDefault,
                                                bool inCombat, bool hasPopup, bool changing);

void *GameFrameSelectSceneObject(const UnitySceneCandidate *candidates, size_t count);

uint64_t GameFrameHashCString(const char *s);

#ifdef __cplusplus
}
#endif
