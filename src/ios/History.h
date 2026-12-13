#import <Foundation/Foundation.h>

@class GameFrameSnapshot;
void BPPHistoryTick(GameFrameSnapshot *frame);
void BPPHistoryRequest(NSDictionary *request, void (^reply)(id, NSString *));

void BPPHistoryProbeRequest(NSString *action, void (^reply)(id, NSString *));
NSDictionary *BPPHistoryTraceControl(NSString *action);
