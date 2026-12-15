#pragma once
#include <stdbool.h>

typedef struct { double since,last; } NRMenuSamples;
void NRMenuObserve(NRMenuSamples *samples,double now,bool idle);
bool NRMenuStable(const NRMenuSamples *samples,double now);

typedef enum { NRUnknown, NRNo, NRYes } NRFlag;
typedef struct {
    bool supported, validRow, busy, fresh, menu, stable, replay, inRun, runtime, emptyState;
    NRFlag transition, combat, resume, sync, waiting;
} NRPlayFacts;

// Every result is a refusal. This build has no path that authorizes scene changes.
typedef enum {
    NRVersion, NRInvalidRow, NRBusy, NRStale, NRNotMenu, NRUnstable, NRReplay, NRInRun,
    NRUnavailable, NRState, NRUnknownTransition, NRUnknownCombat, NRResume, NRUnknownResume,
    NRSync, NRUnknownSync, NRWaiting, NRUnknownWaiting, NRUnsafeExit, NRException
} NRDenial;

NRDenial NRPlayRejection(NRPlayFacts facts);

const char *NRDenialMessage(NRDenial reason);
bool NRLogDenial(const char *path, NRDenial reason, unsigned gateMS, unsigned totalMS);

#ifdef __OBJC__
// Main thread only. Re-reads live Unity state after frame checks.
NRDenial NRCheckLobby(NRPlayFacts frame);
#endif
