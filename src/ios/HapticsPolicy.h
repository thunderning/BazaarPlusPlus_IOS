#pragma once
#include <stdbool.h>
#include <stdint.h>

// Logical cues share the upstream upgrade and soft-tick patterns.
typedef enum {
    HPNone, HPTick, HPConfirm, HPImpact, HPDrop, HPAcquire, HPHeavy, HPReject,
    HPUpgrade, HPLevelUp, HPCombatWin, HPCombatLoss, HPSlot, HPVictoryBanner, HPDefeatBanner
} HPCue;

typedef enum {
    HPSoftTick, HPButtonTap, HPEventSelect, HPCardDrop, HPCoinClink, HPReroll,
    HPUpgradeSpark, HPSoftReject, HPImpactWin, HPImpactLoss, HPVictory, HPDefeat, HPPatternCount
} HPPattern;

typedef enum { HPUnknown, HPPlayer, HPOpponent } HPCombatant;
typedef struct {
    uint64_t sequence, last, hover, quietUntil, focusAfter, lastFrame;
    unsigned priority, deaths, frameMask;
    HPCombatant loser;
    HPCue banner;
    unsigned remaining;
    bool animating, paused, levelActive, muted;
} HapticsPolicy;

HPPattern HPWave(HPCue cue);
void HPInterrupt(HapticsPolicy *p, bool muted);
HPCue HPInteraction(HapticsPolicy *p, HPCue cue, uint64_t now, bool domain);
HPCue HPFocus(HapticsPolicy *p, uint64_t now);
void HPQuickEnded(HapticsPolicy *p, uint64_t now);
HPCue HPLevelVisual(HapticsPolicy *p, bool ended, uint64_t now);
void HPResult(HapticsPolicy *p, HPCombatant winner, HPCombatant loser, bool draw);
void HPDeath(HapticsPolicy *p, HPCombatant dead);
void HPEndCombat(HapticsPolicy *p);
HPCue HPFlush(HapticsPolicy *p, uint64_t now, bool bannerAnimating, bool paused);
