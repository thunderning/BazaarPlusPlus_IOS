#import "CombatStatus.h"
#import "UnityRuntime.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <math.h>

NSNotificationName const BPPCombatClockChanged = @"BPPCombatClockChanged";

static NSString *const CombatEnabledPreference = @"BPP.CombatStatus.Enabled";
static NSString *const CombatSpeedPreference = @"BPP.CombatStatus.SpeedMultiplier";
static const float SpeedSteps[] = {0.5f, 0.67f, 1.0f};
static const int VaultReadIntervalFrames = 5;
static const int VaultMissIntervalFrames = 30;
static const int VaultStableThreshold = 2;

#define COMBAT_API(X) \
    X(class_is_inited, bool, (const ClassInfo *)) \
    X(class_get_name, const char *, (ClassInfo *)) \
    X(class_get_parent, ClassInfo *, (ClassInfo *)) \
    X(class_is_valuetype, bool, (ClassInfo *)) \
    X(class_get_rank, uint32_t, (ClassInfo *)) \
    X(class_get_element_class, ClassInfo *, (ClassInfo *)) \
    X(class_value_size, int32_t, (ClassInfo *, uint32_t *)) \
    X(field_get_flags, int, (FieldInfo *)) \
    X(field_get_offset, size_t, (FieldInfo *)) \
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
    X(string_length, int32_t, (Object *)) \
    X(string_chars, const uint16_t *, (Object *))

#define MEMBER(name, result, args) result (*name) args;
static struct { COMBAT_API(MEMBER) } cs;
#undef MEMBER

static BOOL BindCombatAPI(void) {
    if (!BindUnity()) return NO;
#define BIND(name, result, args) \
    if (!cs.name) cs.name = (__typeof__(cs.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!cs.name) return NO;
    COMBAT_API(BIND)
#undef BIND
    return YES;
}

static BOOL IsClass(Object *object, const char *name) {
    return object && unity.object_get_class(object) == FindClass("System", name);
}

static BOOL BoxedTrue(Object *value) {
    return IsClass(value, "Boolean") && *(const bool *)unity.object_unbox(value);
}

static NSNumber *BoxedInt(Object *value) {
    if (!IsClass(value, "Int32") && !IsClass(value, "UInt32")) return nil;
    return @(*(const int32_t *)unity.object_unbox(value));
}

static BOOL ReadFloat(Object *value, float *outFloat) {
    if (!IsClass(value, "Single")) return NO;
    float v = *(const float *)unity.object_unbox(value);
    if (!isfinite(v)) return NO;
    if (outFloat) *outFloat = v;
    return YES;
}

static NSString *ManagedStr(Object *object) {
    if (!IsClass(object, "String")) return nil;
    int32_t length = cs.string_length(object);
    const uint16_t *chars = cs.string_chars(object);
    return chars && length >= 0 && length <= 16384
        ? [[NSString alloc] initWithCharacters:chars length:(NSUInteger)length] : nil;
}

static Object *FieldObj(Object *object, const char *name) {
    if (!object) return NULL;
    FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(object), name);
    return field ? unity.field_get_value_object(field, object) : NULL;
}

static Object *StaticFieldObj(ClassInfo *klass, const char *name) {
    for (ClassInfo *cur = klass; cur; cur = cs.class_get_parent(cur)) {
        if (!cs.class_is_inited(cur) && Method(cur, ".cctor", 0)) continue;
        FieldInfo *field = unity.class_get_field_from_name(cur, name);
        if (!field || !(cs.field_get_flags(field) & 0x10)) continue;
        const Type *type = cs.field_get_type(field);
        ClassInfo *fieldClass = type ? unity.class_from_type(type) : NULL;
        if (!fieldClass || cs.class_is_valuetype(fieldClass)) continue;
        Object *val = NULL;
        cs.field_static_get_value(field, &val);
        if (val) return val;
    }
    return NULL;
}

static Object *StaticGetter(ClassInfo *klass, const char *name) {
    for (ClassInfo *cur = klass; cur; cur = cs.class_get_parent(cur)) {
        if (!cs.class_is_inited(cur) && Method(cur, ".cctor", 0)) continue;
        const MethodInfo *m = Method(cur, name, 0);
        if (m && (cs.method_get_flags(m, NULL) & 0x10)) return Call(m, NULL, NULL, NULL);
    }
    return NULL;
}

static BOOL StaticSetter1(ClassInfo *klass, const char *name, void *arg) {
    if (!klass) return NO;
    if (!cs.class_is_inited(klass) && Method(klass, ".cctor", 0)) return NO;
    const MethodInfo *m = Method(klass, name, 1);
    if (!m || !(cs.method_get_flags(m, NULL) & 0x10)) return NO;
    BOOL ok = NO;
    void *args[] = {arg};
    Call(m, NULL, args, &ok);
    return ok;
}

static BOOL IsActiveInHierarchy(Object *component) {
    if (!component) return NO;
    Object *go = Get(component, "get_gameObject");
    return go && BoxedTrue(Get(go, "get_activeInHierarchy"));
}

static Object *FindSingletonOrObject(ClassInfo *klass) {
    if (!klass) return NULL;
    Object *inst = StaticFieldObj(klass, "Instance") ?: StaticGetter(klass, "get_Instance");
    if (inst && Get(inst, "get_gameObject")) return inst;
    ClassInfo *unityObj = FindClass("UnityEngine", "Object");
    ClassInfo *sysType = FindClass("System", "Type");
    Object *typeObj = (unityObj && sysType) ? unity.type_get_object(unity.class_get_type(klass)) : NULL;
    const MethodInfo *find = typeObj ? (Overload(unityObj, "FindFirstObjectByType", 1, 0, sysType)
        ?: Overload(unityObj, "FindObjectOfType", 1, 0, sysType)) : NULL;
    if (!find || !(cs.method_get_flags(find, NULL) & 0x10)) return NULL;
    Object *found = Call(find, NULL, (void *[]){typeObj}, NULL);
    return (found && unity.class_is_assignable_from(klass, unity.object_get_class(found))) ? found : NULL;
}

static float NormalizeSpeedStep(float speed) {
    if (!isfinite(speed)) return 1.0f;
    for (size_t i = 0; i < sizeof(SpeedSteps) / sizeof(SpeedSteps[0]); i++) {
        if (fabsf(SpeedSteps[i] - speed) < 0.001f) return SpeedSteps[i];
    }
    return 1.0f;
}

static NSString *FormatSpeedText(float speed) {
    if (fabsf(speed - 0.5f) < 0.001f) return @"0.5×";
    if (fabsf(speed - 0.67f) < 0.001f) return @"0.67×";
    return @"1×";
}

static NSString *FormatElapsedMs(double ms) {
    if (!isfinite(ms) || ms < 0.0) ms = 0.0;
    long totalCentis = (long)floor(ms / 10.0 + 1e-6);
    long centis = totalCentis % 100;
    long totalSeconds = totalCentis / 100;
    long seconds = totalSeconds % 60;
    long minutes = totalSeconds / 60;
    return [NSString stringWithFormat:@"%ld:%02ld.%02ld", minutes, seconds, centis];
}

@interface CombatStatusController : NSObject
@property(nonatomic) BOOL enabled;
@property(nonatomic) float speedMultiplier;
@property(nonatomic) BOOL isCombatPlaybackActive;
@property(nonatomic) BOOL hasCompletedCombat;
@property(nonatomic) BOOL isPaused;
@property(nonatomic) double logicalElapsedMs;
@property(nonatomic) double lastCombatElapsedMs;
@property(nonatomic) BOOL wasInCombat;
@property(nonatomic) NSTimeInterval lastBeforeCanvasNow;
@property(nonatomic) int32_t lastTimeFrameCount;
@property(nonatomic) NSTimeInterval lastFallbackTickNow;

@property(nonatomic) BOOL eventsSubscribed;
@property(nonatomic) BOOL frameEventSubscribed;
@property(nonatomic) BOOL speedEventSubscribed;
@property(nonatomic) NSTimeInterval nextEventAttempt;
@property(nonatomic) GCHandle startedDelegate;
@property(nonatomic) GCHandle endedDelegate;
@property(nonatomic) GCHandle frameAdvancedDelegate;
@property(nonatomic) GCHandle speedChangedDelegate;
@property(nonatomic) int32_t processedFrames;
@property(nonatomic) int32_t speedOverrides;
@property(nonatomic) BOOL hasFrameEvents;
@property(nonatomic) uintptr_t lastFrameArg;
@property(nonatomic) NSTimeInterval combatStartedAt;
@property(nonatomic) BOOL pendingSpeedBroadcast;
@property(nonatomic) BOOL inSpeedBroadcast;
@property(nonatomic) NSString *eventHookDiag;
@property(nonatomic) NSString *lastDiagWritten;

@property(nonatomic) GCHandle gsmHandle;
@property(nonatomic) NSTimeInterval nextGsmSearch;
@property(nonatomic) GCHandle boardHandle;
@property(nonatomic) NSTimeInterval nextBoardSearch;

@property(nonatomic) uintptr_t bankAnchorPtr;
@property(nonatomic) GCHandle bankHandle;
@property(nonatomic) GCHandle platformHandle;

@property(nonatomic) CGRect vaultNormRect;
@property(nonatomic) BOOL hasVaultRect;
@property(nonatomic) CGRect pendingVaultRect;
@property(nonatomic) int pendingVaultReads;
@property(nonatomic) int vaultReadCounter;
@property(nonatomic) int vaultMissCounter;

@property(nonatomic) BOOL hasLastUi;
@property(nonatomic) BOOL lastUiVisible;
@property(nonatomic) BOOL lastUiActive;
@property(nonatomic) BOOL lastUiPaused;
@property(nonatomic) BOOL lastUiCanToggle;
@property(nonatomic) NSString *lastUiTime;
@property(nonatomic) NSString *lastUiSpeed;
@property(nonatomic) CGRect lastUiVault;
@property(nonatomic) NSString *lastUiDiag;

@property(nonatomic) BOOL lastEligible;
@property(nonatomic) BOOL lastHiddenByHud;
- (void)onCombatStarted;
- (void)onCombatEnded;
- (void)onCombatFrameAdvancedWithArg:(uintptr_t)arg;
- (void)onCombatSpeedChanged:(float)speed;
@end

static CombatStatusController *combatController;

static CombatStatusController *SharedController(void) {
    if (!combatController) combatController = [CombatStatusController new];
    return combatController;
}

static void OnCombatStartedNative(void *target, const MethodInfo *method) {
    @autoreleasepool { [SharedController() onCombatStarted]; }
}

static void OnCombatEndedNative(void *target, const MethodInfo *method) {
    @autoreleasepool { [SharedController() onCombatEnded]; }
}

static void OnCombatFrameAdvancedNative(void *target, uintptr_t arg, const MethodInfo *method) {
    @autoreleasepool { [SharedController() onCombatFrameAdvancedWithArg:arg]; }
}

static void OnCombatSpeedChangedNative(void *target, const MethodInfo *method, float speed) {
    @autoreleasepool { [SharedController() onCombatSpeedChanged:speed]; }
}

@implementation CombatStatusController

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        _enabled = [defaults objectForKey:CombatEnabledPreference] == nil
            ? YES : [defaults boolForKey:CombatEnabledPreference];
        float savedSpeed = [defaults objectForKey:CombatSpeedPreference] == nil
            ? 1.0f : [defaults floatForKey:CombatSpeedPreference];
        _speedMultiplier = NormalizeSpeedStep(savedSpeed);
    }
    return self;
}

- (void)writeDiagnostics:(NSString *)reason {
    NSString *diag = [NSString stringWithFormat:
        @"%s\nreason=%@ enabled=%d active=%d paused=%d completed=%d elapsedMs=%.0f speed=%.2f "
        @"frames=%d hasFrames=%d frameSub=%d speedSub=%d overrides=%d lastArg=%llu\n"
        @"events=%@ vault=%@ ui=%@\n",
        BPP_BUILD_MARKER, reason ?: @"-", _enabled, _isCombatPlaybackActive, _isPaused,
        _hasCompletedCombat, _isCombatPlaybackActive ? _logicalElapsedMs : _lastCombatElapsedMs,
        _speedMultiplier, _processedFrames, _hasFrameEvents, _frameEventSubscribed,
        _speedEventSubscribed, _speedOverrides,
        (unsigned long long)_lastFrameArg, _eventHookDiag ?: @"pending",
        _hasVaultRect ? NSStringFromCGRect(_vaultNormRect) : @"none",
        _lastUiDiag ?: @"-"];
    if ([diag isEqual:_lastDiagWritten]) return;
    _lastDiagWritten = diag;
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
        inDomains:NSUserDomainMask].firstObject;
    [diag writeToURL:[caches URLByAppendingPathComponent:@"BPPCombatClock.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (Object *)resolveGameServiceManager:(NSTimeInterval)now {
    Object *gsm = _gsmHandle ? unity.gchandle_get_target(_gsmHandle) : NULL;
    if (gsm && Get(gsm, "get_gameObject")) return gsm;
    if (_gsmHandle) {
        unity.gchandle_free(_gsmHandle);
        _gsmHandle = 0;
    }
    if (now < _nextGsmSearch) return NULL;
    _nextGsmSearch = now + 0.5;
    ClassInfo *gsmClass = FindClass("", "GameServiceManager") ?: FindClass("TheBazaar", "GameServiceManager");
    Object *found = FindSingletonOrObject(gsmClass);
    if (found) _gsmHandle = unity.gchandle_new(found, false);
    return found;
}

- (Object *)resolveBoardManager:(NSTimeInterval)now {
    Object *board = _boardHandle ? unity.gchandle_get_target(_boardHandle) : NULL;
    if (board && Get(board, "get_gameObject")) return board;
    if (_boardHandle) {
        unity.gchandle_free(_boardHandle);
        _boardHandle = 0;
    }
    if (now < _nextBoardSearch) return NULL;
    _nextBoardSearch = now + 0.5;
    ClassInfo *boardClass = FindClass("", "BoardManager") ?: FindClass("TheBazaar", "BoardManager");
    Object *found = FindSingletonOrObject(boardClass);
    if (!found) {
        Object *gsm = [self resolveGameServiceManager:now];
        Object *candidate = FieldObj(gsm, "boardManager");
        if (candidate && Get(candidate, "get_gameObject")) found = candidate;
    }
    if (found) _boardHandle = unity.gchandle_new(found, false);
    return found;
}

- (BOOL)trySetPaused:(BOOL)paused now:(NSTimeInterval)now {
    Object *gsm = [self resolveGameServiceManager:now];
    if (!gsm) {
        if (!paused) _isPaused = NO;
        return NO;
    }
    const MethodInfo *pauseMethod = Method(unity.object_get_class(gsm), "PauseOrUnpauseGame", 1);
    if (!pauseMethod) return NO;
    bool flag = paused ? true : false;
    BOOL called = NO;
    Call(pauseMethod, gsm, (void *[]){&flag}, &called);
    if (!called) return NO;
    _isPaused = BoxedTrue(Get(gsm, "get_GamePaused"));
    return YES;
}

- (void)onCombatStarted {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    _isCombatPlaybackActive = YES;
    _hasCompletedCombat = NO;
    _logicalElapsedMs = 0.0;
    _isPaused = NO;
    _processedFrames = 0;
    _hasFrameEvents = NO;
    _lastFrameArg = 0;
    _combatStartedAt = now;
    ClassInfo *timeClass = FindClass("UnityEngine", "Time");
    NSNumber *fc = timeClass ? BoxedInt(StaticGetter(timeClass, "get_frameCount")) : nil;
    _lastTimeFrameCount = fc ? fc.intValue : -1;
    _lastFallbackTickNow = now;
    [self enforceSpeedAtNow:now];
    [self writeDiagnostics:@"combat_started"];
    [self publishStateIfVisibleChanged:_lastHiddenByHud];
}

- (void)onCombatFrameAdvancedWithArg:(uintptr_t)arg {
    if (!_isCombatPlaybackActive) return;
    _hasFrameEvents = YES;
    _processedFrames++;
    _lastFrameArg = arg;
    _logicalElapsedMs = (double)MAX(_processedFrames - 1, 0) * 50.0;
}

- (void)onCombatEnded {
    _lastCombatElapsedMs = _logicalElapsedMs;
    _hasCompletedCombat = YES;
    _isCombatPlaybackActive = NO;
    _pendingSpeedBroadcast = NO;
    if (_isPaused) [self trySetPaused:NO now:NSProcessInfo.processInfo.systemUptime];
    [self writeDiagnostics:@"combat_ended"];
    [self publishStateIfVisibleChanged:_lastHiddenByHud];
}

- (void)resetPlayback:(NSTimeInterval)now {
    if (_isPaused) [self trySetPaused:NO now:now];
    _isCombatPlaybackActive = NO;
    _hasCompletedCombat = NO;
    _processedFrames = 0;
    _hasFrameEvents = NO;
    _lastFrameArg = 0;
    _logicalElapsedMs = 0.0;
    _lastCombatElapsedMs = 0.0;
}

- (Object *)createDelegateOfType:(ClassInfo *)delegateType
                     invokeArity:(int)arity
            expectedInstructions:(const uint32_t *)expected
                        callback:(void *)fn {
    if (!delegateType || !expected || !fn) return NULL;
    const MethodInfo *placeholder = Method(FindClass("System.Threading", "Thread"), "MemoryBarrier", 0);
    const MethodInfo *invoke = Method(delegateType, "Invoke", arity);
    const MethodInfo *init = Method(delegateType, ".ctor", 2);
    if (!placeholder || !(cs.method_get_flags(placeholder, NULL) & 0x10) || !invoke || !init) return NULL;

    const uint32_t *instructions = NULL;
    memcpy(&instructions, invoke, sizeof(instructions));
    Dl_info image;
    if (!instructions || !dladdr(instructions, &image) || !strstr(image.dli_fname ?: "", "UnityFramework") ||
        memcmp(instructions, expected, 5 * sizeof(uint32_t))) return NULL;

    ClassInfo *base = FindClass("System", "Delegate");
    FieldInfo *methodPtr = base ? unity.class_get_field_from_name(base, "method_ptr") : NULL;
    FieldInfo *invokeImpl = base ? unity.class_get_field_from_name(base, "invoke_impl") : NULL;
    if (!methodPtr || !invokeImpl || cs.field_get_offset(methodPtr) != 0x10 ||
        cs.field_get_offset(invokeImpl) != 0x18) return NULL;

    Object *delegate = unity.object_new(delegateType);
    if (!delegate) return NULL;
    void *args[] = {NULL, &placeholder};
    BOOL constructed = NO;
    Call(init, delegate, args, &constructed);
    if (!constructed) return NULL;
    memcpy((uint8_t *)delegate + 0x10, &fn, sizeof(fn));
    memcpy((uint8_t *)delegate + 0x18, &fn, sizeof(fn));
    return delegate;
}

- (void)ensureEventsSubscribed:(NSTimeInterval)now {
    if (_eventsSubscribed || now < _nextEventAttempt) return;
    _nextEventAttempt = now + 0.5;
    ClassInfo *events = FindClass("TheBazaar", "Events");
    if (!events || (!cs.class_is_inited(events) && Method(events, ".cctor", 0))) return;

    Object *startedEvent = StaticFieldObj(events, "CombatStarted");
    Object *endedEvent = StaticFieldObj(events, "CombatEnded");
    if (!startedEvent || !endedEvent) return;

    const MethodInfo *addStart = Method(unity.object_get_class(startedEvent), "AddListener", 2);
    const MethodInfo *addEnd = Method(unity.object_get_class(endedEvent), "AddListener", 2);
    if (!addStart || !addEnd) {
        _eventHookDiag = @"add_listener_missing";
        [self writeDiagnostics:@"events_missing"];
        return;
    }
    static const uint32_t zeroArgExpected[5] = {0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040};
    ClassInfo *startDelType = unity.class_from_type(unity.method_get_param(addStart, 0));
    ClassInfo *endDelType = unity.class_from_type(unity.method_get_param(addEnd, 0));
    Object *startDel = [self createDelegateOfType:startDelType invokeArity:0
                             expectedInstructions:zeroArgExpected callback:(void *)OnCombatStartedNative];
    Object *endDel = [self createDelegateOfType:endDelType invokeArity:0
                           expectedInstructions:zeroArgExpected callback:(void *)OnCombatEndedNative];
    if (!startDel || !endDel) {
        _eventHookDiag = @"delegate_abi_mismatch";
        [self writeDiagnostics:@"events_abi_mismatch"];
        return;
    }

    _startedDelegate = unity.gchandle_new(startDel, false);
    _endedDelegate = unity.gchandle_new(endDel, false);
    BOOL ok1 = NO, ok2 = NO;
    Call(addStart, startedEvent, (void *[]){startDel, NULL}, &ok1);
    Call(addEnd, endedEvent, (void *[]){endDel, NULL}, &ok2);
    if (ok1 && ok2) {
        _eventsSubscribed = YES;
        [self subscribeFrameEvent:events];
        [self subscribeSpeedEvent:events];
        [self writeDiagnostics:@"events_subscribed"];
    } else {
        _eventHookDiag = @"add_listener_failed";
        [self writeDiagnostics:@"events_subscribe_failed"];
    }
}

- (void)subscribeFrameEvent:(ClassInfo *)events {
    Object *frameEv = StaticFieldObj(events, "CombatSimFrameAdvanced");
    const MethodInfo *addFrame = frameEv ? Method(unity.object_get_class(frameEv), "AddListener", 2) : NULL;
    ClassInfo *delType = addFrame ? unity.class_from_type(unity.method_get_param(addFrame, 0)) : NULL;
    static const uint32_t oneArgExpected[5] = {0xf9400c03, 0xf9402008, 0xf9401402, 0xaa0803e0, 0xd61f0060};
    Object *frameDel = [self createDelegateOfType:delType invokeArity:1
                             expectedInstructions:oneArgExpected callback:(void *)OnCombatFrameAdvancedNative];
    if (frameDel) {
        _frameAdvancedDelegate = unity.gchandle_new(frameDel, false);
        BOOL okFrame = NO;
        Call(addFrame, frameEv, (void *[]){frameDel, NULL}, &okFrame);
        _frameEventSubscribed = okFrame;
        _eventHookDiag = [NSString stringWithFormat:@"ready|frame_sub=%d", okFrame];
        return;
    }
    const MethodInfo *invoke = delType ? Method(delType, "Invoke", 1) : NULL;
    const uint32_t *insns = NULL;
    if (invoke) memcpy(&insns, invoke, sizeof(insns));
    if (insns) {
        _eventHookDiag = [NSString stringWithFormat:@"ready|frame_sub=0|frame_invoke=%08x %08x %08x %08x %08x",
            insns[0], insns[1], insns[2], insns[3], insns[4]];
    } else {
        _eventHookDiag = @"ready|frame_sub=0";
    }
}

- (Object *)createTriggerDelegateOfType:(ClassInfo *)delegateType
                          triggerMethod:(const MethodInfo *)trigger
                               callback:(void *)fn
                                  error:(NSString **)outError {
    if (!delegateType || !trigger || !fn) {
        if (outError) *outError = @"missing_meta";
        return NULL;
    }
    const MethodInfo *placeholder = Method(FindClass("System.Threading", "Thread"), "MemoryBarrier", 0);
    const MethodInfo *init = Method(delegateType, ".ctor", 2);
    if (!placeholder || !(cs.method_get_flags(placeholder, NULL) & 0x10) || !init) {
        if (outError) *outError = @"ctor_missing";
        return NULL;
    }
    const uint32_t *triggerInsns = NULL;
    memcpy(&triggerInsns, trigger, sizeof(triggerInsns));
    Dl_info image;
    if (!triggerInsns || !dladdr(triggerInsns, &image) || !strstr(image.dli_fname ?: "", "UnityFramework")) {
        if (outError) *outError = @"trigger_outside_uf";
        return NULL;
    }
    // Event<float>.Trigger+0x64 (25 instructions) loads invoke_impl, method_code, method, moves float s8 -> s0, blr x9.
    static const uint32_t expectedAt25[6] = {
        0xf9400c09, 0xf9402008, 0xf9401401, 0xaa0803e0, 0x1e204100, 0xd63f0120
    };
    if (memcmp(triggerInsns + 25, expectedAt25, sizeof(expectedAt25)) != 0) {
        if (outError) {
            *outError = [NSString stringWithFormat:@"trig25=%08x_%08x_%08x_%08x_%08x_%08x",
                triggerInsns[25], triggerInsns[26], triggerInsns[27],
                triggerInsns[28], triggerInsns[29], triggerInsns[30]];
        }
        return NULL;
    }

    ClassInfo *base = FindClass("System", "Delegate");
    FieldInfo *methodPtr = base ? unity.class_get_field_from_name(base, "method_ptr") : NULL;
    FieldInfo *invokeImpl = base ? unity.class_get_field_from_name(base, "invoke_impl") : NULL;
    if (!methodPtr || !invokeImpl || cs.field_get_offset(methodPtr) != 0x10 ||
        cs.field_get_offset(invokeImpl) != 0x18) {
        if (outError) *outError = @"delegate_layout";
        return NULL;
    }

    Object *delegate = unity.object_new(delegateType);
    if (!delegate) {
        if (outError) *outError = @"alloc_failed";
        return NULL;
    }
    void *args[] = {NULL, &placeholder};
    BOOL constructed = NO;
    Call(init, delegate, args, &constructed);
    if (!constructed) {
        if (outError) *outError = @"ctor_failed";
        return NULL;
    }
    memcpy((uint8_t *)delegate + 0x10, &fn, sizeof(fn));
    memcpy((uint8_t *)delegate + 0x18, &fn, sizeof(fn));
    return delegate;
}

- (void)subscribeSpeedEvent:(ClassInfo *)events {
    Object *speedEv = StaticFieldObj(events, "CombatSpeedChanged");
    ClassInfo *evClass = speedEv ? unity.object_get_class(speedEv) : NULL;
    const MethodInfo *addSpeed = evClass ? Method(evClass, "AddListener", 2) : NULL;
    const MethodInfo *triggerSpeed = evClass ? Method(evClass, "Trigger", 1) : NULL;
    ClassInfo *delType = addSpeed ? unity.class_from_type(unity.method_get_param(addSpeed, 0)) : NULL;
    NSString *err = nil;
    Object *speedDel = [self createTriggerDelegateOfType:delType triggerMethod:triggerSpeed
                                              callback:(void *)OnCombatSpeedChangedNative error:&err];
    if (speedDel) {
        _speedChangedDelegate = unity.gchandle_new(speedDel, false);
        BOOL okSpeed = NO;
        Call(addSpeed, speedEv, (void *[]){speedDel, NULL}, &okSpeed);
        _speedEventSubscribed = okSpeed;
        _eventHookDiag = [NSString stringWithFormat:@"%@|speed_sub=%d", _eventHookDiag ?: @"ready", okSpeed];
        return;
    }
    _eventHookDiag = [NSString stringWithFormat:@"%@|speed_sub=0|%@", _eventHookDiag ?: @"ready", err ?: @"unknown"];
}

- (void)broadcastSpeed:(float)speed now:(NSTimeInterval)now {
    ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
    ClassInfo *timeClass = FindClass("UnityEngine", "Time");
    ClassInfo *events = FindClass("TheBazaar", "Events");
    float val = speed;
    if (simClass) StaticSetter1(simClass, "set_SpeedMultiplier", &val);

    Object *gsm = [self resolveGameServiceManager:now];
    BOOL lerping = gsm && BoxedTrue(FieldObj(gsm, "IsTimeLerping"));
    if (timeClass && !lerping) StaticSetter1(timeClass, "set_timeScale", &val);

    Object *speedEv = events ? StaticFieldObj(events, "CombatSpeedChanged") : NULL;
    const MethodInfo *trigger = speedEv ? Method(unity.object_get_class(speedEv), "Trigger", 1) : NULL;
    if (trigger) {
        _inSpeedBroadcast = YES;
        Call(trigger, speedEv, (void *[]){&val}, NULL);
        _inSpeedBroadcast = NO;
    }
}

- (void)flushPendingSpeedBroadcast {
    _pendingSpeedBroadcast = NO;
    if (!_enabled || !_isCombatPlaybackActive || _isPaused) return;
    int32_t fbState = [self readFinalBlowState];
    if (fbState != 0 && fbState != 5) return;
    ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
    if (!simClass) return;
    float simSpeed = 1.0f;
    if (!ReadFloat(StaticGetter(simClass, "get_SpeedMultiplier"), &simSpeed)) return;
    if (simSpeed > 1.0001f) return;
    [self broadcastSpeed:_speedMultiplier now:NSProcessInfo.processInfo.systemUptime];
}

- (void)onCombatSpeedChanged:(float)speed {
    if (_inSpeedBroadcast) return;
    if (!_enabled || !_isCombatPlaybackActive || _isPaused) return;
    float desired = _speedMultiplier;
    if (fabsf(desired - 1.0f) <= 0.001f) return;
    if (!isfinite(speed) || speed > 1.0001f || fabsf(speed - desired) <= 0.001f) return;
    int32_t fbState = [self readFinalBlowState];
    if (fbState != 0 && fbState != 5) return;

    ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
    if (!simClass) return;
    float val = desired;
    // Synchronously restore SpeedMultiplier before CombatSimHandler.SetSpeed returns to Simulate.MoveNext.
    if (StaticSetter1(simClass, "set_SpeedMultiplier", &val)) {
        _speedOverrides++;
    }
    if (!_pendingSpeedBroadcast) {
        _pendingSpeedBroadcast = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self flushPendingSpeedBroadcast];
        });
    }
}

- (int32_t)readFinalBlowState {
    ClassInfo *fb = FindClass("TheBazaar", "FinalBlowSlowDownController");
    if (!fb || (!cs.class_is_inited(fb) && Method(fb, ".cctor", 0))) return 0;
    FieldInfo *field = unity.class_get_field_from_name(fb, "_currentState");
    if (!field || !(cs.field_get_flags(field) & 0x10)) return 0;
    int32_t state = 0;
    cs.field_static_get_value(field, &state);
    return state;
}

- (void)enforceSpeedAtNow:(NSTimeInterval)now {
    if (!_isCombatPlaybackActive) return;
    Object *gsm = [self resolveGameServiceManager:now];
    if (gsm) {
        _isPaused = BoxedTrue(Get(gsm, "get_GamePaused"));
        if (_isPaused) return;
    } else if (_isPaused) {
        return;
    }

    int32_t fbState = [self readFinalBlowState];
    // FinalBlowState: 0 = Processing, 5 = Complete; 1..4 = slow-mo phases.
    if (fbState != 0 && fbState != 5) return;

    ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
    ClassInfo *timeClass = FindClass("UnityEngine", "Time");
    if (!simClass || !timeClass) return;

    float simSpeed = 1.0f;
    if (!ReadFloat(StaticGetter(simClass, "get_SpeedMultiplier"), &simSpeed)) return;

    float desired = _speedMultiplier;
    if (simSpeed <= 1.0001f && fabsf(simSpeed - desired) > 0.001f) {
        [self broadcastSpeed:desired now:now];
        return;
    }

    if (fabsf(simSpeed - desired) <= 0.001f) {
        BOOL lerping = gsm && BoxedTrue(FieldObj(gsm, "IsTimeLerping"));
        if (lerping) return;
        float currentScale = 1.0f;
        if (ReadFloat(StaticGetter(timeClass, "get_timeScale"), &currentScale) &&
            currentScale > 0.01f && fabsf(currentScale - desired) > 0.001f) {
            float val = desired;
            StaticSetter1(timeClass, "set_timeScale", &val);
        }
    }
}

- (void)advanceClockWithBackground:(BOOL)background now:(NSTimeInterval)now {
    if (!_isCombatPlaybackActive || _isPaused) return;
    if (_hasFrameEvents) return;
    if (_frameEventSubscribed && (now - _combatStartedAt) < 0.5) return;
    if ([self readFinalBlowState] != 0) return;

    ClassInfo *timeClass = FindClass("UnityEngine", "Time");
    if (!timeClass) return;

    if (background) {
        if (_lastBeforeCanvasNow > 0 && (now - _lastBeforeCanvasNow) < 0.25) return;
        double wallDt = (_lastFallbackTickNow > 0) ? (now - _lastFallbackTickNow) : 0.0;
        _lastFallbackTickNow = now;
        if (wallDt <= 0.0) return;
        if (wallDt > 0.25) wallDt = 0.25;
        float scale = 1.0f;
        if (!ReadFloat(StaticGetter(timeClass, "get_timeScale"), &scale)) scale = 1.0f;
        if (scale < 0.0f) scale = 0.0f;
        _logicalElapsedMs += wallDt * (double)scale * 1000.0;
        return;
    }

    _lastBeforeCanvasNow = now;
    _lastFallbackTickNow = now;
    NSNumber *fc = BoxedInt(StaticGetter(timeClass, "get_frameCount"));
    if (fc) {
        int32_t frameCount = fc.intValue;
        if (frameCount == _lastTimeFrameCount) return;
        _lastTimeFrameCount = frameCount;
    }
    float dt = 0.0f;
    if (ReadFloat(StaticGetter(timeClass, "get_deltaTime"), &dt) && dt > 0.0f) {
        if (dt > 0.1f) dt = 0.1f;
        _logicalElapsedMs += (double)dt * 1000.0;
    }
}

- (void)clearVaultCache {
    _bankAnchorPtr = 0;
    if (_bankHandle) {
        unity.gchandle_free(_bankHandle);
        _bankHandle = 0;
    }
    if (_platformHandle) {
        unity.gchandle_free(_platformHandle);
        _platformHandle = 0;
    }
}

- (BOOL)projectBoxCenter:(const float *)c extents:(const float *)e transform:(Object *)space
                  camera:(Object *)camera vec3Type:(ClassInfo *)vec3Type worldToScreen:(const MethodInfo *)wts
                    minX:(float *)minX minY:(float *)minY maxX:(float *)maxX maxY:(float *)maxY {
    const MethodInfo *tp = space ? Overload(FindClass("UnityEngine", "Transform"), "TransformPoint", 1, 0, vec3Type) : NULL;
    if (space && !tp) return NO;
    for (int i = 0; i < 8; i++) {
        float pt[3] = {
            c[0] + ((i & 1) ? e[0] : -e[0]),
            c[1] + ((i & 2) ? e[1] : -e[1]),
            c[2] + ((i & 4) ? e[2] : -e[2]),
        };
        if (space) {
            Object *w = Call(tp, space, (void *[]){pt}, NULL);
            if (!w || unity.object_get_class(w) != vec3Type) return NO;
            memcpy(pt, unity.object_unbox(w), sizeof(pt));
        }
        Object *screenPt = Call(wts, camera, (void *[]){pt}, NULL);
        if (!screenPt || unity.object_get_class(screenPt) != vec3Type) return NO;
        const float *sp = (const float *)unity.object_unbox(screenPt);
        if (!isfinite(sp[0]) || !isfinite(sp[1]) || !isfinite(sp[2]) || sp[2] <= 0.0f) return NO;
        if (sp[0] < *minX) *minX = sp[0];
        if (sp[1] < *minY) *minY = sp[1];
        if (sp[0] > *maxX) *maxX = sp[0];
        if (sp[1] > *maxY) *maxY = sp[1];
    }
    return YES;
}

- (BOOL)readVaultNormRect:(CGRect *)outRect now:(NSTimeInterval)now {
    if (outRect) *outRect = CGRectZero;
    Object *board = [self resolveBoardManager:now];
    Object *anchor = FieldObj(board, "playerBankAnchor");
    if (!anchor || !IsActiveInHierarchy(anchor)) {
        [self clearVaultCache];
        return NO;
    }
    ClassInfo *camType = FindClass("UnityEngine", "Camera");
    Object *camera = StaticGetter(camType, "get_main");
    if (!camera) return NO;

    ClassInfo *sysType = FindClass("System", "Type");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    if (!sysType || !compType) return NO;

    Object *bank = _bankHandle ? unity.gchandle_get_target(_bankHandle) : NULL;
    if ((uintptr_t)anchor != _bankAnchorPtr || !bank || !Get(bank, "get_gameObject")) {
        [self clearVaultCache];
        _bankAnchorPtr = (uintptr_t)anchor;
        ClassInfo *bankType = FindClass("TheBazaar", "BankToyController");
        Object *bankTypeObj = bankType ? unity.type_get_object(unity.class_get_type(bankType)) : NULL;
        if (bankTypeObj) {
            const MethodInfo *getInChild2 = Overload(compType, "GetComponentInChildren", 2, 0, sysType);
            if (getInChild2) {
                bool includeInactive = true;
                bank = Call(getInChild2, anchor, (void *[]){bankTypeObj, &includeInactive}, NULL);
            } else {
                const MethodInfo *getInChild1 = Overload(compType, "GetComponentInChildren", 1, 0, sysType);
                if (getInChild1) bank = Call(getInChild1, anchor, (void *[]){bankTypeObj}, NULL);
            }
        }
        if (bank && unity.class_is_assignable_from(FindClass("TheBazaar", "BankToyController"), unity.object_get_class(bank))) {
            _bankHandle = unity.gchandle_new(bank, false);
            ClassInfo *meshType = FindClass("UnityEngine", "MeshRenderer");
            Object *meshTypeObj = meshType ? unity.type_get_object(unity.class_get_type(meshType)) : NULL;
            const MethodInfo *getComps = meshTypeObj ? Overload(compType, "GetComponentsInChildren", 2, 0, sysType) : NULL;
            if (getComps) {
                bool includeInactive = true;
                Object *arr = Call(getComps, bank, (void *[]){meshTypeObj, &includeInactive}, NULL);
                if (arr && cs.class_get_rank(unity.object_get_class(arr)) == 1) {
                    uint32_t len = unity.array_length(arr);
                    Object *const *items = (Object *const *)((uint8_t *)arr + unity.array_object_header_size());
                    for (uint32_t i = 0; i < len; i++) {
                        Object *r = items[i];
                        if (!r) continue;
                        NSString *name = ManagedStr(Get(Get(r, "get_gameObject"), "get_name"));
                        if (name && [name containsString:@"Platform"] && ![name containsString:@"Shadow"]) {
                            _platformHandle = unity.gchandle_new(r, false);
                            break;
                        }
                    }
                }
            }
        } else {
            bank = NULL;
        }
    }
    if (!bank || !IsActiveInHierarchy(bank)) return NO;

    ClassInfo *vec3Type = FindClass("UnityEngine", "Vector3");
    if (!vec3Type) return NO;
    const MethodInfo *wts = Overload(camType, "WorldToScreenPoint", 1, 0, vec3Type);
    if (!wts) return NO;

    float minX = INFINITY, minY = INFINITY, maxX = -INFINITY, maxY = -INFINITY;
    Object *platform = _platformHandle ? unity.gchandle_get_target(_platformHandle) : NULL;
    BOOL projected = NO;
    if (platform && BoxedTrue(Get(platform, "get_enabled")) && IsActiveInHierarchy(platform)) {
        Object *boundsObj = Get(platform, "get_bounds");
        ClassInfo *boundsType = FindClass("UnityEngine", "Bounds");
        uint32_t align = 0;
        if (boundsObj && boundsType && unity.object_get_class(boundsObj) == boundsType &&
            cs.class_value_size(boundsType, &align) == 24) {
            const float *be = (const float *)unity.object_unbox(boundsObj);
            projected = [self projectBoxCenter:be extents:be + 3 transform:NULL camera:camera
                vec3Type:vec3Type worldToScreen:wts minX:&minX minY:&minY maxX:&maxX maxY:&maxY];
        }
    }
    if (!projected) {
        minX = INFINITY; minY = INFINITY; maxX = -INFINITY; maxY = -INFINITY;
        const char *colliders[] = {"_bankCollider", "incomeCollider", "goldCollider"};
        BOOL ok = YES;
        BOOL hadCollider = NO;
        for (size_t i = 0; i < sizeof(colliders) / sizeof(colliders[0]); i++) {
            Object *box = FieldObj(bank, colliders[i]);
            if (!box || !IsActiveInHierarchy(box)) continue;
            Object *centerObj = Get(box, "get_center");
            Object *sizeObj = Get(box, "get_size");
            Object *space = Get(box, "get_transform");
            if (!centerObj || !sizeObj || !space ||
                unity.object_get_class(centerObj) != vec3Type ||
                unity.object_get_class(sizeObj) != vec3Type) {
                ok = NO;
                break;
            }
            const float *c = (const float *)unity.object_unbox(centerObj);
            const float *sz = (const float *)unity.object_unbox(sizeObj);
            float half[3] = {sz[0] * 0.5f, sz[1] * 0.5f, sz[2] * 0.5f};
            if (![self projectBoxCenter:c extents:half transform:space camera:camera
                vec3Type:vec3Type worldToScreen:wts minX:&minX minY:&minY maxX:&maxX maxY:&maxY]) {
                ok = NO;
                break;
            }
            hadCollider = YES;
        }
        projected = ok && hadCollider;
    }
    if (!projected || !isfinite(minX) || !isfinite(minY) || maxX <= minX || maxY <= minY) return NO;

    ClassInfo *screenType = FindClass("UnityEngine", "Screen");
    int w = BoxedInt(StaticGetter(screenType, "get_width")).intValue;
    int h = BoxedInt(StaticGetter(screenType, "get_height")).intValue;
    if (w <= 0 || h <= 0) {
        CGRect bounds = UIScreen.mainScreen.nativeBounds;
        w = (int)lround(MAX(bounds.size.width, bounds.size.height));
        h = (int)lround(MIN(bounds.size.width, bounds.size.height));
    }
    if (w <= 0 || h <= 0) return NO;

    CGFloat nx = (CGFloat)minX / (CGFloat)w;
    CGFloat ny = (CGFloat)((double)h - (double)maxY) / (CGFloat)h;
    CGFloat nw = (CGFloat)((double)maxX - (double)minX) / (CGFloat)w;
    CGFloat nh = (CGFloat)((double)maxY - (double)minY) / (CGFloat)h;
    if (!isfinite(nx) || !isfinite(ny) || !isfinite(nw) || !isfinite(nh)) return NO;
    if (nw < 0.02 || nh < 0.06 || nx < -0.02 || ny < -0.02 || nx + nw > 1.02 || ny + nh > 1.02) return NO;
    if (nx + nw * 0.5 <= 0.5) return NO;

    nx = MIN(MAX(nx, 0.0), 1.0);
    ny = MIN(MAX(ny, 0.0), 1.0);
    nw = MIN(nw, 1.0 - nx);
    nh = MIN(nh, 1.0 - ny);
    if (outRect) *outRect = CGRectMake(nx, ny, nw, nh);
    return YES;
}

- (void)observeVaultAtNow:(NSTimeInterval)now appearing:(BOOL)appearing {
    BOOL shouldRead = !_hasVaultRect
        ? (appearing || (_vaultMissCounter++ % VaultMissIntervalFrames == 0))
        : (appearing || (_vaultReadCounter++ % VaultReadIntervalFrames == 0));
    if (!shouldRead) return;

    CGRect rect = CGRectZero;
    if (![self readVaultNormRect:&rect now:now]) {
        if (_hasVaultRect) {
            _hasVaultRect = NO;
            _vaultNormRect = CGRectZero;
            _pendingVaultReads = 0;
        }
        return;
    }

    if (!_hasVaultRect || appearing) {
        _vaultNormRect = rect;
        _hasVaultRect = YES;
        _pendingVaultReads = 0;
        return;
    }

    BOOL moved = fabs(rect.origin.x - _vaultNormRect.origin.x) > 0.004 ||
        fabs(rect.origin.y - _vaultNormRect.origin.y) > 0.004 ||
        fabs(rect.size.width - _vaultNormRect.size.width) > 0.004 ||
        fabs(rect.size.height - _vaultNormRect.size.height) > 0.004;
    if (!moved) {
        _pendingVaultReads = 0;
        return;
    }

    BOOL matchesPending = _pendingVaultReads > 0 &&
        fabs(rect.origin.x - _pendingVaultRect.origin.x) <= 0.004 &&
        fabs(rect.origin.y - _pendingVaultRect.origin.y) <= 0.004 &&
        fabs(rect.size.width - _pendingVaultRect.size.width) <= 0.004 &&
        fabs(rect.size.height - _pendingVaultRect.size.height) <= 0.004;
    if (matchesPending) {
        _pendingVaultReads++;
        if (_pendingVaultReads >= VaultStableThreshold) {
            _vaultNormRect = rect;
            _pendingVaultReads = 0;
        }
    } else {
        _pendingVaultRect = rect;
        _pendingVaultReads = 1;
    }
}

- (NSString *)displayedTimeText {
    if (_isCombatPlaybackActive) return FormatElapsedMs(_logicalElapsedMs);
    if (_hasCompletedCombat) return FormatElapsedMs(_lastCombatElapsedMs);
    return @"0:00.00";
}

- (void)publishStateIfVisibleChanged:(BOOL)hiddenByHud {
    BOOL visible = _lastEligible && !hiddenByHud && _hasVaultRect;
    BOOL active = _isCombatPlaybackActive;
    BOOL paused = _isPaused;
    BOOL canToggle = active && (_gsmHandle != 0);
    NSString *timeText = [self displayedTimeText];
    NSString *speedText = FormatSpeedText(_speedMultiplier);
    CGRect vault = visible ? _vaultNormRect : CGRectZero;

    BOOL vaultChanged = fabs(vault.origin.x - _lastUiVault.origin.x) > 0.002 ||
        fabs(vault.origin.y - _lastUiVault.origin.y) > 0.002 ||
        fabs(vault.size.width - _lastUiVault.size.width) > 0.002 ||
        fabs(vault.size.height - _lastUiVault.size.height) > 0.002;
    if (_hasLastUi && visible == _lastUiVisible && active == _lastUiActive &&
        paused == _lastUiPaused && canToggle == _lastUiCanToggle &&
        [timeText isEqual:_lastUiTime] && [speedText isEqual:_lastUiSpeed] && !vaultChanged) {
        return;
    }

    _hasLastUi = YES;
    _lastUiVisible = visible;
    _lastUiActive = active;
    _lastUiPaused = paused;
    _lastUiCanToggle = canToggle;
    _lastUiTime = timeText;
    _lastUiSpeed = speedText;
    _lastUiVault = vault;
    _lastUiDiag = [NSString stringWithFormat:@"vis=%d t=%@ s=%@ p=%d can=%d",
        visible, timeText, speedText, paused, canToggle];

    NSDictionary *info = @{
        @"visible": @(visible),
        @"active": @(active),
        @"paused": @(paused),
        @"canToggle": @(canToggle),
        @"time": timeText,
        @"speed": speedText,
        @"vaultRect": [NSValue valueWithCGRect:vault],
    };
    dispatch_block_t post = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:BPPCombatClockChanged object:nil userInfo:info];
    };
    if (NSThread.isMainThread) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

- (void)tickBackground:(BOOL)background hasPopup:(BOOL)hasPopup inspecting:(BOOL)inspecting
              changing:(BOOL)changing endOfRun:(BOOL)endOfRun inRun:(BOOL)inRun
              isReplay:(BOOL)isReplay isInCombat:(BOOL)isInCombat now:(NSTimeInterval)now {
    if (!BindCombatAPI()) return;
    [self ensureEventsSubscribed:now];

    // Reconcile combat boundaries in case an event wasn't subscribed yet or a run aborted.
    if (!_eventsSubscribed && isInCombat && !_wasInCombat && !_isCombatPlaybackActive) {
        [self onCombatStarted];
    } else if (!isInCombat && _wasInCombat && _isCombatPlaybackActive) {
        [self onCombatEnded];
    }
    _wasInCombat = isInCombat;

    if (!inRun && !isReplay && !isInCombat &&
        (_isCombatPlaybackActive || _hasCompletedCombat || _isPaused)) {
        [self resetPlayback:now];
        [self writeDiagnostics:@"run_reset"];
    }

    if (_isCombatPlaybackActive) {
        [self enforceSpeedAtNow:now];
        [self advanceClockWithBackground:background now:now];
    }

    BOOL eligible = _enabled && (inRun || isReplay || isInCombat);
    BOOL hiddenByHud = hasPopup || inspecting || changing || endOfRun;
    BOOL wasEligibleAndVisible = _lastEligible && _lastUiVisible;
    _lastEligible = eligible;
    _lastHiddenByHud = hiddenByHud;

    if (eligible && !hiddenByHud) {
        [self observeVaultAtNow:now appearing:!wasEligibleAndVisible];
    }
    [self publishStateIfVisibleChanged:hiddenByHud];
}

@end

BOOL BPPCombatStatusIsEnabled(void) {
    return SharedController().enabled;
}

void BPPCombatStatusSetEnabled(BOOL enabled) {
    CombatStatusController *ctrl = SharedController();
    if (ctrl.enabled == enabled) return;
    ctrl.enabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:CombatEnabledPreference];
    if (!enabled) {
        if (ctrl.isPaused) {
            [ctrl trySetPaused:NO now:NSProcessInfo.processInfo.systemUptime];
        }
        if (ctrl.isCombatPlaybackActive) {
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            int32_t fbState = [ctrl readFinalBlowState];
            ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
            float simSpeed = 1.0f;
            if ((fbState == 0 || fbState == 5) && simClass &&
                ReadFloat(StaticGetter(simClass, "get_SpeedMultiplier"), &simSpeed) &&
                simSpeed <= 1.0001f && fabsf(simSpeed - 1.0f) > 0.001f) {
                [ctrl broadcastSpeed:1.0f now:now];
            }
        }
    }
    ctrl.lastEligible = ctrl.lastEligible && enabled;
    [ctrl writeDiagnostics:@"setting_changed"];
    [ctrl publishStateIfVisibleChanged:!enabled];
}

void BPPCombatStatusCycleSpeed(void) {
    CombatStatusController *ctrl = SharedController();
    size_t count = sizeof(SpeedSteps) / sizeof(SpeedSteps[0]);
    size_t idx = 0;
    float bestDelta = INFINITY;
    for (size_t i = 0; i < count; i++) {
        float d = fabsf(SpeedSteps[i] - ctrl.speedMultiplier);
        if (d < bestDelta) {
            bestDelta = d;
            idx = i;
        }
    }
    ctrl.speedMultiplier = SpeedSteps[(idx + 1) % count];
    [NSUserDefaults.standardUserDefaults setFloat:ctrl.speedMultiplier forKey:CombatSpeedPreference];
    if (ctrl.isCombatPlaybackActive && !ctrl.isPaused) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        int32_t fbState = [ctrl readFinalBlowState];
        ClassInfo *simClass = FindClass("TheBazaar", "CombatSimHandler");
        float simSpeed = 1.0f;
        if ((fbState == 0 || fbState == 5) && simClass &&
            ReadFloat(StaticGetter(simClass, "get_SpeedMultiplier"), &simSpeed) && simSpeed <= 1.0001f) {
            [ctrl broadcastSpeed:ctrl.speedMultiplier now:now];
        }
    }
    [ctrl writeDiagnostics:@"speed_cycled"];
    [ctrl publishStateIfVisibleChanged:!ctrl.lastUiVisible];
}

void BPPCombatStatusTogglePause(void) {
    CombatStatusController *ctrl = SharedController();
    if (!ctrl.isCombatPlaybackActive) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    Object *gsm = [ctrl resolveGameServiceManager:now];
    BOOL current = gsm ? BoxedTrue(Get(gsm, "get_GamePaused")) : ctrl.isPaused;
    [ctrl trySetPaused:!current now:now];
    [ctrl writeDiagnostics:@"pause_toggled"];
    [ctrl publishStateIfVisibleChanged:!ctrl.lastUiVisible];
}

void BPPCombatStatusTick(BOOL background, BOOL hasPopup, BOOL inspecting, BOOL changing,
                         BOOL endOfRun, BOOL inRun, BOOL isReplay, BOOL isInCombat,
                         NSTimeInterval now) {
    [SharedController() tickBackground:background hasPopup:hasPopup inspecting:inspecting
                              changing:changing endOfRun:endOfRun inRun:inRun
                              isReplay:isReplay isInCombat:isInCombat now:now];
}
