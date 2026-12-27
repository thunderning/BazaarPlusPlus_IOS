#include "../../src/ios/NativeReplayGate.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>

int main(void) {
    NRHandoff handoff=NRHistory;
    assert(NRBeginCover(&handoff) && !NRBeginCover(&handoff));
    assert(!NRTransfer(&handoff,NRLoadScreen,NRNo,NRYes));
    assert(!NRTransfer(&handoff,NRManagers,NRYes,NRYes));
    assert(!NRTransfer(&handoff,NRManagers,NRUnknown,NRYes));
    assert(!NRTransfer(&handoff,NRManagers,NRNo,NRUnknown));
    assert(NRRestoreCover(&handoff) && !NRRestoreCover(&handoff));
    assert(!NRTransfer(&handoff,NRManagers,NRNo,NRYes));
    assert(NRBeginCover(&handoff));
    assert(NRTransfer(&handoff,NRManagers,NRNo,NRYes));
    assert(!NRTransfer(&handoff,NRBoard,NRNo,NRYes));
    assert(!NRRestoreCover(&handoff) && !NRBeginCover(&handoff));
    NRPlayFacts f={.supported=true,.validRow=true,.fresh=true,.menu=true,.stable=true,
        .emptyState=true,.runtime=true,.transition=NRNo,.combat=NRNo,.resume=NRNo,
        .sync=NRNo,.waiting=NRNo};
    assert(NRPlayRejection(f)==NRAllowed);
#define CHECK(field,value,reason) do { NRPlayFacts copy=f; copy.field=value; \
    assert(NRPlayRejection(copy)==reason); } while(0)
    CHECK(supported,false,NRVersion);
    assert(strstr(NRDenialMessage(NRVersion),"1.0.10 (13334)"));
    assert(strstr(NRDenialMessage(NRVersion),"1.0.14 (13629)"));
    assert(strstr(NRDenialMessage(NRVersion),"1.0.15 (13671)"));
    CHECK(validRow,false,NRInvalidRow);
    CHECK(busy,true,NRBusy);
    CHECK(fresh,false,NRStale);
    CHECK(menu,false,NRNotMenu);
    CHECK(stable,false,NRUnstable);
    CHECK(replay,true,NRReplay);
    CHECK(inRun,true,NRInRun);
    CHECK(runtime,false,NRUnavailable);
    CHECK(emptyState,false,NRState);
    CHECK(transition,NRYes,NRUnstable);
    CHECK(transition,NRUnknown,NRUnknownTransition);
    CHECK(combat,NRYes,NRInRun);
    CHECK(combat,NRUnknown,NRUnknownCombat);
    CHECK(resume,NRYes,NRAllowed);
    CHECK(resume,NRUnknown,NRAllowed);
    CHECK(sync,NRYes,NRSync);
    CHECK(sync,NRUnknown,NRUnknownSync);
    CHECK(waiting,NRYes,NRWaiting);
    CHECK(waiting,NRUnknown,NRUnknownWaiting);
    NRMenuSamples samples={0};
    assert(!NRMenuStable(&samples,10));
    NRMenuObserve(&samples,10,true);
    NRMenuObserve(&samples,10.3,true);
    assert(!NRMenuStable(&samples,10.4));
    NRMenuObserve(&samples,10.5,true);
    assert(NRMenuStable(&samples,10.5));
    assert(!NRMenuStable(&samples,11));
    NRMenuObserve(&samples,11,true);
    assert(!NRMenuStable(&samples,11));
    NRMenuObserve(&samples,11.3,false);
    NRMenuObserve(&samples,11.6,true);
    assert(!NRMenuStable(&samples,11.6));
    for (int i=NRVersion;i<=NRException;i++) assert(*NRDenialMessage((NRDenial)i));
    char dir[]="gate-XXXXXX";
    assert(mkdtemp(dir) && !chdir(dir));
    assert(!NRLogDenial(NULL,NRBusy,0,0));
    assert(NRLogDenial("private-account-placeholder",NRSync,12,31));
    assert(NRLogDenial("private-account-placeholder",NRAllowed,4,9));
    FILE *log=fopen("private-account-placeholder","r");
    char line[256]; long long stamp; int end=0;
    assert(log && fgets(line,sizeof line,log));
    assert(sscanf(line,"%lld gate=sync gate_ms=12 total_ms=31 exit=refused%n",&stamp,&end)==1 && end>0 && !strcmp(line+end,"\n"));
    assert(!strstr(line,"private") && strstr(line,"gate=sync gate_ms=12 total_ms=31 exit=refused\n"));
    assert(fgets(line,sizeof line,log) && strstr(line,"gate=ready "));
    assert(!fgets(line,sizeof line,log));
    fclose(log);
    assert(!unlink("private-account-placeholder") && !chdir("..") && !rmdir(dir));
    assert(NRLobbyScene==2 && NRGameScene==0 && NRGameplayLoading==10);
    assert(NRIdleState(false,true,NRNo,NRNo));
    assert(!NRIdleState(false,true,NRUnknown,NRNo));
    assert(!NRIdleState(false,true,NRNo,NRYes));
    assert(!NRIdleState(false,false,NRNo,NRNo));
    assert(NRIdleState(true,false,NRYes,NRYes));
    NRSession session={0};
    assert(!NRGuarded(&session) && !NRStop(&session,1));
    assert(NRStart(&session,1) && !NRStart(&session,2));
    assert(NRGuarded(&session) && !NRCanReplay(&session));
    assert(!NRExpired(&session,30) && NRExpired(&session,31));
    assert(NRStop(&session,31) && !NRStop(&session,32));
    assert(!NRRecover(&session,32,false) && NRRecover(&session,33,true));
    assert(NRStart(&session,35));
    NRMove(&session,NRLoadGame,36);
    assert(NRExpired(&session,96) && NRStop(&session,96));
    assert(!NRRecover(&session,156,false) && session.phase==NRStranded);
    assert(NRGuarded(&session) && !NRStart(&session,157));
    assert(NRRecover(&session,158,true) && !NRGuarded(&session));
    assert(NRStart(&session,159));
    NRMove(&session,NRPlaying,160);
    assert(!NRCanReplay(&session) && !NRExpired(&session,999));
    NRMove(&session,NRFinished,999);
    assert(NRCanReplay(&session));
    NRMove(&session,NRStarting,1000);
    assert(!NRCanReplay(&session) && NRExpired(&session,1030));
    assert(NRStop(&session,1030) && NRRecover(&session,1032,true));
    for (int phase=NRIdle;phase<=NRStranded;phase++) {
        NRMove(&session,(NRPhase)phase,0);
        NRControls controls=NRFallbackControls(session.phase,(NRControls){0});
        assert(controls.replay==(phase==NRFinished));
        assert(controls.exit==(phase==NRFinished));
        controls=NRFallbackControls(session.phase,(NRControls){.replay=true,.exit=true});
        assert(!controls.replay && !controls.exit);
        assert(NRGuarded(&session)==(phase!=NRIdle));
        assert(NRReducedFrame(session.phase)==(phase>=NRLoadScreen && phase<=NRFinished));
    }
    NRControls controls=NRFallbackControls(NRFinished,(NRControls){.replay=true});
    assert(!controls.replay && controls.exit);
    controls=NRFallbackControls(NRFinished,(NRControls){.exit=true});
    assert(controls.replay && !controls.exit);
    NRPlaybackWatch watch={0};
    NRPlaybackProgress progress={0};
    for (int i=1;i<=400;i++) {
        progress.frames=(unsigned)i;
        assert(!NRPlaybackOverdue(&watch,i*0.5,progress,5000));
    }
    progress.resumablePause=true;
    for (int i=401;i<=2000;i++) {
        assert(!NRPlaybackOverdue(&watch,i*0.5,progress,5000));
        assert(!NRFallbackControls(NRPlaying,(NRControls){0}).exit);
    }
    progress.resumablePause=false;
    for (int i=2001;i<2060;i++) assert(!NRPlaybackOverdue(&watch,i*0.5,progress,5000));
    assert(NRPlaybackOverdue(&watch,1030,progress,5000));
    watch=(NRPlaybackWatch){0};
    progress=(NRPlaybackProgress){0};
    for (int i=1;i<=200;i++) assert(!NRPlaybackOverdue(&watch,i*0.5,progress,100));
    assert(NRPlaybackOverdue(&watch,100.5,progress,100));
    watch=(NRPlaybackWatch){0};
    assert(!NRPlaybackOverdue(&watch,1,progress,100));
    assert(!NRPlaybackOverdue(&watch,1000,progress,100));
    assert(NRPlaybackOverdue(&watch,1001,(NRPlaybackProgress){.resumablePause=true,.resumeFailed=true},100));
    NRMove(&session,NRPlaying,1001);
    assert(NRStop(&session,1002) && !NRStop(&session,1003));
    assert(NRRecover(&session,1004,true) && !NRGuarded(&session));
    NRClockScope scope={0};
    float speed=0.67f;
    assert(NRClockSetScope(&scope,true,&speed) && speed==1.0f);
    speed=0.5f;
    assert(!NRClockSetScope(&scope,true,&speed) && speed==0.5f);
    assert(NRClockSetScope(&scope,false,&speed) && speed==0.67f);
    assert(!NRClockSetScope(&scope,false,&speed) && speed==0.67f);
    assert(NRClockSetScope(&scope,true,&speed) && speed==1.0f);
    double next=0;
    int updates=0;
    for (int i=0;i<120;i++) updates+=NRClockDue(&next,i/60.);
    assert(updates==20);
    puts("Playback gate, isolation, controls and recovery passed");
}
