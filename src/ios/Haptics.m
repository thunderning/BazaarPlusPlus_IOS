// CoreHaptics patterns from upstream #1600 and #1620.
#import "Haptics.h"
#import "UnityRuntime.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreHaptics/CoreHaptics.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <math.h>

static bool active, fallback;
static BOOL g_core_checked = NO;
static BOOL g_core_supported = NO;
static CHHapticEngine *g_engine = nil;
static BOOL g_engine_started = NO;
static CHHapticPattern *g_patterns[HPPatternCount];
static id<CHHapticPatternPlayer> players[HPPatternCount];
static float scales[HPPatternCount], biases[HPPatternCount];

// A submitted pattern can still have delayed pulses after the frame queue drains.
static bool submitted;

static void StopPlayer(id<CHHapticPatternPlayer> player) {
    if (!player) return;
    @try {
        NSError *err = nil;
        if (![player stopAtTime:CHHapticTimeImmediate error:&err])
            BPPDebugLog(@"haptics", @"stop=failed");
    } @catch (NSException *exception) {
        BPPDebugLog(@"haptics", @"stop=exception");
    }
}

void BPPHapticsCancelPlaying(void) {
    if (!submitted) return;
    submitted = false;
    for (int i = 0; i < HPPatternCount; i++) StopPlayer(players[i]);
}

static void ClearPlayers(void) {
    BPPHapticsCancelPlaying();
    for (int i = 0; i < HPPatternCount; i++) players[i] = nil;
}

static UIImpactFeedbackGenerator *g_rigid_gen = nil;
static UIImpactFeedbackGenerator *g_soft_gen = nil;
static UIImpactFeedbackGenerator *g_medium_gen = nil;
static UIImpactFeedbackGenerator *g_heavy_gen = nil;
static UINotificationFeedbackGenerator *g_notification_gen = nil;

static BOOL bpp_ios_app_active(void) {
    UIApplication *app = UIApplication.sharedApplication;
    return app != nil && app.applicationState == UIApplicationStateActive;
}

static CHHapticEvent *bpp_transient(NSTimeInterval t, float intensity, float sharpness) {
    CHHapticEventParameter *i = [[CHHapticEventParameter alloc]
        initWithParameterID:CHHapticEventParameterIDHapticIntensity
                      value:intensity];
    CHHapticEventParameter *s = [[CHHapticEventParameter alloc]
        initWithParameterID:CHHapticEventParameterIDHapticSharpness
                      value:sharpness];
    return [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticTransient
                                         parameters:@[i, s]
                                       relativeTime:t];
}

static CHHapticEvent *bpp_continuous(
    NSTimeInterval t,
    NSTimeInterval duration,
    float intensity,
    float sharpness
) {
    CHHapticEventParameter *i = [[CHHapticEventParameter alloc]
        initWithParameterID:CHHapticEventParameterIDHapticIntensity
                      value:intensity];
    CHHapticEventParameter *s = [[CHHapticEventParameter alloc]
        initWithParameterID:CHHapticEventParameterIDHapticSharpness
                      value:sharpness];
    return [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                                         parameters:@[i, s]
                                       relativeTime:t
                                           duration:duration];
}

static CHHapticParameterCurve *bpp_curve(
    CHHapticDynamicParameterID param_id,
    NSTimeInterval start_time,
    float start_val,
    NSTimeInterval duration,
    float end_val
) {
    CHHapticParameterCurveControlPoint *p0 =
        [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0.0 value:start_val];
    CHHapticParameterCurveControlPoint *p1 =
        [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:duration value:end_val];
    return [[CHHapticParameterCurve alloc] initWithParameterID:param_id
                                                 controlPoints:@[p0, p1]
                                                  relativeTime:start_time];
}

static CHHapticParameterCurve *bpp_curve_reset(
    CHHapticDynamicParameterID param_id,
    NSTimeInterval start_time,
    float start_val,
    NSTimeInterval duration,
    float end_val,
    NSTimeInterval reset_offset,
    float reset_val
) {
    CHHapticParameterCurveControlPoint *p0 =
        [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0.0 value:start_val];
    CHHapticParameterCurveControlPoint *p1 =
        [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:duration value:end_val];
    CHHapticParameterCurveControlPoint *p2 =
        [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:reset_offset value:reset_val];
    return [[CHHapticParameterCurve alloc] initWithParameterID:param_id
                                                 controlPoints:@[p0, p1, p2]
                                                  relativeTime:start_time];
}

static CHHapticEvent *Modulated(float scale, float bias, double time, float intensity, float sharpness) {
    return bpp_transient(time, fminf(1, fmaxf(.05f, intensity * scale)), fminf(1, fmaxf(0, sharpness + bias)));
}

static CHHapticPattern *bpp_ios_pattern_for(int cue, float scale, float bias) {
    if (cue < 0 || cue >= HPPatternCount) return nil;
    if (g_patterns[cue] && scales[cue] == scale && biases[cue] == bias) return g_patterns[cue];
    if (submitted) StopPlayer(players[cue]);
    players[cue] = nil;
    g_patterns[cue] = nil;
    scales[cue] = scale;
    biases[cue] = bias;

    NSArray<CHHapticEvent *> *events = nil;
    NSArray<CHHapticParameterCurve *> *curves = @[];
    switch (cue) {
        case HPSoftTick:
            events = @[Modulated(scale, bias, 0.0, 0.34f, 0.88f)];
            break;
        case HPButtonTap:
            events = @[Modulated(scale, bias, 0.0, 0.46f, 0.92f)];
            break;
        case HPEventSelect:
            events = @[
                Modulated(scale, bias, 0.0, 0.52f, 0.74f),
                Modulated(scale, bias, 0.036, 0.30f, 0.42f),
            ];
            break;
        case HPCardDrop:
            events = @[
                Modulated(scale, bias, 0.0, 0.64f, 0.22f),
                Modulated(scale, bias, 0.028, 0.22f, 0.14f),
            ];
            break;
        case HPCoinClink:
            events = @[
                Modulated(scale, bias, 0.0, 0.56f, 0.80f),
                Modulated(scale, bias, 0.052, 0.38f, 0.96f),
            ];
            break;
        case HPReroll:
            events = @[
                Modulated(scale, bias, 0.0, 0.32f, 0.82f),
                Modulated(scale, bias, 0.044, 0.42f, 0.88f),
                Modulated(scale, bias, 0.090, 0.56f, 0.95f),
            ];
            break;
        case HPUpgradeSpark:
            events = @[
                bpp_continuous(0.0, 0.100, 1.0f, 0.50f),
                Modulated(scale, bias, 0.108, 0.78f, 0.92f),
            ];
            curves = @[
                bpp_curve_reset(
                    CHHapticDynamicParameterIDHapticIntensityControl,
                    0.0, 0.18f, 0.100, 0.58f, 0.102, 1.0f
                ),
                bpp_curve_reset(
                    CHHapticDynamicParameterIDHapticSharpnessControl,
                    0.0, -0.25f, 0.100, 0.28f, 0.102, 0.0f
                ),
            ];
            break;
        case HPSoftReject:
            events = @[
                Modulated(scale, bias, 0.0, 0.42f, 0.18f),
                Modulated(scale, bias, 0.075, 0.30f, 0.10f),
            ];
            break;
        case HPImpactWin:
            events = @[
                Modulated(scale, bias, 0.0, 0.98f, 0.18f),
                bpp_continuous(0.014, 0.140, 1.0f, 0.12f),
            ];
            curves = @[
                bpp_curve(CHHapticDynamicParameterIDHapticIntensityControl, 0.014, 0.55f, 0.140, 0.0f),
            ];
            break;
        case HPImpactLoss:
            events = @[
                Modulated(scale, bias, 0.0, 0.76f, 0.14f),
                bpp_continuous(0.014, 0.105, 1.0f, 0.10f),
            ];
            curves = @[
                bpp_curve(CHHapticDynamicParameterIDHapticIntensityControl, 0.014, 0.38f, 0.105, 0.0f),
            ];
            break;
        case HPVictory:
            events = @[
                Modulated(scale, bias, 0.0, 0.44f, 0.46f),
                Modulated(scale, bias, 0.082, 0.64f, 0.68f),
                Modulated(scale, bias, 0.172, 0.92f, 0.88f),
                bpp_continuous(0.186, 0.110, 1.0f, 0.78f),
            ];
            curves = @[
                bpp_curve(CHHapticDynamicParameterIDHapticIntensityControl, 0.186, 0.34f, 0.110, 0.0f),
            ];
            break;
        case HPDefeat:
            events = @[
                Modulated(scale, bias, 0.0, 0.68f, 0.20f),
                Modulated(scale, bias, 0.110, 0.48f, 0.08f),
                bpp_continuous(0.122, 0.150, 1.0f, 0.08f),
            ];
            curves = @[
                bpp_curve(CHHapticDynamicParameterIDHapticIntensityControl, 0.122, 0.30f, 0.150, 0.0f),
            ];
            break;
        case HPStorageOpen:
            events = @[Modulated(scale, bias, 0,.60,.72), Modulated(scale, bias, .246,.78,.24)];
            break;
        case HPStorageClose:
            events = @[Modulated(scale, bias, 0,.54,.54), Modulated(scale, bias, .167,.84,.18), Modulated(scale, bias, .206,.46,.78)];
            break;
        case HPCardLand:
            events = @[Modulated(scale, bias, 0,.74,.20)];
            break;
        case HPBoardSlam: case HPSkillSlam: case HPHeavyHit: {
            BOOL skill = cue == HPSkillSlam, hit = cue == HPHeavyHit;
            double duration = skill ? .032 : hit ? .046 : .052;
            CHHapticEvent *first = Modulated(scale, bias, 0, skill ? .92 : hit ? .96 : .98, skill ? .56 : hit ? .34 : .24);
            CHHapticEvent *tail = bpp_continuous(.010, duration, 1, skill ? .48 : hit ? .16 : .14);
            events = hit ? @[first, tail] : @[first, tail, Modulated(scale, bias, skill ? .184 : .083, .42, skill ? .74 : .36)];
            curves = @[bpp_curve_reset(CHHapticDynamicParameterIDHapticIntensityControl,
                .010, (skill ? .26 : hit ? .48 : .42) * scale, duration, 0, duration + .004, 1)];
            break;
        }
        default:
            return nil;
    }

    NSError *err = nil;
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:events
                                                       parameterCurves:curves
                                                                 error:&err];
    if (!pattern) return nil;
    g_patterns[cue] = pattern;
    return pattern;
}


void BPPHapticsRegisterLifecycle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NSDictionary *info = note.userInfo;
                BPPDebugLog(@"haptics", [NSString stringWithFormat:@"interruption type=%ld options=%ld reason=%ld",
                    (long)[info[AVAudioSessionInterruptionTypeKey] integerValue],
                    (long)[info[AVAudioSessionInterruptionOptionKey] integerValue],
                    (long)[info[AVAudioSessionInterruptionReasonKey] ?: @(-1) integerValue]]);
            }];
    });
}

static void LogEngine(NSString *phase, double elapsed, NSError *error) {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    BPPDebugLog(@"haptics", [NSString stringWithFormat:
        @"engine=%@ created=%d started=%d ms=%.2f error=%ld category=%@ mode=%@ options=%lu otherPlaying=%d outputVol=%.2f",
        phase, g_engine != nil, g_engine_started, elapsed, (long)error.code, session.category, session.mode,
        (unsigned long)session.categoryOptions, session.otherAudioPlaying, session.outputVolume]);
}

static CHHapticEngine *bpp_ios_ensure_engine(NSError **error) {
    if (!g_core_checked) {
        g_core_checked = YES;
        g_core_supported = [CHHapticEngine capabilitiesForHardware].supportsHaptics;
    }
    if (!g_core_supported) return nil;

    if (!g_engine) {
        CHHapticEngine *engine = [[CHHapticEngine alloc] initAndReturnError:error];
        if (!engine) return nil;
        engine.playsHapticsOnly = YES;
        engine.autoShutdownEnabled = YES;
        __weak CHHapticEngine *owner = engine;
        engine.stoppedHandler = ^(CHHapticEngineStoppedReason reason) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!owner || owner != g_engine) return;
                g_engine_started = NO;
                ClearPlayers();
                BPPDebugLog(@"haptics", [NSString stringWithFormat:@"stopped reason=%ld", (long)reason]);
            });
        };
        engine.resetHandler = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!owner || owner != g_engine) return;
                g_engine_started = NO;
                ClearPlayers();
                BPPDebugLog(@"haptics", @"reset");
            });
        };
        g_engine = engine;
    }
    return g_engine;
}

static BOOL bpp_ios_try_core_haptics(int cue, BOOL prepare_only, float scale, float bias) {
    @try {
        NSError *err = nil;
        CHHapticEngine *engine = g_engine;
        if (!g_engine_started) {
            BOOL trace = !g_core_checked && BPPDebugLogIsEnabled();
            if (trace) LogEngine(@"before", 0, nil);
            double start = trace ? CACurrentMediaTime() : 0;
            @try {
                engine = bpp_ios_ensure_engine(&err);
                g_engine_started = engine && [engine startAndReturnError:&err];
            } @finally {
                if (trace) LogEngine(@"after", (CACurrentMediaTime() - start) * 1000, err);
            }
            if (!g_engine_started) return NO;
        }
        CHHapticPattern *pattern = bpp_ios_pattern_for(cue, scale, bias);
        if (!pattern) return NO;
        if (!players[cue]) players[cue] = [engine createPlayerWithPattern:pattern error:&err];
        id<CHHapticPatternPlayer> player = players[cue];
        if (!player) return NO;
        if (prepare_only) return YES;
        if ([player startAtTime:CHHapticTimeImmediate error:&err]) return YES;

        g_engine_started = NO;
        ClearPlayers();
        if (![engine startAndReturnError:&err]) return NO;
        g_engine_started = YES;
        player = players[cue] = [engine createPlayerWithPattern:pattern error:&err];
        return player != nil && [player startAtTime:CHHapticTimeImmediate error:&err];
    } @catch (NSException *exception) {
        (void)exception;
        g_engine_started = NO;
        return NO;
    }
}

static void bpp_ios_perform_uikit_fallback(int cue, BOOL prepare_only) {
    switch (cue) {
        case HPSoftTick:
        case HPButtonTap:
        case HPCoinClink:
        case HPReroll: {
            if (!g_rigid_gen)
                g_rigid_gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleRigid];
            if (prepare_only) { [g_rigid_gen prepare]; return; }
            CGFloat intensity = (cue == HPSoftTick) ? 0.50 :
                                (cue == HPButtonTap) ? 0.68 : 0.82;
            [g_rigid_gen impactOccurredWithIntensity:intensity];
            return;
        }
        case HPStorageOpen: case HPStorageClose: case HPCardLand:
        case HPCardDrop:
        case HPSoftReject: {
            if (!g_soft_gen)
                g_soft_gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
            if (prepare_only) { [g_soft_gen prepare]; return; }
            [g_soft_gen impactOccurredWithIntensity:(cue == HPCardDrop ? 0.85 : 0.65)];
            return;
        }
        case HPEventSelect:
        case HPUpgradeSpark:
        case HPImpactLoss: {
            if (!g_medium_gen)
                g_medium_gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            if (prepare_only) { [g_medium_gen prepare]; return; }
            CGFloat intensity = (cue == HPEventSelect) ? 0.72 : 0.92;
            [g_medium_gen impactOccurredWithIntensity:intensity];
            return;
        }
        case HPBoardSlam: case HPSkillSlam: case HPHeavyHit:
        case HPImpactWin: {
            if (!g_heavy_gen)
                g_heavy_gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
            if (prepare_only) { [g_heavy_gen prepare]; return; }
            [g_heavy_gen impactOccurredWithIntensity:1.0];
            return;
        }
        case HPVictory:
        case HPDefeat: {
            if (!g_notification_gen)
                g_notification_gen = [[UINotificationFeedbackGenerator alloc] init];
            if (prepare_only) { [g_notification_gen prepare]; return; }
            UINotificationFeedbackType type = (cue == HPVictory)
                ? UINotificationFeedbackTypeSuccess
                : UINotificationFeedbackTypeError;
            [g_notification_gen notificationOccurred:type];
            return;
        }
        default:
            return;
    }
}


void BPPHapticsSetActive(bool value) {
    active = value;
    fallback = false;
    if (!active) { g_engine_started = NO; ClearPlayers(); }
}

void BPPHapticsPlay(HPCue cue, bool prepare) {
    BPPHapticsBeat((HPBeat){.cue=cue, .scale=1}, prepare);
}

void BPPHapticsBeat(HPBeat beat, bool prepare) {
    HPPattern pattern = HPWave(beat.cue);
    if (!active || !NSThread.isMainThread || !bpp_ios_app_active() || pattern >= HPPatternCount) return;
    if (bpp_ios_try_core_haptics(pattern, prepare, beat.scale, beat.bias)) {
        if (!prepare) submitted = true;
        fallback = false;
        return;
    }
    g_engine_started = NO;
    ClearPlayers();
    if (!fallback) BPPDebugLog(@"haptics", [NSString stringWithFormat:@"fallback pattern=%d supported=%d", pattern, g_core_supported]);
    fallback = true;
    bpp_ios_perform_uikit_fallback(pattern, prepare);
}

BPPHapticsHealth BPPHapticsGetHealth(void) {
    return (BPPHapticsHealth){g_core_supported, g_engine_started, fallback};
}
