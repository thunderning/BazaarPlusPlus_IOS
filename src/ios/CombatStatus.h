#import <Foundation/Foundation.h>
#import "UnityRuntime.h"
#import "NativeReplayGate.h"

Object *BPPCombatBoard(NSTimeInterval now);

extern NSNotificationName const BPPCombatClockChanged;

BOOL BPPCombatStatusIsEnabled(void);
void BPPCombatStatusSetEnabled(BOOL enabled);
void BPPCombatStatusCycleSpeed(void);
void BPPCombatStatusTogglePause(void);
void BPPCombatStatusTick(BOOL background, BOOL hasPopup, BOOL inspecting, BOOL changing,
                         BOOL endOfRun, BOOL inRun, BOOL isReplay, BOOL isInCombat,
                         NSTimeInterval now);
Object *BPPCombatGameService(NSTimeInterval now);
void BPPCombatSetSavedReplay(BOOL active);
NRPlaybackProgress BPPCombatSavedReplayProgress(void);
