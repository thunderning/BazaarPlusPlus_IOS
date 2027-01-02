#include "HapticsPolicy.h"
#include <math.h>

HPPattern HPWave(HPCue cue) {
    static const HPPattern patterns[] = {
        HPPatternCount, HPSoftTick, HPButtonTap, HPEventSelect, HPCardDrop, HPCoinClink,
        HPReroll, HPSoftReject, HPUpgradeSpark, HPUpgradeSpark, HPImpactWin, HPImpactLoss,
        HPSoftTick, HPVictory, HPDefeat,
        HPStorageOpen, HPStorageClose, HPCardLand, HPCardLand, HPCardLand, HPCardLand,
        HPCardLand, HPBoardSlam, HPSkillSlam, HPHeavyHit, HPSoftTick, HPCardDrop,
        HPCardLand, HPSoftReject, HPBoardSlam, HPCardDrop, HPUpgradeSpark, HPUpgradeSpark, HPSoftTick
    };
    _Static_assert(sizeof(patterns)/sizeof(patterns[0]) == HPCueCount, "missing haptic waveform");
    return (unsigned)cue < HPCueCount ? patterns[cue] : HPPatternCount;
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
    if (cue > HPDefeatBanner || p->muted || HPWave(cue) == HPPatternCount || Priority(cue) >= 5) return HPNone;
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

static bool Battle(HPCue cue) {
    return (cue >= HPHit && cue <= HPStorm) || cue == HPFastTrigger;
}

static int Rank(HPCue cue) {
    switch (cue) {
        case HPHit: return 10;
        case HPStorm: return 9;
        case HPCritical: return 8;
        case HPCountdown: return 7;
        case HPStormTick: return 6;
        case HPTrigger: case HPFastTrigger: return 5;
        case HPFusion: case HPLevelBurst: case HPSkill: case HPSlam: return 4;
        case HPPortrait: return 3;
        case HPReveal: case HPDeal: case HPLand: case HPReward: return 1;
        default: return 2;
    }
}

bool HPNeedsTick(const HPFrame *f, HapticsPolicy *p, bool edges, uint64_t now) {
    bool hasFrameWork = f->count || p->banner || p->deaths || p->frameMask || p->animating;
    bool needsEdgeChecks = edges || p->levelActive;
    if (!hasFrameWork && !needsEdgeChecks && (!p->muted || now < p->nextMuteProbe)) return false;
    if (p->muted) p->nextMuteProbe = now + 500;
    return true;
}

void HPExpireReveals(HPFrame *f, int32_t currentFrame) {
    // New-state callbacks may enqueue before the first render of that state.
    // HPAdvance compacts cancelled entries and the caller releases their handles.
    for (unsigned i = 0; i < f->count; i++) {
        HPBeat *b = &f->queue[i];
        if (b->cue == HPReveal && b->frame != currentFrame) b->cue = HPNone;
    }
}

bool HPEnqueue(HPFrame *f, HPBeat b) {
    if (b.cue <= HPNone || b.cue >= HPCueCount || !isfinite(b.remaining) ||
        b.remaining < 0 || b.remaining > 2000 || !isfinite(b.scale) || !isfinite(b.bias) ||
        (f->finished && Battle(b.cue))) return false;
    if (b.scale <= 0) b.scale = 1;
    if (b.cue == HPCountdown && f->stormStarted) return false;
    for (unsigned i = 0; i < f->count; i++) {
        HPBeat *old = &f->queue[i];
        if (old->cue != b.cue || old->remaining != b.remaining || old->guard || b.guard ||
            old->card != b.card) continue;
        if (b.scale > old->scale) *old = b;
        return true;
    }
    if (f->count == HPQueueCapacity) return false;
    if (b.cue == HPStorm) f->stormStarted = true;
    f->queue[f->count++] = b;
    return true;
}

void HPSuppressCard(HPFrame *f, uint64_t id, uint64_t until) {
    if (!id) return;
    unsigned i = 0;
    while (i < 16 && f->recent[i].id != id) i++;
    if (i == 16) i = f->nextCard++ % 16;
    if (f->recent[i].id != id || f->recent[i].until < until) {
        f->recent[i].id = id;
        f->recent[i].until = until;
    }
}

static int Wave(HPCue cue) {
    if (cue == HPPortrait) return 1;
    if (cue == HPDeal) return 2;
    return cue == HPLand || cue == HPReward || cue == HPReveal ? 0 : -1;
}

static bool Ready(HPFrame *f, HPBeat b, uint64_t now) {
    if (now < f->after[b.cue]) return false;
    if ((b.cue == HPTrigger || b.cue == HPFastTrigger || b.cue == HPStormTick) &&
        now < f->lightAfter) return false;
    int wave = Wave(b.cue);
    if (wave < 0) return true;
    if (b.card) for (unsigned j = 0; j < 16; j++)
        if (f->recent[j].id == b.card && now < f->recent[j].until) return false;
    if (now - f->waveStart[wave] >= 1500) f->waveCount[wave] = 0;
    return f->waveCount[wave] < (wave == 1 ? 3u : 6u);
}

// Cooldowns use monotonic time. Delayed beats advance only on new Unity frames.
// The caller owns the GC handles and releases them after queue compaction.
HPBeat HPAdvance(HPFrame *f, int32_t frame, double delta, uint64_t now,
                 bool combat, bool paused, bool outcome, bool blocked) {
    HPBeat best = {0};
    if (outcome) f->finished = true;
    if (f->sampled && f->frame == frame && !outcome) return best;
    f->sampled = true;
    f->frame = frame;
    if (!isfinite(delta) || delta < 0 || paused) delta = 0;
    if (delta > 500) delta = 500;
    unsigned keep = 0;
    HPBeat storm = {0};
    for (unsigned i = 0; i < f->count; i++) {
        HPBeat b = f->queue[i];
        if (!b.cue || Battle(b.cue) != combat || (combat && f->finished)) continue;
        if (b.frame != frame) b.remaining -= delta;
        if (b.remaining > .0001 || paused) {
            f->queue[keep++] = b;
            continue;
        }
        if (b.cue == HPStorm || b.cue == HPCountdown) {
            if (b.remaining < -600) continue;
            if (!storm.cue || b.cue == HPStorm) storm = b;
        }
        if (!Ready(f, b, now)) continue;
        if (!best.cue || Rank(b.cue) > Rank(best.cue) ||
            (Rank(b.cue) == Rank(best.cue) && b.scale > best.scale)) best = b;
    }
    // Sandstorm edges can wait behind an impact, but never replay after the window.
    if (storm.cue && (blocked || best.cue != storm.cue)) f->queue[keep++] = storm;
    f->count = keep;
    if (!best.cue || blocked) return (HPBeat){0};
    static const unsigned cooldown[HPCueCount] = {
        [HPPortrait] = DefaultPortraitAppearCooldownMs, [HPDeal] = 85,
        [HPFusion] = 450, [HPFlash] = 180, [HPSlam] = 300, [HPHit] = 350,
        [HPLevelBurst] = 2000, [HPCritical] = 220, [HPStormTick] = 450
    };
    f->after[best.cue] = now + cooldown[best.cue];
    if (best.cue == HPTrigger || best.cue == HPFastTrigger) {
        f->after[HPTrigger] = now + 190;
        f->after[HPFastTrigger] = now + 300;
    }
    if (best.cue == HPTrigger || best.cue == HPFastTrigger ||
        best.cue == HPStormTick || best.cue == HPCritical) f->lightAfter = now + 120;
    int wave = Wave(best.cue);
    if (wave >= 0) {
        static const float fade[] = {1, .90f, .82f, .75f, .68f, .62f};
        if (!f->waveCount[wave]) f->waveStart[wave] = now;
        best.scale *= fade[f->waveCount[wave]++];
        if (!wave) f->after[HPLand] = f->after[HPReward] = f->after[HPReveal] = now + 85;
        HPSuppressCard(f, best.card, now + (best.cue == HPDeal ? 260 : 800));
    }
    return best;
}
