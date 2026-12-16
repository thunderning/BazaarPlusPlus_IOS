#import <Foundation/Foundation.h>
#import "UnityRuntime.h"

Object *BPPCombatBoard(NSTimeInterval now);

extern NSNotificationName const BPPCombatClockChanged;
extern NSNotificationName const BPPReplayClockChanged;

BOOL BPPCombatStatusIsEnabled(void);
void BPPCombatStatusSetEnabled(BOOL enabled);
void BPPCombatStatusCycleSpeed(void);
void BPPCombatStatusTogglePause(void);
void BPPCombatStatusTick(BOOL background, BOOL hasPopup, BOOL inspecting, BOOL changing,
                         BOOL endOfRun, BOOL inRun, BOOL isReplay, BOOL isInCombat,
                         NSTimeInterval now);
Object *BPPCombatGameService(NSTimeInterval now);
void BPPCombatExperiment(BOOL active);
