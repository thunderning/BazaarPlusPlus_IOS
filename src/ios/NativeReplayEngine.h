#pragma once
#import "NativeReplayGate.h"
#import "UnityRuntime.h"

// Main thread, one session. All managed objects that cross a frame are rooted.
BOOL NREnginePrepare(Object *sequence,NSDictionary *opening);
NRPhase NREngineTick(NRPhase phase,double elapsed,NSString **failure);
BOOL NREngineReplay(void);
NSString *NREngineExit(BOOL failed);
void NREngineRelease(void);
BOOL NREngineLobby(void);
