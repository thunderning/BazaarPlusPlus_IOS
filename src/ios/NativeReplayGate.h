#pragma once
#include <stdbool.h>

typedef struct { double since,last; } NRMenuSamples;
void NRMenuObserve(NRMenuSamples *samples,double now,bool idle);
bool NRMenuStable(const NRMenuSamples *samples,double now);

typedef enum { NRUnknown, NRNo, NRYes } NRFlag;
// 13334 and 13629 SceneID.HeroSelectScene and SceneID.MainMenuScene are aliases.
enum { NRGameScene=0, NRLobbyScene=2, NRGameplayLoading=10 };
bool NRIdleState(bool empty,bool nullState,NRFlag handler,NRFlag initialized);
typedef struct {
    bool supported, validRow, busy, fresh, menu, stable, replay, inRun, runtime, emptyState;
    NRFlag transition, combat, resume, sync, waiting;
} NRPlayFacts;

typedef enum {
    NRVersion, NRInvalidRow, NRBusy, NRStale, NRNotMenu, NRUnstable, NRReplay, NRInRun,
    NRUnavailable, NRState, NRUnknownTransition, NRUnknownCombat,
    NRSync, NRUnknownSync, NRWaiting, NRUnknownWaiting, NRException, NRAllowed
} NRDenial;

NRDenial NRPlayRejection(NRPlayFacts facts);

const char *NRDenialMessage(NRDenial reason);
bool NRLogDenial(const char *path, NRDenial reason, unsigned gateMS, unsigned totalMS);

#ifdef __OBJC__
// Main thread only. Re-reads live Unity state after frame checks.
@class NSString;
bool NRLobbyName(NSString *name);
NRFlag NRSceneLoaded(int scene);
bool NRLiveLobby(void);
NRDenial NRCheckLobby(NRPlayFacts frame,NSString **snapshot);
#endif

typedef enum {
    NRIdle, NRReading, NRLoadGame, NRLoadScreen, NRManagers, NRBoard, NRInit,
    NRReady, NRActivate, NRFade, NRInject, NROpening, NRPlayerSkills, NROpponentSkills,
    NRPublish, NRPush, NRSkin, NRPortrait, NRHealth, NRPresent, NRStarting, NRPlaying, NRFinished,
    NRReturning, NRStranded
} NRPhase;

typedef enum { NRHistory, NRCovered, NRHandedOff } NRHandoff;
static inline bool NRBeginCover(NRHandoff *state) {
    if (*state!=NRHistory) return false;
    *state=NRCovered;
    return true;
}
static inline bool NRTransfer(NRHandoff *state,NRPhase phase,NRFlag lobby,NRFlag game) {
    if (*state!=NRCovered || phase<NRManagers || phase>=NRReturning ||
        lobby!=NRNo || game!=NRYes) return false;
    *state=NRHandedOff;
    return true;
}
static inline bool NRRestoreCover(NRHandoff *state) {
    if (*state!=NRCovered) return false;
    *state=NRHistory;
    return true;
}

typedef struct { NRPhase phase; double entered,deadline; } NRSession;
bool NRGuarded(const NRSession *s);
bool NRStart(NRSession *s,double now);
void NRMove(NRSession *s,NRPhase phase,double now);
bool NRExpired(const NRSession *s,double now);
bool NRCanReplay(const NRSession *s);
bool NRStop(NRSession *s,double now);
bool NRRecover(NRSession *s,double now,bool stableMenu);
typedef struct { bool replay,exit,recap; } NRControls;
NRControls NRFallbackControls(NRPhase phase,NRControls native);

typedef struct { unsigned frames; bool resumablePause,resumeFailed; } NRPlaybackProgress;
typedef struct { double last,active,stalled; unsigned frames; } NRPlaybackWatch;
bool NRPlaybackOverdue(NRPlaybackWatch *watch,double now,NRPlaybackProgress progress,unsigned recordedFrames);

typedef struct { bool active; float liveSpeed; } NRClockScope;
// Replay starts at 1x and keeps the live speed preference out of replay controls.
bool NRClockSetScope(NRClockScope *scope,bool active,float *speed);
bool NRClockDue(double *next,double now);
bool NRReducedFrame(NRPhase phase);
