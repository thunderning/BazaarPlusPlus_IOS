#include "HapticsPolicy.h"
#include <assert.h>

#include <math.h>

static HPCue fire(HPFrame *f, HPCue cue, uint64_t now, bool combat) {
    assert(HPEnqueue(f, (HPBeat){.cue=cue}));
    return HPAdvance(f, f->frame+1, 16, now, combat, false, false, false).cue;
}

static void testWaves(void) {
    HPFrame f = {0};
    assert(fire(&f,HPPortrait,0,false) == HPPortrait);
    assert(!fire(&f,HPPortrait,99,false));
    assert(fire(&f,HPLand,99,false) == HPLand);
    assert(fire(&f,HPPortrait,100,false) == HPPortrait);
    assert(!fire(&f,HPLand,183,false));
    assert(fire(&f,HPReward,184,false) == HPReward);
    assert(fire(&f,HPPortrait,200,false) == HPPortrait);
    assert(!fire(&f,HPPortrait,300,false));
    for (int j=0;j<4;j++) assert(fire(&f,HPLand,310+j*85,false) == HPLand);
    assert(!fire(&f,HPLand,1499,false));
    assert(fire(&f,HPPortrait,1500,false) == HPPortrait);
    assert(fire(&f,HPLand,1599,false) == HPLand);
    f = (HPFrame){0};
    assert(HPEnqueue(&f,(HPBeat){.cue=HPDeal,.card=100}));
    assert(HPAdvance(&f,1,0,0,false,false,false,false).cue==HPDeal);
    for (int j=0;j<2;j++) {
        assert(HPEnqueue(&f,(HPBeat){.cue=HPLand,.card=100}));
        assert(HPAdvance(&f,2+j,0,259+j,false,false,false,false).cue==(j ? HPLand : HPNone));
    }
    HPSuppressCard(&f,101,1300);
    assert(HPEnqueue(&f,(HPBeat){.cue=HPReveal,.card=101,.remaining=120}));
    assert(!HPAdvance(&f,4,120,1000,false,false,false,false).cue);
}

static void testMuteProbe(void) {
    HPFrame f = {0};
    HapticsPolicy p = {.muted=true};
    assert(HPNeedsTick(&f,&p,false,0)); // initial safety check
    for (uint64_t t=1; t<500; t++) assert(!HPNeedsTick(&f,&p,false,t));
    assert(HPNeedsTick(&f,&p,false,500));
    assert(!HPNeedsTick(&f,&p,false,501));
    assert(HPNeedsTick(&f,&p,true,510)); // edge bypasses deadline
    HPInterrupt(&p,false);
    assert(HPInteraction(&p,HPTick,511,false)==HPTick);
    HPFlush(&p,512,false,false);
    for (uint64_t t=513; t<=1513; t++) assert(!HPNeedsTick(&f,&p,false,t));
    HPInterrupt(&p,true);
    assert(HPNeedsTick(&f,&p,false,1514));
    assert(!HPNeedsTick(&f,&p,false,2013));
    assert(HPNeedsTick(&f,&p,false,2014)); // connection recovered without an edge
    HPInterrupt(&p,false);
    assert(!p.muted && !HPNeedsTick(&f,&p,false,2015));
}

static void testRevealStateChange(void) {
    HPFrame f = {0};
    assert(HPEnqueue(&f,(HPBeat){.cue=HPReveal,.frame=8,.remaining=120,.card=1}));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPReveal,.frame=9,.remaining=120,.card=2}));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPSlam,.frame=8,.remaining=400}));
    HPExpireReveals(&f,9);
    assert(!HPAdvance(&f,9,120,120,false,false,false,false).cue && f.count==2);
    assert(HPAdvance(&f,10,120,240,false,false,false,false).card==2);
    assert(HPAdvance(&f,11,160,400,false,false,false,false).cue==HPSlam);
}

static void testFrames(void) {
    HPFrame f = {0};
    HapticsPolicy p = {0};
    assert(!HPNeedsTick(&f,&p,false,0) && HPNeedsTick(&f,&p,true,0));
    p.deaths = 1;
    assert(HPNeedsTick(&f,&p,false,0));
    p.deaths = 0;
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPNone}));
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPCueCount}));
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPSlam,.remaining=NAN}));
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPSlam,.remaining=-1}));
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPSlam,.scale=INFINITY}));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPSlam,.remaining=667,.frame=10}));
    assert(HPNeedsTick(&f,&p,false,0));
    assert(!HPAdvance(&f,10,300,0,false,false,false,false).cue);
    assert(!HPAdvance(&f,11,999,500,false,false,false,false).cue);
    assert(!HPAdvance(&f,11,200,600,false,false,false,false).cue);
    assert(!HPAdvance(&f,12,200,800,false,true,false,false).cue);
    assert(!HPAdvance(&f,13,NAN,900,false,false,false,false).cue);
    assert(f.queue[0].remaining==167);
    assert(HPAdvance(&f,14,167,1100,false,false,false,false).cue==HPSlam);
    assert(!HPNeedsTick(&f,&p,false,1100));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPLevelBurst,.remaining=1417}));
    assert(!HPAdvance(&f,15,1,1111,true,false,false,false).cue && !f.count);
    for (int j=1;j<=HPQueueCapacity;j++)
        assert(HPEnqueue(&f,(HPBeat){.cue=HPHit,.remaining=j}));
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPSlam}));
    assert(!HPAdvance(&f,16,10,1122,true,false,true,false).cue && !f.count);
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPHit}));
}

static void testBattle(void) {
    HPFrame f = {0};
    assert(HPEnqueue(&f,(HPBeat){.cue=HPTrigger}));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPStormTick}));
    assert(fire(&f,HPCritical,0,true)==HPCritical);
    assert(!fire(&f,HPTrigger,119,true));
    assert(fire(&f,HPTrigger,120,true)==HPTrigger);
    assert(!fire(&f,HPCritical,219,true));
    assert(fire(&f,HPCritical,220,true)==HPCritical);
    assert(!fire(&f,HPFastTrigger,419,true));
    assert(fire(&f,HPFastTrigger,420,true)==HPFastTrigger);
    assert(fire(&f,HPStormTick,540,true)==HPStormTick);
    assert(!fire(&f,HPStormTick,989,true));
    assert(fire(&f,HPStormTick,990,true)==HPStormTick);
    assert(HPEnqueue(&f,(HPBeat){.cue=HPCountdown}));
    assert(HPEnqueue(&f,(HPBeat){.cue=HPStorm}));
    assert(fire(&f,HPHit,1000,true)==HPHit && f.count==1);
    assert(HPAdvance(&f,20,16,1016,true,false,false,false).cue==HPStorm);
    assert(!HPEnqueue(&f,(HPBeat){.cue=HPCountdown}));
    assert(!fire(&f,HPHit,1349,true));
    assert(fire(&f,HPHit,1350,true)==HPHit);
    f = (HPFrame){0};
    assert(HPEnqueue(&f,(HPBeat){.cue=HPCountdown}));
    assert(!HPAdvance(&f,30,500,1850,true,false,false,true).cue);
    assert(!HPAdvance(&f,31,101,1951,true,false,false,false).cue && !f.count);
}

int main(void) {
    testWaves();
    testMuteProbe();
    testRevealStateChange();
    testFrames();
    testBattle();
    for (int j = HPOpen; j < HPCueCount; j++) assert(HPWave(j) < HPPatternCount);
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
