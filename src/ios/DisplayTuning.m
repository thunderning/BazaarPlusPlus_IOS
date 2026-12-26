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
    BPPDebugLog(@"display", [NSString stringWithFormat:@"scale=%d", percent]);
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

// The explicit modes own Application.targetFrameRate only until Game is selected.
// Restore the pre-override value only while our last write is still present.
static void TuneTarget(int target, BOOL explicitMode) {
    static int original, written;
    static BOOL owned;
    if (!target && !owned) return;
    ClassInfo *app = FindClass("UnityEngine", "Application");
    int current;
    if (!UnityReadInt32(UnityStaticGetter(app, "get_targetFrameRate"), &current)) return;
    if (owned && current != written) owned = NO;
    if (!explicitMode && owned) {
        if (!target && !UnityStaticSetter1(app, "set_targetFrameRate", &original)) return;
        owned = NO;
    }
    if (target <= 0 || target == current) return;
    if (UnityStaticSetter1(app, "set_targetFrameRate", &target) && explicitMode) {
        if (!owned) original = current;
        owned = YES;
        written = target;
    }
}

static void TuneFrames(NSArray<NSValue *> *(*findAll)(ClassInfo *), int request, BOOL priority) {
    static NSMutableDictionary<NSValue *, NSNumber *> *held;
    static NSMutableDictionary<NSNumber *, NSNumber *> *timings;
    static BOOL priorityWasHeld;
    BOOL enabled = !request && priority;
    if (!enabled) {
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
    }
    if (!enabled && !request) {
        TuneTarget(0, NO);
        for (NSNumber *key in timings.allKeys) {
            GCHandle handle = BPPHandleFromNumber(key);
            if (!handle) {
                [timings removeObjectForKey:key];
                continue;
            }
            Object *controller = unity.gchandle_get_target(handle);
            float original = timings[key].floatValue;
            BOOL ready = NO;
            if (UnityFieldBool(controller, "_isInitialized", &ready) && ready && priorityWasHeld)
                Get(controller, "ApplySettings");
            if (controller && !WritePrimitive(controller, "_targetFrameTimeing", "Single", &original)) continue;
            unity.gchandle_free(handle);
            [timings removeObjectForKey:key];
            BPPDebugLog(@"display", @"cap and timing restored");
        }
        if (!timings.count) priorityWasHeld = NO;
        return;
    }
    TuneTarget(request, request != 0);
    for (NSValue *entry in findAll(FindClass("TheBazaar.QualityFramework", "PerformanceController"))) {
        Object *controller = entry.pointerValue;
        BOOL initialized = NO, adaptive = NO, capped = NO;
        if (!UnityFieldBool(controller, "_isInitialized", &initialized) || !initialized ||
            !Method(unity.object_get_class(controller), "ApplySettings", 0)) continue;
        Object *quality = NULL;
        if (enabled) {
            if (!UnityFieldBool(controller, "_adaptivePerformanceIsActive", &adaptive) || adaptive) continue;
            quality = UnityFieldObject(controller, "_currentQualitySetting");
            if (!UnityFieldBool(quality, "DynamicFrameCapping", &capped)) continue;
            priorityWasHeld = YES;
        }
        // ApplySettings can change timing before our explicit write.
        float baseline;
        if (!UnityFieldFloat(controller, "_targetFrameTimeing", &baseline)) continue;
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
        if (enabled && CapChange(enabled, adaptive, capped, held[key] != nil) < 0) {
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
        int target = request ?: MIN(PreferenceTarget(), 120);
        if (target <= 0) return;
        if (!request) TuneTarget(target, NO);
        float ms = 1000.f / target, old;
        if (UnityFieldFloat(controller, "_targetFrameTimeing", &old) && fabsf(ms - old) > .01f)
            WritePrimitive(controller, "_targetFrameTimeing", "Single", &ms);
        return;
    }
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
        BPPDebugLog(@"display", next == 2 ? @"interval=2" : @"interval=1");
    }
}

void BPPDisplayTick(NSArray<NSValue *> *(*findAll)(ClassInfo *), double now,
                    BPPDisplayContext context, uintptr_t state) {
    static double nextPower, nextSettings, nextCheck;
    static BOOL limited, priority;
    static int mode, previousRequest = -1;
    static BPPIdleState idle;
    if (!lastTouch || touching) lastTouch = now;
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
        if (request != previousRequest)
            BPPDebugLog(@"display", [NSString stringWithFormat:@"fps=%d", request]);
        previousRequest = request;
    }
    if (powerChanged || tuneFrames) TuneSamples(limited);
    BOOL due = BPPIdleDue(&idle, now, lastTouch, context, state);
    if (!due || now >= nextCheck) {
        TuneInterval(&idle, due);
        nextCheck = due ? now + .25 : 0;
    }
}
