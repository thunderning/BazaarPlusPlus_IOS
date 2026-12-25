#import "EndOfRunScreenshot.h"
#include <math.h>
#include <unistd.h>

BOOL BPPShotStart(BPPShotState *state, BOOL enabled, double entered) {
    if (!enabled || state->phase != BPPShotIdle) return NO;
    *state = (BPPShotState){BPPShotWaitingReady, entered, 0};
    return YES;
}

BPPShotAction BPPShotComplete(BPPShotState *state, double now, BPPShotAction result) {
    if (state->phase == BPPShotIdle || state->phase == BPPShotFinished || result < BPPShotDisabled)
        return BPPShotNone;
    if (now >= state->entered + BPPShotWindow) result = BPPShotTimeout;
    if (result == BPPShotEncoded && state->phase != BPPShotCapturing) return BPPShotNone;
    state->phase = BPPShotFinished;
    return result;
}

BPPShotAction BPPShotObserve(BPPShotState *state, double now, BPPShotFrame frame) {
    if (state->phase == BPPShotIdle || state->phase == BPPShotFinished) return BPPShotNone;
    if (!frame.enabled) return BPPShotComplete(state, now, BPPShotDisabled);
    if (!frame.inEndOfRun) return BPPShotComplete(state, now, BPPShotLeft);
    if (now >= state->entered + BPPShotWindow) return BPPShotComplete(state, now, BPPShotTimeout);
    if (state->phase == BPPShotCapturing) return BPPShotNone;
    if (!frame.summaryActive || frame.inTransition || !frame.revealReady || frame.tooltipVisible) {
        state->phase = BPPShotWaitingReady;
    } else if (state->phase != BPPShotStabilizing) {
        state->stableSince = now;
        state->phase = BPPShotStabilizing;
    } else if (now >= state->stableSince + 1.5) {
        state->phase = BPPShotCapturing;
        return BPPShotCapture;
    }
    return BPPShotNone;
}

BOOL BPPShotPlan(NSUInteger width, NSUInteger height, NSUInteger index, BPPShotAttempt *attempt) {
    static const unsigned edges[] = {1920, 1600, 1280, 1024, 768};
    static const unsigned qualities[] = {90, 82, 74, 66, 58, 50};
    const NSUInteger count = sizeof(qualities)/sizeof(*qualities);
    if (!width || !height) return NO;
    NSUInteger longest = MAX(width, height);
    for (NSUInteger i = 0; i < sizeof(edges)/sizeof(*edges); ++i) {
        if (i && edges[i] >= longest) continue;
        if (index >= count) { index -= count; continue; }
        double scale = (double)MIN(edges[i], longest) / longest;
        *attempt = (BPPShotAttempt){MAX(1L, lround(width * scale)), MAX(1L, lround(height * scale)),
                                    qualities[index]};
        return YES;
    }
    return NO;
}

BOOL BPPShotAcceptsJPEG(NSData *data) {
    return data.length >= 2 && data.length <= BPPShotMaxBytes && !memcmp(data.bytes, "\xff\xd8", 2);
}

void BPPShotCleanDirectory(NSString *directory) {
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL]) {
        if ([name hasPrefix:@"bpp-eor-"] && [name hasSuffix:@".png"])
            unlink([directory stringByAppendingPathComponent:name].fileSystemRepresentation);
    }
}

#ifdef __APPLE__
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

static NSDictionary *BPPShotCompress(CGImageSourceRef source, int64_t capturedAt, BOOL (^cancelled)(void)) {
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger width = [props[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger height = [props[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    BPPShotAttempt plan;
    CGImageRef thumbnail = NULL;
    NSUInteger edge = 0;
    NSDictionary *image = nil;
    for (NSUInteger i = 0; BPPShotPlan(width, height, i, &plan) && !image; ++i) {
        @autoreleasepool {
            if (cancelled && cancelled()) break;
            if (edge != MAX(plan.width, plan.height)) {
                edge = MAX(plan.width, plan.height);
                if (thumbnail) CGImageRelease(thumbnail);
                NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                    (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(edge),
                    (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES};
                thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
                if (!thumbnail || CGImageSourceGetStatusAtIndex(source, 0) != kCGImageStatusComplete) break;
            }
            NSMutableData *jpeg = [NSMutableData data];
            CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg,
                                                                           CFSTR("public.jpeg"), 1, NULL);
            if (!dest) break;
            NSDictionary *settings = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:
                                           @(plan.quality / 100.0)};
            CGImageDestinationAddImage(dest, thumbnail, (__bridge CFDictionaryRef)settings);
            BOOL ok = CGImageDestinationFinalize(dest);
            CFRelease(dest);
            if (!ok) break;
            if (BPPShotAcceptsJPEG(jpeg))
                image = @{@"bytes":[jpeg copy], @"content_type":@"image/jpeg",
                          @"width":@(CGImageGetWidth(thumbnail)), @"height":@(CGImageGetHeight(thumbnail)),
                          @"quality":@(plan.quality), @"captured_at_ms":@(capturedAt)};
        }
    }
    if (thumbnail) CGImageRelease(thumbnail);
    return image;
}

NSDictionary *BPPShotEncodePNG(NSURL *file, int64_t capturedAt, BOOL (^cancelled)(void)) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL);
    if (!source) return nil;
    CFStringRef type = CGImageSourceGetType(source);
    NSDictionary *image = type && CFEqual(type, CFSTR("public.png")) && CGImageSourceGetCount(source)
        ? BPPShotCompress(source, capturedAt, cancelled) : nil;
    CFRelease(source);
    return image;
}

#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#import "GameFrameCoordinator.h"

static dispatch_queue_t BPPShotQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("bpp.end-of-run", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static double BPPShotNow(void) { return NSProcessInfo.processInfo.systemUptime; }

// State, handles and completion belong to main. The worker only sees immutable
// capture parameters and the cancellation flag. Never recycle a session.
@interface BPPEndOfRunScreenshot ()
@property(atomic) BOOL stopped;
@end

@implementation BPPEndOfRunScreenshot {
    BPPShotState _state;
    GCHandle _screen, _summary;
    double _nextSearch;
    NSURL *_file;
    void (^_completion)(NSDictionary *);
}

+ (void)cleanOnStartup {
    dispatch_async(BPPShotQueue(), ^{
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (documents) BPPShotCleanDirectory(documents);
    });
}

- (instancetype)initWithEntry:(double)entered completion:(void (^)(NSDictionary *))completion {
    if ((self = [super init])) {
        BPPShotStart(&_state, YES, entered);
        _completion = [completion copy];
        BPPDebugLog(@"screenshot", @"start");
    }
    return self;
}

- (void)finish:(BPPShotAction)action image:(NSDictionary *)image {
    if (!_completion || action == BPPShotNone) return;
    self.stopped = YES;
    if (_screen) unity.gchandle_free(_screen);
    if (_summary) unity.gchandle_free(_summary);
    _screen = _summary = 0;
    if (action == BPPShotEncoded) {
        BPPDebugLog(@"screenshot", [NSString stringWithFormat:@"encoded=1 w=%@ h=%@ q=%@ bytes=%lu",
            image[@"width"], image[@"height"], image[@"quality"], (unsigned long)[image[@"bytes"] length]]);
    } else {
        image = nil;
        BPPDebugLog(@"screenshot", action == BPPShotDisabled ? @"skip=disabled" :
            action == BPPShotLeft ? @"skip=left" : action == BPPShotTimeout ? @"skip=timeout" :
            action == BPPShotReadFailed ? @"skip=read" : @"skip=encode");
        NSURL *file = _file;
        if (file) dispatch_async(BPPShotQueue(), ^{ unlink(file.fileSystemRepresentation); });
    }
    void (^done)(NSDictionary *) = _completion;
    _completion = nil;
    done(image);
}

- (void)cancel:(BPPShotAction)reason {
    [self finish:BPPShotComplete(&_state, BPPShotNow(), reason) image:nil];
}

// Unity writes asynchronously, even after cancellation. Continue checking only
// this UUID for late writes until the file deadline, without holding up a bundle.
- (void)poll:(NSURL *)file previous:(uint64_t)previous until:(double)limit capturedAt:(int64_t)ms {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150*NSEC_PER_MSEC), BPPShotQueue(), ^{
        @autoreleasepool {
            double now = BPPShotNow();
            uint64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:file.path error:NULL] fileSize];
            BOOL ready = size && size == previous && now <= limit;
            if (self.stopped && size) unlink(file.fileSystemRepresentation);
            if ((!ready || self.stopped) && now < limit) {
                [self poll:file previous:size until:limit capturedAt:ms];
                return;
            }
            NSDictionary *image = nil;
            if (ready && !self.stopped) {
                @try {
                    image = BPPShotEncodePNG(file, ms, ^BOOL{ return self.stopped; });
                } @catch (NSException *exception) { image = nil; }
            }
            unlink(file.fileSystemRepresentation);
            if (self.stopped) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                BPPShotAction result = image ? BPPShotEncoded : ready ? BPPShotEncodeFailed : BPPShotReadFailed;
                [self finish:BPPShotComplete(&self->_state, BPPShotNow(), result) image:image];
            });
        }
    });
}

- (void)capture {
    NSString *path = UnityManagedString(UnityStaticGetter(FindClass("UnityEngine", "Application"),
                                                          "get_persistentDataPath"));
    NSString *name = [NSString stringWithFormat:@"bpp-eor-%@.png", NSUUID.UUID.UUIDString];
    Object *relative = path.isAbsolutePath ? unity.string_new(name.UTF8String) : NULL;
    if (!relative) { [self cancel:BPPShotReadFailed]; return; }
    _file = [NSURL fileURLWithPath:[path stringByAppendingPathComponent:name]];
    int64_t ms = (int64_t)(NSDate.date.timeIntervalSince1970 * 1000);
    BPPDebugLog(@"screenshot", @"capture");
    if (!UnityStaticSetter1(FindClass("UnityEngine", "ScreenCapture"), "CaptureScreenshot", relative)) {
        [self cancel:BPPShotReadFailed];
        return;
    }
    [self poll:_file previous:0 until:BPPShotNow()+3.0 capturedAt:ms];
}

- (void)observe:(GameFrameSnapshot *)frame {
    if (!_completion) return;
    BPPShotFrame input = {.enabled=YES, .inEndOfRun=frame.endOfRun,
                          .tooltipVisible=frame.primaryVisible || frame.inspecting};
    if (input.inEndOfRun && _state.phase != BPPShotCapturing) {
        Object *screen = _screen ? unity.gchandle_get_target(_screen) : NULL;
        if (!UnityUnboxBool(Get(screen, "get_isActiveAndEnabled"))) {
            if (_screen) unity.gchandle_free(_screen);
            _screen = 0;
            screen = NULL;
            if (frame.now >= _nextSearch) {
                _nextSearch = frame.now + 0.25;
                screen = UnityActiveInstance(FindClass("TheBazaar.UI.EndOfRun", "EndOfRunScreenController"));
                if (screen) _screen = unity.gchandle_new(screen, false);
            }
        }
        Object *active = UnityFieldObject(screen, "_activeController");
        input.summaryActive = _screen && UnityIsKind(active,
            FindClass("TheBazaar.UI.EndOfRun", "EndOfRunSummaryController"));
        if (_summary && (!input.summaryActive || unity.gchandle_get_target(_summary) != active)) {
            unity.gchandle_free(_summary);
            _summary = 0;
            input.summaryActive = NO; // A replacement needs its own stable interval.
        }
        if (input.summaryActive) {
            if (!_summary) _summary = unity.gchandle_new(active, false);
            int32_t transitions = 0;
            input.inTransition = frame.changing || !UnityFieldInt32(screen, "_transitionCount", &transitions)
                                 || transitions != 0;
            Object *skills = UnityFieldObject(active, "_skillSequence");
            float duration = 0;
            BOOL complete = NO;
            input.revealReady = _summary && UnityUnboxBool(Get(active, "get_BuildRevealed")) &&
                UnityFieldFloat(skills, "duration", &duration) &&
                (duration == 0 || (UnityFieldBool(skills, "isComplete", &complete) && complete));
        }
    }
    BPPShotAction action = BPPShotObserve(&_state, BPPShotNow(), input);
    if (action == BPPShotCapture) [self capture];
    else [self finish:action image:nil];
}
@end
#endif
#endif
