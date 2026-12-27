#pragma once
#import <Foundation/Foundation.h>

// Call on the log writer's queue. Contents are bounded and optional.
NSDictionary *BPPDiagnosticSnapshot(NSString *cache, BOOL enabled, BOOL includeContents);

// Run off the main thread with a content snapshot. Only fixed fields enter summary.txt.
NSDictionary *BPPDiagnosticExport(NSString *cache, NSDictionary *snapshot, NSDictionary *fields);
NSString *BPPDiagnosticDirectory(NSString *cache);

// No Unity objects cross the queue boundary. Tickets isolate late UIKit callbacks.
typedef NS_ENUM(NSUInteger, BPPDiagnosticPhase) {
    BPPDiagnosticIdle, BPPDiagnosticPacking, BPPDiagnosticSharing, BPPDiagnosticExported, BPPDiagnosticFailed
};

@interface BPPDiagnosticSession : NSObject {
    NSUInteger _ticket;
    BPPDiagnosticPhase _phase;
    NSString *_sha8;
    NSTimeInterval _expires;
}
- (NSUInteger)begin;
- (void)presented:(NSUInteger)ticket sha8:(NSString *)sha8;
- (void)finish:(NSUInteger)ticket;
- (void)timeoutPacking:(NSUInteger)ticket;
- (BPPDiagnosticPhase)phaseResetFeedback:(BOOL)reset sha8:(NSString **)sha8;
@end

#ifdef __APPLE__
#include <TargetConditionals.h>
#if TARGET_OS_IOS
void BPPDiagnosticTriggerExport(void);
BPPDiagnosticPhase BPPDiagnosticProgress(BOOL reopened, NSString **sha8);
#endif
#endif
