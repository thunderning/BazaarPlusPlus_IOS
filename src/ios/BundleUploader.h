#pragma once
#import <Foundation/Foundation.h>

// Main thread publishes the power sample. The history queue checks it before dispatch.
void BPPBundleSetPowerDeferred(BOOL deferred);

// All calls, including transport completions, belong to BPPHistoryQueue.
typedef void (^BPPBundleCancel)(void);
typedef void (^BPPBundleReply)(NSInteger status, NSData *body, NSError *error, NSInteger retryAfter);
typedef BPPBundleCancel (^BPPBundleTransport)(NSURLRequest *request, BPPBundleReply reply);

@interface BPPBundleUploader : NSObject {
    NSString *_root, *_agent;
    BPPBundleTransport _transport;
    BPPBundleCancel _cancel;
    BOOL _enabled, _sending, _inRun, _ptr, _powerDeferred;
    NSUInteger _generation, _remaining, _failures;
    int64_t _now, _next;
}
@property(nonatomic) BOOL enabled;
- (instancetype)initWithRoot:(NSString *)root version:(NSString *)version
                         now:(int64_t)nowSec transport:(BPPBundleTransport)transport;
- (void)armAt:(int64_t)nowSec;
- (void)tickAt:(int64_t)nowSec inRun:(BOOL)inRun foreground:(BOOL)foreground isPtr:(BOOL)isPtr;
- (NSDictionary *)status;
@end
