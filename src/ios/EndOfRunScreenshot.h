#pragma once
#import <Foundation/Foundation.h>

typedef NS_ENUM(unsigned, BPPShotPhase) {
    BPPShotIdle, BPPShotWaitingReady, BPPShotStabilizing, BPPShotCapturing, BPPShotFinished
};
typedef NS_ENUM(unsigned, BPPShotAction) {
    BPPShotNone, BPPShotCapture, BPPShotDisabled, BPPShotLeft, BPPShotTimeout,
    BPPShotReadFailed, BPPShotEncodeFailed, BPPShotEncoded
};
typedef struct {
    BPPShotPhase phase;
    double entered, stableSince;
} BPPShotState;
typedef struct {
    BOOL enabled, inEndOfRun, summaryActive, inTransition, revealReady, tooltipVisible;
} BPPShotFrame;

enum { BPPShotWindow = 10, BPPShotMaxBytes = 1048576 };
// One state per run. Only the transition into Finished emits a terminal action.
BOOL BPPShotStart(BPPShotState *state, BOOL enabled, double entered);
BPPShotAction BPPShotObserve(BPPShotState *state, double now, BPPShotFrame frame);
BPPShotAction BPPShotComplete(BPPShotState *state, double now, BPPShotAction result);

typedef struct { NSUInteger width, height, quality; } BPPShotAttempt;
BOOL BPPShotPlan(NSUInteger width, NSUInteger height, NSUInteger index, BPPShotAttempt *attempt);
BOOL BPPShotAcceptsJPEG(NSData *data);
void BPPShotCleanDirectory(NSString *directory);

#ifdef __APPLE__
#import <TargetConditionals.h>
NSDictionary *BPPShotEncodePNG(NSURL *file, int64_t capturedAt, BOOL (^cancelled)(void));
#if TARGET_OS_IOS
@class GameFrameSnapshot;
@interface BPPEndOfRunScreenshot : NSObject
+ (void)cleanOnStartup;
- (instancetype)initWithEntry:(double)entered completion:(void (^)(NSDictionary *image))completion;
- (void)observe:(GameFrameSnapshot *)frame;
- (void)cancel:(BPPShotAction)reason;
@end
#endif
#endif
