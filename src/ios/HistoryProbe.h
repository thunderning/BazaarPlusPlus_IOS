#import <Foundation/Foundation.h>
#include <stdint.h>

NSData *BPPHistoryLocalKey(NSString *path);

// Only these fixed-size codes leave the sampling thread. Zero means unknown.
typedef uint64_t BPPProbeCode;
BPPProbeCode BPPProbeAlias(NSData *key, char domain, const void *bytes, size_t length);

typedef NS_ENUM(unsigned, BPPProbePhase) {
    BPPProbeUnknown, BPPProbeLobby, BPPProbeRun, BPPProbeSync, BPPProbeGap, BPPProbeEnd, BPPProbeTransition
};
typedef struct {
    BPPProbePhase phase;
    BPPProbeCode cached, profile, segment, hero;
    int day;
    BOOL rebuilt, anchor, gap, cacheEmpty;
} BPPProbeSample;

// One instance on a serial background queue. No game objects or raw IDs here.
@interface BPPHistoryProbe : NSObject {
    NSString *_keyPath, *_logPath;
    NSData *_key;
    int64_t _started, _last;
    BPPProbeSample _previous;
    BPPProbeCode _lastProfile, _lastSegment;
    int _lastDay;
}
@property(nonatomic, readonly) NSData *key;
@property(nonatomic, readonly) int64_t deadline;
- (instancetype)initWithKeyPath:(NSString *)path logPath:(NSString *)log now:(int64_t)now;
- (BOOL)start:(int64_t)now;
- (BOOL)stop:(int64_t)now;
- (BOOL)expire:(int64_t)now;
- (BOOL)clear;
- (BOOL)record:(BPPProbeSample)sample now:(int64_t)now;
@end
