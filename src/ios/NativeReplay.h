#pragma once
#import "GameFrameCoordinator.h"
#include <sqlite3.h>
BOOL NRRequest(NSDictionary *request,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *));
void NRPrune(sqlite3 *db);
void NRBaseline(GameFrameSnapshot *frame);
void NRBegin(NSString *run,NSString *battle,GameFrameSnapshot *frame);
void NRObserve(GameFrameSnapshot *frame,BOOL interrupted);
BOOL NativeReplayPlaybackActive(void);
BOOL NativeReplayReducedFrame(void);
void NRPlaybackTick(GameFrameSnapshot *frame);
