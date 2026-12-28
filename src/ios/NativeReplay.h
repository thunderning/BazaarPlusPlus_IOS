#pragma once
#import "GameFrameCoordinator.h"
#include <sqlite3.h>
BOOL NRRequest(NSDictionary *request,BOOL (^sourceOpen)(void),void (^reply)(id,NSString *));
// History queue only. Copies the three persisted message buffers.
NSArray<NSData *> *NRBundleParts(NSString *run, NSString *battle);
void NRPrune(sqlite3 *db);
void NRClear(sqlite3 *db);
void NRUnfavorite(sqlite3 *db,NSString *run);
void NRDeleteRun(NSString *run);
BOOL NRIsRecordingEnabled(void);
void NRSetRecordingEnabled(BOOL enabled);
void NRBaseline(GameFrameSnapshot *frame);
void NRBegin(NSString *run,NSString *battle,GameFrameSnapshot *frame);
void NRObserve(GameFrameSnapshot *frame,BOOL interrupted);
BOOL NativeReplayPlaybackActive(void);
BOOL NativeReplayReducedFrame(void);
void NRPlaybackTick(GameFrameSnapshot *frame);
const char *BPPNativeReplayHealthStatus(void);
