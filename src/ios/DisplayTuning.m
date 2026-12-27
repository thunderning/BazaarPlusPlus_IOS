#import "DisplayTuning.h"
#import "QoL.h"
#import "BundleUploader.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>

static void TuneScale(int percent) {
    static GCHandle saved;
    static float original;
    if (!saved && percent == 100) return;
    Object *asset = UnityStaticGetter(FindClass("UnityEngine.Rendering", "GraphicsSettings"), "get_currentRenderPipeline");
    Object *previous = saved ? unity.gchandle_get_target(saved) : NULL;
    if (saved && (asset != previous || percent == 100)) {
        UnitySetArg(previous, "set_renderScale", &original);
        unity.gchandle_free(saved);
        saved = 0;
        BPPDebugLog(@"display", @"scale restore");
    }
    float current, wanted = percent / 100.f;
    if (percent == 100 || !UnityIsKind(asset, FindClass("UnityEngine.Rendering.Universal", "UniversalRenderPipelineAsset")) ||
        !UnityUnboxFloat(Get(asset, "get_renderScale"), &current) || !isfinite(current) ||
        fabsf(current - wanted) < .001f) return;
    if (!saved) {
        saved = unity.gchandle_new(asset, false);
        if (!saved) return;
        original = current;
    }
    UnitySetArg(asset, "set_renderScale", &wanted);
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"display", [NSString stringWithFormat:@"scale=%d", percent]);
}

// Only write instance fields after validating the managed primitive type.
static BOOL WritePrimitive(Object *owner, const char *name, const char *type, void *value) {
    void (*writeField)(Object *, FieldInfo *, void *) = dlsym(RTLD_DEFAULT, "il2cpp_field_set_value");
    FieldInfo *field = owner ? unity.class_get_field_from_name(unity.object_get_class(owner), name) : NULL;
    if (!writeField || !field || (unity.field_get_flags(field) & 0x10) ||
        unity.class_from_type(unity.field_get_type(field)) != FindClass("System", type)) return NO;
    writeField(owner, field, value);
    return YES;
}

static int PreferenceTarget(void) {
    Object *prefs = UnityStaticGetter(FindClass("", "PlayerPreferences"), "get_Data");
    Object *sync = Get(prefs, "get_VideoSynchronization");
    if (!sync) return 0;
    if (UnityUnboxBool(sync)) {
        Object *resolution = UnityStaticGetter(FindClass("UnityEngine", "Screen"), "get_currentResolution");
        uint32_t numerator = 0, denominator = 0;
        if (UnityIsKind(resolution, FindClass("UnityEngine", "Resolution"))) {
            Object *ratio = UnityFieldObject(resolution, "m_RefreshRate");
            if (UnityIsKind(ratio, FindClass("UnityEngine", "RefreshRate"))) {
                numerator = UnityBoxedUInt(UnityFieldObject(ratio, "numerator")).unsignedIntValue;
                denominator = UnityBoxedUInt(UnityFieldObject(ratio, "denominator")).unsignedIntValue;
            }
        }
        return FrameTarget(YES, denominator ? (int)lrint((double)numerator / denominator) :
            (int)UIScreen.mainScreen.maximumFramesPerSecond, 0);
    }
    int32_t target = 0;
    UnityReadInt32(Get(prefs, "get_TargetFramerate"), &target);
    return FrameTarget(NO, 0, target);
}

static void TuneFrames(NSArray<NSValue *> *(*findAll)(ClassInfo *), int request, BOOL priority) {
    static NSMutableDictionary<NSValue *, NSNumber *> *held;
    static NSMutableDictionary<NSNumber *, NSNumber *> *timings;
    static BOOL ownsTarget;
    static int originalTarget, writtenTarget;
    BOOL enabled = BPPFrameControlEnabled(request, priority);
    if (!enabled && !ownsTarget && !held.count && !timings.count) return;

    Object *controller = NULL, *quality = NULL;
    BOOL capped = NO, adaptive = NO;
    float baseline = 0;
    if (enabled) {
        for (NSValue *entry in findAll(FindClass("TheBazaar.QualityFramework", "PerformanceController"))) {
            Object *candidate = entry.pointerValue;
            BOOL initialized = NO;
            if (!UnityFieldBool(candidate, "_isInitialized", &initialized) || !initialized ||
                !Method(unity.object_get_class(candidate), "ApplySettings", 0) ||
                !UnityFieldBool(candidate, "_adaptivePerformanceIsActive", &adaptive) || adaptive) continue;
            quality = UnityFieldObject(candidate, "_currentQualitySetting");
            if (!UnityFieldBool(quality, "DynamicFrameCapping", &capped) ||
                !UnityFieldFloat(candidate, "_targetFrameTimeing", &baseline)) continue;
            controller = candidate;
            break;
        }
    }
    // Capture the pre-hold target before ApplySettings can replace it.
    ClassInfo *app = FindClass("UnityEngine", "Application");
    int before;
    if (!UnityReadInt32(UnityStaticGetter(app, "get_targetFrameRate"), &before)) return;
    if (!controller) {
        BOOL reapply = held.count > 0;
        bool on = true;
        for (NSValue *key in held.allKeys) {
            GCHandle handle = BPPHandleFromNumber(held[key]);
            if (!handle) {
                [held removeObjectForKey:key];
                continue;
            }
            if (!WritePrimitive(unity.gchandle_get_target(handle), "DynamicFrameCapping", "Boolean", &on)) continue;
            unity.gchandle_free(handle);
            [held removeObjectForKey:key];
        }
        if (held.count) return;
        for (NSNumber *key in timings.allKeys) {
            GCHandle handle = BPPHandleFromNumber(key);
            if (!handle) {
                [timings removeObjectForKey:key];
                continue;
            }
            Object *controller = unity.gchandle_get_target(handle);
            float original = timings[key].floatValue;
            BOOL ready = NO;
            if (reapply && UnityFieldBool(controller, "_isInitialized", &ready) && ready)
                Get(controller, "ApplySettings");
            if (controller && !WritePrimitive(controller, "_targetFrameTimeing", "Single", &original)) continue;
            unity.gchandle_free(handle);
            [timings removeObjectForKey:key];
            BPPDebugLog(@"display", @"cap and timing restored");
        }
        // Explicit modes still set the application target on adaptive or absent controllers.
        if (!request) {
            if (ownsTarget && before == writtenTarget &&
                !UnityStaticSetter1(app, "set_targetFrameRate", &originalTarget)) return;
            ownsTarget = NO;
            return;
        }
    }

    if (!ownsTarget) originalTarget = before;
    if (controller) {
        NSNumber *owner = nil;
        for (NSNumber *handle in timings) {
            GCHandle saved = BPPHandleFromNumber(handle);
            if (saved && unity.gchandle_get_target(saved) == controller) {
                owner = handle;
                break;
            }
        }
        if (!owner) {
            GCHandle handle = unity.gchandle_new(controller, false);
            if (!handle) return;
            owner = @(handle);
            if (!timings) timings = [NSMutableDictionary dictionary];
        }
        timings[owner] = QoLSavedTiming(timings[owner], baseline);
        NSValue *key = [NSValue valueWithPointer:quality];
        if (CapChange(enabled, adaptive, capped, held[key] != nil) < 0) {
            if (!held) held = [NSMutableDictionary dictionary];
            if (!held[key]) {
                GCHandle handle = unity.gchandle_new(quality, false);
                if (!handle) return;
                held[key] = @(handle);
            }
            bool off = false;
            if (!WritePrimitive(quality, "DynamicFrameCapping", "Boolean", &off)) return;
            Get(controller, "ApplySettings");
            BPPDebugLog(@"display", @"cap held");
        }
    }

    int target = request ?: MIN(PreferenceTarget(), 120);
    int current;
    if (!UnityReadInt32(UnityStaticGetter(app, "get_targetFrameRate"), &current)) return;
    if (target <= 0) {
        if (current != before) {
            ownsTarget = YES;
            writtenTarget = current;
        }
        return;
    }
    if (current != target && !UnityStaticSetter1(app, "set_targetFrameRate", &target)) return;
    ownsTarget = YES;
    writtenTarget = target;
    if (controller) {
        float ms = 1000.f / target, old;
        if (UnityFieldFloat(controller, "_targetFrameTimeing", &old) && fabsf(ms - old) > .01f)
            WritePrimitive(controller, "_targetFrameTimeing", "Single", &ms);
    }
}

static void LogFrameTarget(int request) {
    static int lastRequest = -1, lastRead;
    static BOOL lastValid;
    if (!BPPDebugLogIsEnabled()) {
        lastRequest = -1;
        return;
    }
    int actual = 0;
    BOOL valid = UnityReadInt32(UnityStaticGetter(FindClass("UnityEngine", "Application"),
                                                "get_targetFrameRate"), &actual);
    if (request == lastRequest && valid == lastValid && actual == lastRead) return;
    lastRequest = request;
    lastValid = valid;
    lastRead = actual;
    BPPDebugLog(@"display", [NSString stringWithFormat:@"fps=%d read=%@", request,
                             valid ? @(actual).stringValue : @"--"]);
}

static BOOL SetSamples(Object *asset, int value) {
    const MethodInfo *method = Method(unity.object_get_class(asset), "set_msaaSampleCount", 1);
    if (!method) return NO;
    BOOL ok = NO;
    Call(method, asset, (void *[]){&value}, &ok);
    return ok;
}

static void TuneSamples(BOOL limited) {
    static BPPSampleOverride quality, pipeline;
    static GCHandle handle;
    if (!limited && !quality.held && !handle) return;
    ClassInfo *settings = FindClass("UnityEngine", "QualitySettings");
    Object *asset = UnityStaticGetter(FindClass("UnityEngine.Rendering", "GraphicsSettings"),
                                      "get_currentRenderPipeline");
    Object *previous = handle ? unity.gchandle_get_target(handle) : NULL;
    int aa, samples;
    if (handle && (previous != asset || !limited)) {
        if (previous && pipeline.held) {
            if (!UnityReadInt32(Get(previous, "get_msaaSampleCount"), &samples)) return;
            int restore = BPPSampleRequest(&pipeline, false, samples, 1);
            if (restore != samples && !SetSamples(previous, restore)) return;
        }
        unity.gchandle_free(handle);
        handle = 0;
        pipeline.held = false;
    }
    // Read both before writing either. URP may synchronize the quality setting.
    BOOL hasSamples = limited &&
        UnityIsKind(asset, FindClass("UnityEngine.Rendering.Universal", "UniversalRenderPipelineAsset")) &&
        UnityReadInt32(Get(asset, "get_msaaSampleCount"), &samples);
    if (UnityReadInt32(UnityStaticGetter(settings, "get_antiAliasing"), &aa)) {
        int next = BPPSampleRequest(&quality, limited, aa, 0);
        if (next != aa && UnityStaticSetter1(settings, "set_antiAliasing", &next))
            quality.held = limited;
    }
    if (!hasSamples) return;
    int next = BPPSampleRequest(&pipeline, true, samples, 1);
    if (next == samples) return;
    if (!handle) handle = unity.gchandle_new(asset, false);
    if (handle && SetSamples(asset, next)) pipeline.held = true;
}

static double lastTouch;
static BOOL touching;

void BPPDisplayCancelTouch(void) {
    touching = NO;
}

void BPPDisplayTouch(BOOL active) {
    lastTouch = NSProcessInfo.processInfo.systemUptime;
    touching = active;
}

static void TuneInterval(BPPIdleState *idle, BOOL due) {
    if (!due && !idle->ownsInterval) return;
    ClassInfo *render = FindClass("UnityEngine.Rendering", "OnDemandRendering");
    int current, fps = 0;
    if (!UnityReadInt32(UnityStaticGetter(render, "get_renderFrameInterval"), &current)) return;
    if (due) {
        if (!UnityReadInt32(UnityStaticGetter(FindClass("UnityEngine", "Application"),
                                              "get_targetFrameRate"), &fps)) return;
        fps = BPPIdleFPS(fps, fps > 0 ? 0 : PreferenceTarget(), (int)UIScreen.mainScreen.maximumFramesPerSecond);
    }
    int next = BPPIntervalRequest(idle, due, fps, current);
    if (next && UnityStaticSetter1(render, "set_renderFrameInterval", &next)) {
        idle->ownsInterval = next == 2;
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"display", [NSString stringWithFormat:@"interval=%d", next]);
    }
}

void BPPDisplayTick(NSArray<NSValue *> *(*findAll)(ClassInfo *), double now,
                    BPPDisplayContext context, uintptr_t state) {
    static double nextPower, nextSettings, nextCheck;
    static BOOL limited, priority;
    static int mode, previousRequest = -1;
    static BPPIdleState idle;
    if (context == BPPPanel) BPPDisplayCancelTouch();
    // Give the newly uncovered game a fresh activity window even after a long panel visit.
    if (!lastTouch || touching || (idle.context == BPPPanel && context != BPPPanel)) lastTouch = now;
    BOOL powerChanged = NO;
    if (now >= nextPower) {
        nextPower = now + 5;
        NSProcessInfo *process = NSProcessInfo.processInfo;
        BOOL limit = process.lowPowerModeEnabled || process.thermalState >= NSProcessInfoThermalStateSerious;
        if (limit != limited) {
            limited = limit;
            powerChanged = YES;
            BPPBundleSetPowerDeferred(limit);
            BPPDebugLog(@"display", limit ? @"power=limited" : @"power=normal");
        }
    }
    BOOL refresh = now >= nextSettings;
    if (refresh) {
        nextSettings = now + 1;
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        TuneScale(ScalePercent([defaults integerForKey:BPPScale]));
        priority = BPPFramesPreference(defaults);
        mode = BPPFramePreference(defaults);
    }
    int request = BPPRequestedFPS(mode, now - lastTouch, context);
    BOOL tuneFrames = refresh || request != previousRequest;
    if (tuneFrames) {
        TuneFrames(findAll, request, priority);
        LogFrameTarget(request);
        previousRequest = request;
    }
    if (powerChanged || tuneFrames) TuneSamples(limited);
    BOOL due = BPPIdleDue(&idle, now, lastTouch, context, state);
    if (!due || now >= nextCheck) {
        TuneInterval(&idle, due);
        nextCheck = due ? now + .25 : 0;
    }
}
