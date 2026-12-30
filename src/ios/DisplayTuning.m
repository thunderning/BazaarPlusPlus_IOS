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

static const char *urpNamespace = "UnityEngine.Rendering.Universal";

static BOOL TypedAccessor(const MethodInfo *method, BOOL isStatic, ClassInfo *type, BOOL setter) {
    if (!method || !type || !!(unity.method_get_flags(method, NULL) & 0x10) != isStatic) return NO;
    const Type *value = setter ? unity.method_get_param(method, 0) : unity.method_get_return_type(method);
    return value && unity.class_from_type(value) == type;
}

// Only the scalar properties below use this path. Never pass an unverified enum layout to IL2CPP.
static NSString *TuneProperty(BPPQualityOverride *saved, BPPQualityOption option, Object *owner,
                              ClassInfo *type, const char *getter, const char *setter,
                              BOOL reduce, int scale, int linear) {
    ClassInfo *cls = owner ? unity.object_get_class(owner) : FindClass("UnityEngine", "QualitySettings");
    uint32_t alignment;
    if (!cls || !type) return @"miss-type";
    if (!unity.class_is_valuetype(type) || unity.class_value_size(type, &alignment) != 4) return @"type-size";
    const MethodInfo *get = Method(cls, getter, 0), *set = Method(cls, setter, 1);
    if (!get) return @"miss-get";
    if (!TypedAccessor(get, !owner, type, NO)) return @"type-get";
    if (!owner && !unity.class_is_inited(cls) && Method(cls, ".cctor", 0)) return @"cold";
    Object *boxed = owner ? Get(owner, getter) : UnityStaticGetter(cls, getter);
    if (!boxed) return @"read-failed";
    if (unity.object_get_class(boxed) != type) return @"type-box";
    BOOL distance = option == BPPShadowDistance;
    double current = distance ? (double)*(float *)unity.object_unbox(boxed) : *(int32_t *)unity.object_unbox(boxed);
    if (!isfinite(current) || current < 0) return @"invalid";
    if (!TypedAccessor(set, !owner, type, YES))
        return BPPDebugLogIsEnabled() ? [NSString stringWithFormat:@"%g(%@)", current, set ? @"type-set" : @"miss-set"] : nil;
    BPPQualityOverride next = *saved;
    double wanted = BPPQualityRequest(&next, option, current, reduce, false, scale, linear);
    if (wanted != current) {
        float f = (float)wanted;
        int32_t n = distance ? 0 : (int32_t)wanted;
        void *arg = distance ? (void *)&f : (void *)&n;
        BOOL ok = NO;
        if (owner) Call(set, owner, &arg, &ok);
        else ok = UnityStaticSetter1(cls, setter, arg);
        if (!ok) return BPPDebugLogIsEnabled() ? [NSString stringWithFormat:@"%g(write-failed)", current] : nil;
    }
    if (next.held != saved->held && BPPDebugLogIsEnabled())
        BPPDebugLog(@"display", [NSString stringWithFormat:@"%s held=%d", getter + 4, next.held]);
    *saved = next;
    if (owner || !BPPDebugLogIsEnabled()) return nil;
    // A successful invocation alone does not confirm that Unity kept the requested value.
    if (wanted != current) {
        Object *actual = UnityStaticGetter(cls, getter);
        if (!actual || unity.object_get_class(actual) != type) return @"readback-failed";
        current = distance ? (double)*(float *)unity.object_unbox(actual) : *(int32_t *)unity.object_unbox(actual);
        if (current != wanted) return [NSString stringWithFormat:@"%g(wanted=%g)", current, wanted];
    }
    return next.held ? [NSString stringWithFormat:@"%g->%g(held)", next.original, current] : @(current).stringValue;
}

// A GC handle keeps the managed wrapper alive after Unity destroys its native object.
static BOOL PipelineObjectAlive(Object *object) {
    if (!object) return NO;
    Object *ptr = UnityFieldObject(object, "m_CachedPtr") ?: Get(object, "GetCachedPtr");
    if (UnityIsClass(ptr, "IntPtr")) return *(uintptr_t *)unity.object_unbox(ptr) != 0;
    ClassInfo *base = FindClass("UnityEngine", "Object");
    const MethodInfo *alive = Overload(base, "op_Implicit", 1, 0, base);
    return TypedAccessor(alive, YES, FindClass("System", "Boolean"), NO) &&
        UnityUnboxBool(Call(alive, NULL, (void *[]){object}, NULL));
}

static NSString *TuneFeature(Object *feature, NSMutableDictionary<NSValue *, NSNumber *> *held, BOOL reduce) {
    NSValue *key = [NSValue valueWithPointer:feature];
    GCHandle handle = BPPHandleFromNumber(held[key]);
    ClassInfo *cls = unity.object_get_class(feature), *boolean = FindClass("System", "Boolean");
    const MethodInfo *get = Method(cls, "get_isActive", 0), *set = Method(cls, "SetActive", 1);
    if (!get || !set) return @"miss-accessor";
    if (!TypedAccessor(get, NO, boolean, NO) || !TypedAccessor(set, NO, boolean, YES)) return @"type";
    Object *value = Get(feature, "get_isActive");
    if (!UnityIsClass(value, "Boolean")) return @"read-failed";
    bool current = UnityUnboxBool(value);
    // Only active features are acquired, so each saved handle represents an original true value.
    BPPQualityOverride saved = {.original = 1, .held = handle != 0};
    bool wanted = BPPQualityRequest(&saved, BPPSSAO, current, reduce, false, 100, 0);
    if (wanted != current) {
        GCHandle acquired = reduce && !handle ? unity.gchandle_new(feature, false) : 0;
        if (reduce && !handle && !acquired) return @"handle-failed";
        BOOL ok = NO;
        Call(set, feature, (void *[]){&wanted}, &ok);
        if (!ok) {
            if (acquired) unity.gchandle_free(acquired);
            return @"write-failed";
        }
        if (acquired) held[key] = @(acquired);
    }
    if (!reduce && handle) {
        unity.gchandle_free(handle);
        [held removeObjectForKey:key];
    }
    return nil;
}

static NSString *TunePipeline(BOOL reduce, int scale) {
    static GCHandle owner;
    static BPPQualityOverride filter;
    static NSMutableDictionary<NSValue *, NSNumber *> *features;
    if (!owner && !reduce && scale == 100) return @"off";
    NSString *status = reduce ? @"miss-asset" : @"off";
    Object *asset = UnityStaticGetter(FindClass("UnityEngine.Rendering", "GraphicsSettings"),
                                      "get_currentRenderPipeline");
    if (!UnityIsKind(asset, FindClass(urpNamespace, "UniversalRenderPipelineAsset")) ||
        !PipelineObjectAlive(asset)) asset = NULL;
    Object *previous = owner ? unity.gchandle_get_target(owner) : NULL;
    BOOL changed = previous != asset || (owner && !previous);
    NSUInteger count = features.count;
    if (changed || !reduce) {
        for (NSValue *key in features.allKeys) {
            GCHandle h = BPPHandleFromNumber(features[key]);
            Object *feature = h ? unity.gchandle_get_target(h) : NULL;
            if (PipelineObjectAlive(feature)) {
                TuneFeature(feature, features, NO);
            } else {
                if (h) unity.gchandle_free(h);
                [features removeObjectForKey:key];
            }
        }
    }
    ClassInfo *type = FindClass(urpNamespace, "UpscalingFilterSelection");
    if (filter.held && (changed || scale == 100)) {
        if (PipelineObjectAlive(previous))
            TuneProperty(&filter, BPPUpscaling, previous, type, "get_upscalingFilter", "set_upscalingFilter", NO, 100, 0);
        else filter.held = false;
    }
    if (owner && (changed || (!reduce && scale == 100))) {
        if (features.count || filter.held) return @"restore-pending";
        unity.gchandle_free(owner);
        owner = 0;
    }
    if (asset && (reduce || scale < 100)) {
        if (!owner) owner = unity.gchandle_new(asset, false);
        if (!owner) return @"handle-failed";
        if (scale < 100 && type) {
            uint32_t alignment;
            Object *linear = unity.class_get_parent(type) == FindClass("System", "Enum") &&
                unity.class_value_size(type, &alignment) == 4 ? UnityNamedEnum(type, "Linear") : NULL;
            if (linear) TuneProperty(&filter, BPPUpscaling, asset, type, "get_upscalingFilter",
                "set_upscalingFilter", NO, scale, *(int32_t *)unity.object_unbox(linear));
        }
        ClassInfo *ssao = reduce ? FindClass(urpNamespace, "ScreenSpaceAmbientOcclusion") : NULL;
        if (reduce && !ssao) status = @"miss-type";
        if (ssao) {
            if (!features) features = [NSMutableDictionary dictionary];
            ClassInfo *data = FindClass(urpNamespace, "ScriptableRendererData");
            ClassInfo *base = FindClass(urpNamespace, "ScriptableRendererFeature");
            NSArray *renderers = UnityObjectsInList(UnityFieldObject(asset, "m_RendererDataList"), data);
            NSUInteger found = 0;
            status = renderers ? nil : @"miss-data";
            for (NSValue *row in renderers) {
                Object *list = UnityFieldObject(row.pointerValue, "m_RendererFeatures");
                NSArray *entries = UnityObjectsInList(list, base);
                if (!entries) status = @"miss-features";
                for (NSValue *entry in entries) {
                    if (!UnityIsKind(entry.pointerValue, ssao) || !PipelineObjectAlive(entry.pointerValue)) continue;
                    found++;
                    status = TuneFeature(entry.pointerValue, features, YES) ?: status;
                }
            }
            if (!status && BPPDebugLogIsEnabled())
                status = [NSString stringWithFormat:@"%lu(found),%lu(held)", (unsigned long)found, (unsigned long)features.count];
        }
    }
    if (count != features.count && BPPDebugLogIsEnabled())
        BPPDebugLog(@"display", [NSString stringWithFormat:@"ssao held=%lu", (unsigned long)features.count]);
    return status;
}

static void TuneQuality(BOOL reduce, int scale) {
    static BPPQualityOverride upload, mip, shadows, distance;
    static NSString *lastProbe;
    BOOL probe = BPPDebugLogIsEnabled();
    NSString *buffer = nil, *limit = nil, *shadow = nil, *dist = nil;
    if (probe || reduce || upload.held || mip.held || shadows.held || distance.held) {
        ClassInfo *integer = FindClass("System", "Int32");
        buffer = TuneProperty(&upload, BPPUploadBuffer, NULL, integer, "get_asyncUploadBufferSize",
                              "set_asyncUploadBufferSize", reduce, scale, 0);
        limit = TuneProperty(&mip, BPPMipmapLimit, NULL, integer, "get_globalTextureMipmapLimit",
                             "set_globalTextureMipmapLimit", reduce, scale, 0);
        shadow = TuneProperty(&shadows, BPPShadows, NULL, FindClass("UnityEngine", "ShadowQuality"),
                              "get_shadows", "set_shadows", reduce, scale, 0);
        dist = TuneProperty(&distance, BPPShadowDistance, NULL, FindClass("System", "Single"),
                            "get_shadowDistance", "set_shadowDistance", reduce, scale, 0);
    }
    NSString *ssao = TunePipeline(reduce, scale);
    if (!probe) { lastProbe = nil; return; }
    NSString *line = [NSString stringWithFormat:
        @"quality probe reduce=%d upload=%@ mip=%@ shadows=%@ shadowDist=%@ ssao=%@",
        reduce, buffer, limit, shadow, dist, ssao];
    if (![line isEqual:lastProbe]) {
        BPPDebugLog(@"display", line);
        lastProbe = line;
    }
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
    static int mode, previousRequest = -1, scale = 100;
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
        scale = ScalePercent([defaults integerForKey:BPPScale]);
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
    if (powerChanged || tuneFrames) {
        TuneScale(scale);
        TuneSamples(limited);
        TuneQuality(limited || priority, scale);
    }
    BOOL due = BPPIdleDue(&idle, now, lastTouch, context, state);
    if (!due || now >= nextCheck) {
        TuneInterval(&idle, due);
        nextCheck = due ? now + .25 : 0;
    }
}
