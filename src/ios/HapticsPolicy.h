#pragma once
#include <stdbool.h>
#include <stdint.h>

// Logical cues share the upstream upgrade and soft-tick patterns.
typedef enum {
    HPNone, HPTick, HPConfirm, HPImpact, HPDrop, HPAcquire, HPHeavy, HPReject,
    HPUpgrade, HPLevelUp, HPCombatWin, HPCombatLoss, HPSlot, HPVictoryBanner, HPDefeatBanner,
    HPOpen, HPClose, HPLand, HPPortrait, HPDeal, HPReward, HPReveal, HPSlam, HPSkill,
    HPHit, HPTrigger, HPCritical, HPStormTick, HPCountdown, HPStorm, HPFlash, HPFusion,
    HPLevelBurst, HPFastTrigger, HPCueCount
} HPCue;

typedef enum {
    HPSoftTick, HPButtonTap, HPEventSelect, HPCardDrop, HPCoinClink, HPReroll,
    HPUpgradeSpark, HPSoftReject, HPImpactWin, HPImpactLoss, HPVictory, HPDefeat,
    HPStorageOpen, HPStorageClose, HPCardLand, HPBoardSlam, HPSkillSlam, HPHeavyHit, HPPatternCount
} HPPattern;

typedef enum { HPUnknown, HPPlayer, HPOpponent } HPCombatant;
typedef struct {
    uint64_t sequence, last, hover, quietUntil, focusAfter, lastFrame, nextMuteProbe;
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

enum { HPQueueCapacity = 12, DefaultPortraitAppearCooldownMs = 100 };
typedef struct {
    HPCue cue;
    double remaining;
    int32_t frame;
    uint64_t card;
    float scale, bias;
    uintptr_t guard;
    enum { HPAny, HPCarpet, HPStash } action;
} HPBeat;

typedef struct {
    HPBeat queue[HPQueueCapacity];
    unsigned count;
    int32_t frame;
    bool sampled, finished, stormStarted;
    uint64_t after[HPCueCount], lightAfter, waveStart[3];
    unsigned waveCount[3], nextCard;
    struct { uint64_t id, until; } recent[16];
} HPFrame;

bool HPNeedsTick(const HPFrame *f, HapticsPolicy *p, bool edges, uint64_t now);
void HPExpireReveals(HPFrame *f, int32_t currentFrame);
bool HPEnqueue(HPFrame *f, HPBeat beat);
void HPSuppressCard(HPFrame *f, uint64_t id, uint64_t until);
HPBeat HPAdvance(HPFrame *f, int32_t frame, double delta, uint64_t now,
                 bool combat, bool paused, bool outcome, bool blocked);
