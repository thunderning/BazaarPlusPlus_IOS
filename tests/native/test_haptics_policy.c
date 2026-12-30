#include "HapticsPolicy.h"
#include <assert.h>

int main(void) {
    const HPPattern expected[] = {HPSoftTick, HPButtonTap, HPEventSelect, HPCardDrop,
        HPCoinClink, HPReroll, HPSoftReject, HPUpgradeSpark, HPUpgradeSpark, HPImpactWin,
        HPImpactLoss, HPSoftTick, HPVictory, HPDefeat};
    for (int i = HPTick; i <= HPDefeatBanner; i++) assert(HPWave(i) == expected[i-1]);
    assert(HPWave(HPNone) == HPPatternCount && HPWave(-1) == HPPatternCount);
    HapticsPolicy p = {0};
    assert(HPInteraction(&p, HPTick, 0, false) == HPTick);
    assert(HPInteraction(&p, HPImpact, 1, true) == HPImpact);
    assert(!HPInteraction(&p, HPReject, 35, true) && p.sequence == 2);
    assert(HPInteraction(&p, HPReject, 36, true) == HPReject);
    assert(!HPInteraction(&p, HPImpact, 100, true));
    assert(HPLevelVisual(&p, false, 100) == HPLevelUp);
    HPFlush(&p, 110, false, false);
    assert(!HPLevelVisual(&p, false, 150));
    assert(!HPLevelVisual(&p, true, 150));
    assert(HPInteraction(&p, HPSlot, 150, false) == HPSlot);
    HPFlush(&p, 160, false, false);
    assert(!HPInteraction(&p, HPSlot, 229, false));
    assert(HPInteraction(&p, HPSlot, 230, false) == HPSlot);
    HPQuickEnded(&p, 240);
    HPFlush(&p, 250, false, false);
    assert(!HPFocus(&p, 289) && HPFocus(&p, 290) == HPTick);
    HPResult(&p, HPPlayer, HPOpponent, false);
    HPDeath(&p, HPPlayer);
    assert(!HPFlush(&p, 300, false, false));
    HPDeath(&p, HPOpponent);
    HPDeath(&p, HPOpponent);
    assert(HPFlush(&p, 320, false, false) == HPCombatWin);
    HPEndCombat(&p);
    assert(!HPInteraction(&p, HPHeavy, 619, true));
    assert(HPInteraction(&p, HPHeavy, 620, true) == HPHeavy);
    assert(!HPFlush(&p, 630, false, true));
    assert(!HPFlush(&p, 9000, false, false));
    assert(HPFlush(&p, 9010, true, false) == HPVictoryBanner);
    assert(!HPFlush(&p, 9020, true, false));
    HPResult(&p, HPOpponent, HPPlayer, false);
    HPDeath(&p, HPPlayer);
    assert(HPFlush(&p, 9500, false, false) == HPCombatLoss);
    assert(!HPFlush(&p, 15501, true, false));
    HPResult(&p, HPPlayer, HPOpponent, true);
    HPDeath(&p, HPOpponent);
    assert(!HPFlush(&p, 15600, false, false));
    HPResult(&p, HPPlayer, HPPlayer, false);
    assert(!p.loser);
    HPResult(&p, HPOpponent, HPPlayer, false);
    HPDeath(&p, HPPlayer);
    HPDeath(&p, HPOpponent);
    assert(!HPFlush(&p, 15700, false, false) && !p.loser);
    HPResult(&p, HPOpponent, HPPlayer, false);
    HPDeath(&p, HPPlayer);
    assert(HPFlush(&p, 15800, true, false) == HPDefeatBanner);
    HPResult(&p, HPPlayer, HPOpponent, false);
    HPDeath(&p, HPOpponent);
    HPInterrupt(&p, true); // replay, spectator, disabled or suspended
    assert(!HPFlush(&p, 16000, true, false) && !HPFocus(&p, 16000));
    HPResult(&p, HPPlayer, HPOpponent, false);
    HPInterrupt(&p, false);
    HPDeath(&p, HPOpponent);
    assert(!HPFlush(&p, 16100, true, false));
    assert(!HPInteraction(&p, HPCombatWin, 16200, true));
    return 0;
}
