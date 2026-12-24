#import "DisplayTuning.h"
#import "QoL.h"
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

void BPPDisplayTick(NSArray<NSValue *> *(*findAll)(ClassInfo *)) {
    static NSMutableDictionary<NSValue *, NSNumber *> *held;
    static NSMutableDictionary<NSNumber *, NSNumber *> *timings;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    TuneScale(ScalePercent([defaults integerForKey:BPPScale]));
    BOOL enabled = BPPFramesPreference(defaults);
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
        for (NSNumber *key in timings.allKeys) {
            GCHandle handle = BPPHandleFromNumber(key);
            if (!handle) {
                [timings removeObjectForKey:key];
                continue;
            }
            Object *controller = unity.gchandle_get_target(handle);
            float original = timings[key].floatValue;
            BOOL ready = NO;
            if (UnityFieldBool(controller, "_isInitialized", &ready) && ready)
                Get(controller, "ApplySettings");
            if (controller && !WritePrimitive(controller, "_targetFrameTimeing", "Single", &original)) continue;
            unity.gchandle_free(handle);
            [timings removeObjectForKey:key];
            BPPDebugLog(@"display", @"cap and timing restored");
        }
        return;
    }
    for (NSValue *entry in findAll(FindClass("TheBazaar.QualityFramework", "PerformanceController"))) {
        Object *controller = entry.pointerValue;
        BOOL initialized = NO, adaptive = NO, capped = NO;
        if (!UnityFieldBool(controller, "_isInitialized", &initialized) || !initialized ||
            !Method(unity.object_get_class(controller), "ApplySettings", 0)) continue;
        if (!UnityFieldBool(controller, "_adaptivePerformanceIsActive", &adaptive) || adaptive) continue;
        Object *quality = UnityFieldObject(controller, "_currentQualitySetting");
        if (!UnityFieldBool(quality, "DynamicFrameCapping", &capped)) continue;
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
        int target = PreferenceTarget();
        if (target <= 0) return;
        ClassInfo *app = FindClass("UnityEngine", "Application");
        if (UnityBoxedInt(UnityStaticGetter(app, "get_targetFrameRate")).intValue != target)
            UnityStaticSetter1(app, "set_targetFrameRate", &target);
        float ms = 1000.f / target, old;
        if (UnityFieldFloat(controller, "_targetFrameTimeing", &old) && fabsf(ms - old) > .01f)
            WritePrimitive(controller, "_targetFrameTimeing", "Single", &ms);
        return;
    }
}
