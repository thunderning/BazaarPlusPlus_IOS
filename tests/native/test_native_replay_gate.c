#include "../../src/ios/NativeReplayGate.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>

int main(void) {
    NRPlayFacts f={.supported=true,.validRow=true,.fresh=true,.menu=true,.stable=true,
        .emptyState=true,.runtime=true,.transition=NRNo,.combat=NRNo,.resume=NRNo,
        .sync=NRNo,.waiting=NRNo};
    // Even a clean lobby cannot authorize the unisolated exit command.
    assert(NRPlayRejection(f)==NRUnsafeExit);
#define CHECK(field,value,reason) do { NRPlayFacts copy=f; copy.field=value; \
    assert(NRPlayRejection(copy)==reason); } while(0)
    CHECK(supported,false,NRVersion);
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
    CHECK(resume,NRYes,NRResume);
    CHECK(resume,NRUnknown,NRUnknownResume);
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
    char dir[]="/tmp/gate-XXXXXX";
    assert(mkdtemp(dir) && !chdir(dir));
    assert(!NRLogDenial(NULL,NRBusy,0,0));
    assert(NRLogDenial("private-account-placeholder",NRResume,12,31));
    assert(NRLogDenial("private-account-placeholder",NRUnsafeExit,4,9));
    FILE *log=fopen("private-account-placeholder","r");
    char line[256]; long long stamp; int end=0;
    assert(log && fgets(line,sizeof line,log));
    assert(sscanf(line,"%lld gate=resume gate_ms=12 total_ms=31 exit=refused%n",&stamp,&end)==1 && end>0 && !strcmp(line+end,"\n"));
    assert(!strstr(line,"private") && strstr(line,"gate=resume gate_ms=12 total_ms=31 exit=refused\n"));
    assert(fgets(line,sizeof line,log) && strstr(line,"gate=unsafe_exit "));
    assert(!fgets(line,sizeof line,log));
    fclose(log);
    assert(!unlink("private-account-placeholder") && !chdir("/") && !rmdir(dir));
    puts("Playback rejection branches passed");
}
