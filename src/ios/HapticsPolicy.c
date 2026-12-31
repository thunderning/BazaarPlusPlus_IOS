#include "HapticsPolicy.h"

HPPattern HPWave(HPCue cue) {
    static const HPPattern patterns[] = {
        HPPatternCount, HPSoftTick, HPButtonTap, HPEventSelect, HPCardDrop, HPCoinClink,
        HPReroll, HPSoftReject, HPUpgradeSpark, HPUpgradeSpark, HPImpactWin, HPImpactLoss,
        HPSoftTick, HPVictory, HPDefeat
    };
    return (unsigned)cue <= HPDefeatBanner ? patterns[cue] : HPPatternCount;
}

void HPInterrupt(HapticsPolicy *p, bool muted) {
    *p = (HapticsPolicy){.sequence = p->sequence + 1, .muted = muted};
}

static unsigned Priority(HPCue cue) {
    switch (cue) {
        case HPVictoryBanner: case HPDefeatBanner: return 6;
        case HPCombatWin: case HPCombatLoss: return 5;
        case HPAcquire: case HPHeavy: case HPUpgrade: case HPLevelUp: return 4;
        case HPImpact: case HPDrop: case HPReject: return 3;
        case HPConfirm: return 2;
        default: return 1;
    }
}

HPCue HPInteraction(HapticsPolicy *p, HPCue cue, uint64_t now, bool domain) {
    if (p->muted || HPWave(cue) == HPPatternCount || Priority(cue) >= 5) return HPNone;
    if (domain) ++p->sequence; // Even suppressed game events supersede their UI tap.
    unsigned bit = 1u << HPWave(cue);
    unsigned priority = Priority(cue);
    if (now < p->quietUntil || (p->frameMask & bit) ||
        (p->priority && now - p->last < 35 && priority <= p->priority) ||
        (cue == HPSlot && now < p->hover)) return HPNone;
    if (cue == HPSlot) p->hover = now + 80;
    p->frameMask |= bit;
    p->last = now;
    p->priority = priority;
    return cue;
}

HPCue HPFocus(HapticsPolicy *p, uint64_t now) {
    return now < p->focusAfter ? HPNone : HPInteraction(p, HPTick, now, false);
}

void HPQuickEnded(HapticsPolicy *p, uint64_t now) {
    p->focusAfter = now + 50;
}

HPCue HPLevelVisual(HapticsPolicy *p, bool ended, uint64_t now) {
    bool start = !ended && !p->levelActive && !p->muted;
    p->levelActive = !ended && !p->muted;
    return start ? HPInteraction(p, HPLevelUp, now, true) : HPNone;
}

void HPEndCombat(HapticsPolicy *p) {
    p->loser = HPUnknown;
    p->deaths = 0;
    // CombatEnded may precede the banner.
}

void HPResult(HapticsPolicy *p, HPCombatant winner, HPCombatant loser, bool draw) {
    HPEndCombat(p);
    p->banner = HPNone;
    p->remaining = 0;
    if (!p->muted && !draw && ((winner == HPPlayer && loser == HPOpponent) ||
        (winner == HPOpponent && loser == HPPlayer))) p->loser = loser;
}

void HPDeath(HapticsPolicy *p, HPCombatant dead) {
    if (!p->muted && p->loser && (dead == HPPlayer || dead == HPOpponent))
        p->deaths |= (unsigned)dead;
}

HPCue HPFlush(HapticsPolicy *p, uint64_t now, bool bannerAnimating, bool paused) {
    unsigned deaths = p->deaths;
    uint64_t delta = paused || p->paused || now < p->lastFrame ? 0 : now - p->lastFrame;
    bool started = bannerAnimating && !p->animating;
    p->frameMask = p->deaths = 0;
    p->animating = bannerAnimating;
    p->paused = paused;
    p->lastFrame = now;
    if (p->muted) return HPNone;
    HPCue cue = HPNone;
    if (deaths && deaths == (unsigned)p->loser) {
        bool won = p->loser == HPOpponent;
        cue = won ? HPCombatWin : HPCombatLoss;
        p->banner = won ? HPVictoryBanner : HPDefeatBanner;
        p->remaining = 6000;
        p->loser = HPUnknown;
    } else if (deaths == (HPPlayer | HPOpponent)) {
        p->loser = HPUnknown;
    } else if (p->banner) {
        if (delta > p->remaining) p->banner = HPNone;
        else p->remaining -= (unsigned)delta;
    }
    if (p->banner && started) {
        cue = p->banner; // Higher priority if both beats coincide.
        p->banner = HPNone;
    }
    if (cue) {
        p->quietUntil = now + 300;
        p->last = now;
        p->priority = Priority(cue);
    }
    return cue;
}
