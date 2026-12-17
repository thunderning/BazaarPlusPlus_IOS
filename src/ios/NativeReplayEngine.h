#pragma once
#import "NativeReplayGate.h"
#import "UnityRuntime.h"

// Main thread, one session. All managed objects that cross a frame are rooted.
BOOL NREnginePrepare(Object *sequence,NSDictionary *opening);
BOOL NREngineTakeExit(void);
NRControls NREngineControls(void);
NRPhase NREngineTick(NRPhase phase,double elapsed,BOOL lowFreq,NSString **failure);
BOOL NREngineReplay(void);
NSString *NREngineExit(BOOL failed);
void NREngineRelease(void);
BOOL NREngineLobby(void);
