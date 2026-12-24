#import <Foundation/Foundation.h>

#define BPPNames @"BPPBilingualNames"
#define BPPFrames @"BPPFramePriority"
#define BPPScale @"BPPRenderScale"

// GCHandle is uintptr_t. Keep the full pointer width across NSNumber storage.
static inline uintptr_t BPPHandleFromNumber(NSNumber *number) {
    return number ? (uintptr_t)number.unsignedLongLongValue : 0;
}

BOOL BPPFramesPreference(NSUserDefaults *defaults);

static inline int ScalePercent(NSInteger n) {
    return n == 80 || n == 67 || n == 50 ? (int)n : 100;
}
static inline int NextScale(NSInteger n) {
    switch (ScalePercent(n)) {
        case 100: return 80;
        case 80: return 67;
        case 67: return 50;
        default: return 100;
    }
}
static inline int CapChange(BOOL enabled, BOOL adaptive, BOOL capped, BOOL held) {
    if (!enabled) return held ? 1 : 0;
    return !adaptive && capped ? -1 : 0;
}
static inline int FrameTarget(BOOL sync, int refresh, int preference) {
    return sync ? refresh : MAX(0, MIN(preference, 120));
}
static inline NSNumber *QoLSavedTiming(NSNumber *saved, float current) {
    return saved ?: @(current);
}

NSString *QoLAppendMissing(NSString *base, NSString *missing);
NSString *QoLTitle(NSString *base, NSString *english);
NSString *QoLReward(NSString *base, NSString *passive, NSString *active);
NSString *QoLBase(NSString *current, NSString *original, NSString *written);
NSString *QoLMissing(NSSet *present, NSString *language);
