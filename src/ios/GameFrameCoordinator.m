#import "DisplayTuning.h"
#import "NetworkLatency.h"
#import "NativePresentation.h"
#import "HapticsObserver.h"
#import "QoL.h"
#import "OverlayLayoutMath.h"
#import "AudioBankSupervisor.h"
#import "NativeReplayGate.h"
#import "TooltipDock.h"
#import "GameFrameCoordinator.h"
#import "RankDisplay.h"
#import "CollectionFilter.h"
#import "RunSkillImpact.h"
#import "CombatStatus.h"
#import "History.h"
#import "NativeReplay.h"
#import "HistoryMenu.h"
#import "CoreWebHost.h"
#import "CatalogArtwork.h"
#import "GameEncounters.h"
#import "GameFrameSchedule.h"
#import <UIKit/UIKit.h>
#include <math.h>
#include <stdlib.h>

NSNotificationName const BPPShortcutHudChanged = @"BPPShortcutHudChanged";

@implementation GameFrameSnapshot
@end

NSString *EncounterRoleForAppState(Object *appState) {
    for (ClassInfo *type = appState ? unity.object_get_class(appState) : NULL;
         type; type = unity.class_get_parent(type)) {
        const char *name = unity.class_get_name(type);
        if (!name) continue;
        if (!strcmp(name, "ChoiceState")) return @"choice";
        if (!strcmp(name, "EncounterState") || !strcmp(name, "PedestalState")) return @"current";
        if (!strcmp(name, "LevelUpState")) return @"level-up";
        if (!strcmp(name, "ReplayState") ||
            !strcmp(name, "PVPCombatState") || !strcmp(name, "PVECombatState")) return @"combat";
    }
    return nil;
}

static NSArray<NSValue *> *FindObjectsIncludingInactive(ClassInfo *type, BOOL sceneOnly) {
    if (!type) return nil;
    ClassInfo *unityObj = FindClass("UnityEngine", "Object");
    ClassInfo *sysType = FindClass("System", "Type");
    if (!unityObj || !sysType) return nil;
    Object *typeObj = unity.type_get_object(unity.class_get_type(type));
    if (!typeObj) return nil;
    const MethodInfo *find = Overload(unityObj, "FindObjectsByType", 3, 0, sysType);
    if (find && (unity.method_get_flags(find, NULL) & 0x10)) {
        int32_t includeInactive = 1;
        int32_t sortMode = 0;
        void *args[] = {typeObj, &includeInactive, &sortMode};
        NSArray *res = UnityObjectsInList(Call(find, NULL, args, NULL), type);
        if (sceneOnly || res.count) return res;
    }
    // An inactive prefab in Resources is not evidence of a hidden scene clock.
    if (sceneOnly) return nil;
    ClassInfo *resources = FindClass("UnityEngine", "Resources");
    find = resources ? Overload(resources, "FindObjectsOfTypeAll", 1, 0, sysType) : NULL;
    if (find && (unity.method_get_flags(find, NULL) & 0x10)) {
        void *args[] = {typeObj};
        NSArray *res = UnityObjectsInList(Call(find, NULL, args, NULL), type);
        if (res.count) return res;
    }
    find = Overload(unityObj, "FindObjectsOfType", 1, 0, sysType);
    if (find && (unity.method_get_flags(find, NULL) & 0x10)) {
        void *args[] = {typeObj};
        return UnityObjectsInList(Call(find, NULL, args, NULL), type);
    }
    return nil;
}

static NSArray<NSValue *> *FindAllObjects(ClassInfo *type) {
    return FindObjectsIncludingInactive(type, NO);
}

static Object *FindSceneObject(ClassInfo *type) {
    if (!type) return NULL;
    Object *inst = UnityStaticProperty(type, "Instance");
    if (inst && Get(inst, "get_gameObject")) return inst;
    ClassInfo *unityObj = FindClass("UnityEngine", "Object");
    ClassInfo *sysType = FindClass("System", "Type");
    Object *typeObj = (unityObj && sysType) ? unity.type_get_object(unity.class_get_type(type)) : NULL;
    const MethodInfo *findFirst = (unityObj && sysType) ? Overload(unityObj, "FindFirstObjectByType", 1, 0, sysType) : NULL;
    Object *found = (findFirst && typeObj && (unity.method_get_flags(findFirst, NULL) & 0x10))
        ? Call(findFirst, NULL, (void *[]){typeObj}, NULL) : NULL;
    if (found && UnityIsKind(found, type) && Get(found, "get_gameObject")) {
        return found;
    }
    NSArray<NSValue *> *all = FindAllObjects(type);
    NSUInteger count = all.count;
    if (!count) return NULL;
    UnitySceneCandidate stackBuf[32];
    UnitySceneCandidate *buf = count <= 32 ? stackBuf : (UnitySceneCandidate *)malloc(count * sizeof(UnitySceneCandidate));
    if (!buf) return NULL;
    for (NSUInteger i = 0; i < count; i++) {
        Object *candidate = all[i].pointerValue;
        BOOL hasGo = candidate && Get(candidate, "get_gameObject") != NULL;
        BOOL active = hasGo && UnityIsActiveInHierarchy(candidate);
        buf[i] = (UnitySceneCandidate){candidate, active, hasGo};
    }
    Object *selected = (Object *)GameFrameSelectSceneObject(buf, count);
    if (buf != stackBuf) free(buf);
    return selected;
}

static Object *FindSettingsButton(BOOL *outInRun) {
    ClassInfo *fightType = FindClassIn2("", "TheBazaar", "FightMenuDialog");
    for (NSValue *entry in FindAllObjects(fightType)) {
        Object *fight = entry.pointerValue;
        Object *holder = UnityFieldObject(fight, "SettingButton") ?: Get(fight, "get_SettingButton")
            ?: UnityFieldObject(fight, "settingButton") ?: UnityFieldObject(fight, "_settingButton");
        Object *button = Get(holder, "GetButton");
        if (UnityIsActiveInHierarchy(button)) {
            if (outInRun) *outInRun = YES;
            return button;
        }
    }
    ClassInfo *settingsType = FindClassIn2("", "TheBazaar", "SettingDialogsView");
    for (NSValue *entry in FindAllObjects(settingsType)) {
        Object *view = entry.pointerValue;
        Object *mainMenu = UnityFieldObject(view, "MainMenuSettingOptionButton")
            ?: Get(view, "get_MainMenuSettingOptionButton") ?: UnityFieldObject(view, "_mainMenuSettingOptionButton");
        if (UnityIsActiveInHierarchy(mainMenu)) {
            if (outInRun) *outInRun = NO;
            return mainMenu;
        }
        Object *heroSelect = UnityFieldObject(view, "HeroSelectSettingOptionButton")
            ?: Get(view, "get_HeroSelectSettingOptionButton") ?: UnityFieldObject(view, "_heroSelectSettingOptionButton");
        if (UnityIsActiveInHierarchy(heroSelect)) {
            if (outInRun) *outInRun = NO;
            return heroSelect;
        }
    }
    return NULL;
}

static BOOL CanvasGroupVisible(Object *group, float threshold) {
    if (!group) return NO;
    float alpha = 0.0f;
    return UnityUnboxFloat(Get(group, "get_alpha"), &alpha) && alpha > threshold;
}

static BOOL IsEndOfRunForAppState(Object *current) {
    if (!current) return NO;
    ClassInfo *ext = FindClass("TheBazaar", "DataExtensions");
    const MethodInfo *isEnd = ext ? Method(ext, "IsEndOfRunState", 1) : NULL;
    if (isEnd && (unity.method_get_flags(isEnd, NULL) & 0x10)) {
        void *args[] = {current};
        if (UnityUnboxBool(Call(isEnd, NULL, args, NULL))) return YES;
    }
    for (ClassInfo *type = unity.object_get_class(current); type; type = unity.class_get_parent(type)) {
        const char *name = unity.class_get_name(type);
        if (name && strstr(name, "EndOfRun")) return YES;
    }
    return NO;
}

static void ReadRunAndReplayForAppState(Object *current, BOOL endOfRun, BOOL isInCombat,
                                        BOOL *outInRun, BOOL *outReplay) {
    BOOL inRun = isInCombat;
    BOOL replay = NO;
    if (current) {
        ClassInfo *curType = unity.object_get_class(current);
        ClassInfo *replayType = FindClassIn2("TheBazaar", "", "ReplayState");
        if (replayType && unity.class_is_assignable_from(replayType, curType)) {
            replay = YES;
            inRun = YES;
        } else if (!endOfRun) {
            ClassInfo *runAppType = FindClassIn2("TheBazaar", "", "RunAppState");
            ClassInfo *startRunType = FindClassIn2("TheBazaar", "", "StartRunAppState");
            if ((runAppType && unity.class_is_assignable_from(runAppType, curType)) ||
                (startRunType && unity.class_is_assignable_from(startRunType, curType))) {
                inRun = YES;
            }
        }
    }
    if (outInRun) *outInRun = inRun;
    if (outReplay) *outReplay = replay;
}

static Object *FindRootCanvas(Object *component) {
    if (!component) return NULL;
    Object *graphic = Get(component, "get_targetGraphic");
    Object *canvas = graphic ? Get(graphic, "get_canvas") : NULL;
    ClassInfo *canvasType = FindClass("UnityEngine", "Canvas");
    ClassInfo *sysType = FindClass("System", "Type");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    ClassInfo *goType = FindClass("UnityEngine", "GameObject");
    Object *typeObj = (canvasType && sysType) ? unity.type_get_object(unity.class_get_type(canvasType)) : NULL;
    if (!canvas && compType && typeObj) {
        const MethodInfo *inParent1 = Overload(compType, "GetComponentInParent", 1, 0, sysType);
        if (inParent1) canvas = Call(inParent1, component, (void *[]){typeObj}, NULL);
        if (!canvas) {
            const MethodInfo *inParent2 = Overload(compType, "GetComponentInParent", 2, 0, sysType);
            if (inParent2) {
                bool includeInactive = true;
                canvas = Call(inParent2, component, (void *[]){typeObj, &includeInactive}, NULL);
            }
        }
    }
    if (!canvas && typeObj) {
        const MethodInfo *getGoComp = goType ? Overload(goType, "GetComponent", 1, 0, sysType) : NULL;
        const MethodInfo *getComp = compType ? Overload(compType, "GetComponent", 1, 0, sysType) : NULL;
        Object *cursor = Get(component, "get_transform");
        while (cursor) {
            Object *go = getGoComp ? Get(cursor, "get_gameObject") : NULL;
            Object *found = (go && getGoComp)
                ? Call(getGoComp, go, (void *[]){typeObj}, NULL)
                : (getComp ? Call(getComp, cursor, (void *[]){typeObj}, NULL) : NULL);
            if (found) { canvas = found; break; }
            cursor = Get(cursor, "get_parent");
        }
    }
    return canvas ? (Get(canvas, "get_rootCanvas") ?: canvas) : NULL;
}

static BOOL WorldToScreen2D(Object *camera, ClassInfo *vec3Type, float x, float y, float z,
                            float *outX, float *outY) {
    if (!camera) {
        *outX = x;
        *outY = y;
        return YES;
    }
    if (!vec3Type) return NO;
    ClassInfo *camType = FindClass("UnityEngine", "Camera");
    ClassInfo *camClass = camType ?: unity.object_get_class(camera);
    float pt[3] = {x, y, z};
    const MethodInfo *m1 = Overload(camClass, "WorldToScreenPoint", 1, 0, vec3Type)
        ?: Overload(unity.object_get_class(camera), "WorldToScreenPoint", 1, 0, vec3Type);
    Object *res = m1 ? Call(m1, camera, (void *[]){pt}, NULL) : NULL;
    if (!res) {
        const MethodInfo *m2 = Overload(camClass, "WorldToScreenPoint", 2, 0, vec3Type)
            ?: Overload(unity.object_get_class(camera), "WorldToScreenPoint", 2, 0, vec3Type);
        if (m2) {
            int32_t eye = 2; // MonoOrStereoscopicEye.Mono
            res = Call(m2, camera, (void *[]){pt, &eye}, NULL);
        }
    }
    if (!res || unity.object_get_class(res) != vec3Type) return NO;
    const float *out = (const float *)unity.object_unbox(res);
    *outX = out[0];
    *outY = out[1];
    return YES;
}

static CGRect ProjectScreenRect(Object *component, BOOL textBounds) {
    if (!component) return CGRectZero;
    ClassInfo *rectType = FindClass("UnityEngine", "RectTransform");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    ClassInfo *sysType = FindClass("System", "Type");
    Object *transform = Get(component, "get_transform");
    Object *rect = (transform && UnityIsKind(transform, rectType)) ? transform : NULL;
    if (!rect && rectType && compType && sysType) {
        const MethodInfo *getComp = Overload(compType, "GetComponent", 1, 0, sysType);
        if (getComp) {
            void *args[] = {unity.type_get_object(unity.class_get_type(rectType))};
            Object *found = args[0] ? Call(getComp, component, args, NULL) : NULL;
            if (found && UnityIsKind(found, rectType)) rect = found;
        }
    }
    if (!rect) {
        return CGRectZero;
    }
    Object *rootCanvas = FindRootCanvas(component);
    if (!rootCanvas) {
        return CGRectZero;
    }
    NSString *renderMode = UnityEnumName(Get(rootCanvas, "get_renderMode"));
    BOOL isOverlay = [renderMode isEqual:@"ScreenSpaceOverlay"];
    Object *camera = isOverlay ? NULL : Get(rootCanvas, "get_worldCamera");

    ClassInfo *vec3Type = FindClass("UnityEngine", "Vector3");
    ClassInfo *vec2Type = FindClass("UnityEngine", "Vector2");
    uint32_t align = 0;
    int32_t stride = vec3Type ? unity.class_value_size(vec3Type, &align) : 0;
    if (stride != 12) {
        return CGRectZero;
    }
    Object *corners = unity.array_new(vec3Type, 4);
    const MethodInfo *getCorners = Method(unity.object_get_class(rect), "GetWorldCorners", 1);
    if (!corners || !getCorners) {
        return CGRectZero;
    }
    BOOL gotCorners = NO;
    Call(getCorners, rect, (void *[]){corners}, &gotCorners);
    if (!gotCorners) {
        return CGRectZero;
    }

    typedef struct { float x, y, z; } HudVec3;
    typedef struct { float x, y; } HudVec2;
    const uint8_t *base = (const uint8_t *)corners + unity.array_object_header_size();
    HudVec3 c0, c2;
    memcpy(&c0, base, 12);
    memcpy(&c2, base + 24, 12);

    float blX = 0, blY = 0, trX = 0, trY = 0;
    if (!WorldToScreen2D(camera, vec3Type, c0.x, c0.y, c0.z, &blX, &blY) ||
        !WorldToScreen2D(camera, vec3Type, c2.x, c2.y, c2.z, &trX, &trY)) {
        return CGRectZero;
    }

    int w = 0, h = 0;
    ClassInfo *screenType = FindClass("UnityEngine", "Screen");
    const MethodInfo *getW = screenType ? Method(screenType, "get_width", 0) : NULL;
    const MethodInfo *getH = screenType ? Method(screenType, "get_height", 0) : NULL;
    if (getW && (unity.method_get_flags(getW, NULL) & 0x10)) w = UnityBoxedUInt(Call(getW, NULL, NULL, NULL)).intValue;
    if (getH && (unity.method_get_flags(getH, NULL) & 0x10)) h = UnityBoxedUInt(Call(getH, NULL, NULL, NULL)).intValue;
    if (w <= 0 || h <= 0) {
        Object *displaySize = Get(rootCanvas, "get_renderingDisplaySize");
        if (displaySize && vec2Type && unity.object_get_class(displaySize) == vec2Type) {
            HudVec2 ds = *(const HudVec2 *)unity.object_unbox(displaySize);
            if (isfinite(ds.x) && isfinite(ds.y)) {
                w = (int)lroundf(ds.x);
                h = (int)lroundf(ds.y);
            }
        }
    }
    if ((w <= 0 || h <= 0) && camera) {
        w = UnityBoxedUInt(Get(camera, "get_pixelWidth")).intValue;
        h = UnityBoxedUInt(Get(camera, "get_pixelHeight")).intValue;
    }
    if (w <= 0 || h <= 0) {
        return CGRectZero;
    }

    if (textBounds) {
        Object *bounds = Get(component, "get_textBounds"), *local = Get(rect, "get_rect");
        ClassInfo *bt = FindClass("UnityEngine", "Bounds"), *rt = FindClass("UnityEngine", "Rect");
        if (!UnityIsKind(bounds, bt) || !UnityIsKind(local, rt) ||
            unity.class_value_size(bt, &align) != 24 || unity.class_value_size(rt, &align) != 16) return CGRectZero;
        const float *b = unity.object_unbox(bounds), *r = unity.object_unbox(local);
        if (!(r[2] > 0 && r[3] > 0 && b[3] > 0 && b[4] > 0)) return CGRectZero;
        // TMP bounds are center/extents in the same local space as RectTransform.rect.
        float sx = (trX - blX) / r[2], sy = (trY - blY) / r[3];
        trX = blX + (b[0] + b[3] - r[0]) * sx;
        trY = blY + (b[1] + b[4] - r[1]) * sy;
        blX += (b[0] - b[3] - r[0]) * sx;
        blY += (b[1] - b[4] - r[1]) * sy;
    }
    CGFloat nx = blX / (CGFloat)w;
    CGFloat ny = ((CGFloat)h - trY) / (CGFloat)h;
    CGFloat nw = (trX - blX) / (CGFloat)w;
    CGFloat nh = (trY - blY) / (CGFloat)h;
    if (!isfinite(nx) || !isfinite(ny) || !isfinite(nw) || !isfinite(nh)) return CGRectZero;
    if (nw <= 0.005 || nh <= 0.005 || nw >= 0.5 || nh >= 0.5) return CGRectZero;
    CGFloat cx = nx + nw * 0.5, cy = ny + nh * 0.5;
    if (cx < 0 || cx > 1 || cy < 0 || cy > 1) return CGRectZero;
    return CGRectMake(nx, ny, nw, nh);
}

static CGRect NormalizedScreenRect(Object *component) {
    return ProjectScreenRect(component, NO);
}

static BPPClockState ReadWallClock(CGRect *rect) {
    ClassInfo *clock = FindClassIn3("TheBazaar.UI.GamePlayScene", "TheBazaar", "", "RealWorldClockView");
    ClassInfo *tmp = FindClass("TMPro", "TMP_Text") ?: FindClass("TMPro", "TextMeshProUGUI");
    BOOL found = NO, unmeasured = NO;
    for (NSValue *entry in FindObjectsIncludingInactive(clock, YES)) {
        Object *view = entry.pointerValue;
        found = YES;
        if (!UnityIsActiveInHierarchy(view)) continue;
        NSArray<NSValue *> *labels = UnityComponentsInChildren(view, tmp);
        if (!labels.count) unmeasured = YES;
        for (NSValue *item in labels) {
            Object *label = item.pointerValue;
            Object *enabled = Get(label, "get_isActiveAndEnabled");
            if (!UnityIsClass(enabled, "Boolean")) { unmeasured = YES; continue; }
            if (!UnityUnboxBool(enabled)) continue;
            NSString *value = UnityManagedString(Get(label, "get_text"));
            if (![value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) continue;
            CGRect text = ProjectScreenRect(label, YES);
            if (!CGRectIsEmpty(text) && CGRectGetMinX(text) >= 0) {
                *rect = text;
                return BPPClockVisible;
            }
            unmeasured = YES;
        }
    }
    return found && !unmeasured ? BPPClockHidden : BPPClockUnknown;
}

static CGFloat MainMenuCurrencyLeft(void) {
    ClassInfo *gem = FindClassIn3("TheBazaar.UI", "TheBazaar", "", "GemHUDViewComponent");
    ClassInfo *graphic = FindClass("UnityEngine.UI", "Graphic");
    CGFloat left = CGFLOAT_MAX;
    for (NSValue *entry in FindAllObjects(gem)) {
        Object *view = entry.pointerValue;
        if (!UnityIsActiveInHierarchy(view)) continue;
        CGRect rect = NormalizedScreenRect(view);
        if (!CGRectIsEmpty(rect)) left = MIN(left, CGRectGetMinX(rect));
        for (NSValue *item in UnityComponentsInChildren(view, graphic)) {
            if (!UnityUnboxBool(Get(item.pointerValue, "get_isActiveAndEnabled"))) continue;
            rect = NormalizedScreenRect(item.pointerValue);
            if (!CGRectIsEmpty(rect)) left = MIN(left, CGRectGetMinX(rect));
        }
    }
    return left > 0 && left <= 1 ? left : 0;
}

@interface GameFrameCoordinator ()
@property(nonatomic) BOOL started;
@property(nonatomic) BOOL inFrame;
@property(nonatomic) BOOL attemptedCanvas;
@property(nonatomic, readwrite) BOOL hasCanvasCallback;
@property(nonatomic) GCHandle settingsAnchor;
@property(nonatomic) GCHandle historyMenu;
@property(nonatomic) GCHandle fightHistoryDialog;
@property(nonatomic) NSTimeInterval nextFightLookup;
@property(nonatomic) CGRect lastFightRect;
@property(nonatomic) BOOL fightHistoryRequested;
@property(nonatomic) NSTimeInterval nextHistoryMenuCheck;
@property(nonatomic) BOOL settingsInRun;
@property(nonatomic) NSTimeInterval nextAnchorCheck;
@property(nonatomic) GCHandle popupManager;
@property(nonatomic) NSTimeInterval nextPopupCheck;
@property(nonatomic) GCHandle sceneLoaderHandle;
@property(nonatomic) GCHandle loadingScreenHandle;
@property(nonatomic) GCHandle betweenSceneHandle;
@property(nonatomic) GCHandle searchTransitionHandle;
@property(nonatomic) GCHandle appLoadingHandle;
@property(nonatomic) BOOL hudPosted;
@property(nonatomic) BOOL lastHudVisible;
@property(nonatomic) BOOL lastHudInRun;
@property(nonatomic) CGRect lastGearRect;
@property(nonatomic) CGRect wallClock;
@property(nonatomic) BPPClockState clockState;
@property(nonatomic) CGFloat currencyLeftNorm;
@property(nonatomic) BOOL anchorMiss;
@property(nonatomic) double nextLatencyAnchor;
@property(nonatomic) NSString *hudLanguage;
@property(nonatomic) GameFrameSnapshot *snapshot;
- (void)tickFromCanvas:(BOOL)fromCanvas;
@end

static GameFrameCoordinator *sharedFrameCoordinator;

static void BeforeCanvasFrame(void *target, const MethodInfo *method) {
    @autoreleasepool { [sharedFrameCoordinator tickFromCanvas:YES]; }
}

static void FinalCanvasFrame(void *target, const MethodInfo *method) {
    if (!sharedFrameCoordinator.inFrame) BPPTooltipDockBeforeRender();
}

static BOOL InstallCanvasCallback(const char *event, void *callback) {
    ClassInfo *canvas = FindClass("UnityEngine", "Canvas");
    const MethodInfo *add = Method(canvas, event, 1);
    if (!add) return NO;
    ClassInfo *delegateType = unity.class_from_type(unity.method_get_param(add, 0));
    static const uint32_t expected[5] = {0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040};
    Object *delegate = UnityCreateInvokeDelegate(delegateType, 0, expected, callback);
    if (!delegate) return NO;
    void *addArgs[] = {delegate};
    BOOL registered = NO;
    Call(add, NULL, addArgs, &registered);
    return registered;
}

@implementation GameFrameCoordinator {
    GameFrameScheduler _scheduler;
    GameFrameSnapshot *_replayFrame;
}

+ (instancetype)sharedCoordinator {
    if (!sharedFrameCoordinator) sharedFrameCoordinator = [GameFrameCoordinator new];
    return sharedFrameCoordinator;
}

- (instancetype)init {
    if ((self = [super init])) {
        GameFrameSchedulerInit(&_scheduler);
        _snapshot = [GameFrameSnapshot new];
    }
    return self;
}

- (void)start {
    if (self.started) return;
    self.started = YES;
    sharedFrameCoordinator = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.10 repeats:YES block:^(NSTimer *t) {
        [self tickFromCanvas:NO];
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (Object *)cachedObjectInSlot:(GCHandle *)slot
                          type:(ClassInfo *)type
                   allowSearch:(BOOL)allowSearch {
    if (!slot) return NULL;
    Object *obj = *slot ? unity.gchandle_get_target(*slot) : NULL;
    if (obj && Get(obj, "get_gameObject")) return obj;
    if (*slot) {
        unity.gchandle_free(*slot);
        *slot = 0;
    }
    if (!type || !allowSearch) return NULL;
    Object *found = FindSceneObject(type);
    if (found) *slot = unity.gchandle_new(found, false);
    return found;
}

- (BOOL)isSlotAlive:(GCHandle *)slot {
    if (!slot || !*slot) return NO;
    Object *obj = unity.gchandle_get_target(*slot);
    if (obj && Get(obj, "get_gameObject")) return YES;
    unity.gchandle_free(*slot);
    *slot = 0;
    return NO;
}

static BOOL LoadingControllerCoversScreen(Object *loading, NSString * __autoreleasing *outReason) {
    if (!loading || !UnityUnboxBool(Get(loading, "get_isActiveAndEnabled"))) return NO;
    if (UnityUnboxBool(Get(loading, "get_IsFadingOut"))) {
        if (outReason) *outReason = @"loading_fading";
        return YES;
    }
    Object *fade = Get(loading, "get_FadeAlpha") ?: UnityFieldObject(loading, "FadeAlpha")
        ?: UnityFieldObject(loading, "_fadeAlpha");
    float alpha = 0.0f;
    // LoadingScreenController keeps FadeAlpha < 1.0f while covering the screen and fades it toward 1.0f as it exits.
    if (UnityUnboxFloat(fade, &alpha) && alpha < 1.0f) {
        if (outReason) *outReason = @"loading_alpha";
        return YES;
    }
    return NO;
}

- (BOOL)isChangingOrLoadingWithData:(ClassInfo *)data
                           appState:(Object *)appState
                                now:(NSTimeInterval)now
                          isLowFreq:(BOOL)isLowFreq
                        activeScene:(NSString * __autoreleasing *)outScene
                             reason:(NSString * __autoreleasing *)outReason {
    NSString *sceneName = nil;

    ClassInfo *loaderType = FindClassIn2("", "TheBazaar", "SceneLoader");
    BOOL loaderReady = loaderType && (unity.class_is_inited(loaderType) || !Method(loaderType, ".cctor", 0));
    if (loaderReady) {
        const MethodInfo *isTrans = Method(loaderType, "get_IsTransitioning", 0);
        if (isTrans && (unity.method_get_flags(isTrans, NULL) & 0x10) &&
            UnityUnboxBool(Call(isTrans, NULL, NULL, NULL))) {
            GameFrameScheduleCanScanTransitions(&_scheduler, now, GameFrameHashCString(NULL), (uintptr_t)appState, YES);
            if (outScene) *outScene = sceneName;
            if (outReason) *outReason = @"scene_trans";
            return YES;
        }
        const MethodInfo *activeSceneMethod = Method(loaderType, "get_ActiveScene", 0);
        if (activeSceneMethod && (unity.method_get_flags(activeSceneMethod, NULL) & 0x10)) {
            sceneName = UnityEnumName(Call(activeSceneMethod, NULL, NULL, NULL));
        }
        if (outScene) *outScene = sceneName;
        if ([sceneName isEqual:@"DefaultLoading"] || [sceneName isEqual:@"GameplayLoading"] ||
            [sceneName isEqual:@"InitializationScene"]) {
            GameFrameScheduleCanScanTransitions(&_scheduler, now, GameFrameHashCString(sceneName.UTF8String),
                                                (uintptr_t)appState, YES);
            if (outReason) *outReason = @"scene_loading_id";
            return YES;
        }
    } else if (outScene) {
        *outScene = nil;
    }

    Object *dataLoading = UnityStaticProperty(data, "LoadingScreenController");
    NSString *dataLoadingReason = nil;
    BOOL dataLoadingCovering = LoadingControllerCoversScreen(dataLoading, &dataLoadingReason);
    Object *newDay = UnityStaticProperty(data, "NewDayTransitionController");
    BOOL newDayActive = newDay && UnityUnboxBool(Get(newDay, "get_IsActive"));

    ClassInfo *searchType = FindClassIn2("", "TheBazaar", "SearchOpponentTransition");
    BOOL searchStaticTrans = NO;
    if (searchType && (unity.class_is_inited(searchType) || !Method(searchType, ".cctor", 0))) {
        const MethodInfo *isInTrans = Method(searchType, "get_IsInTransition", 0);
        if (isInTrans && (unity.method_get_flags(isInTrans, NULL) & 0x10) &&
            UnityUnboxBool(Call(isInTrans, NULL, NULL, NULL))) {
            searchStaticTrans = YES;
        }
    }
    BOOL covered = BPPHudCovered(searchStaticTrans, newDayActive);
    BOOL staticActive = covered || dataLoadingCovering;

    BOOL canScan = isLowFreq && GameFrameScheduleCanScanTransitions(&_scheduler, now,
        GameFrameHashCString(sceneName.UTF8String), (uintptr_t)appState, staticActive);
    BOOL didScan = NO;

    if (loaderReady) {
        if (![self isSlotAlive:&_sceneLoaderHandle] && canScan) didScan = YES;
        Object *loader = [self cachedObjectInSlot:&_sceneLoaderHandle type:loaderType allowSearch:canScan];
        if (loader && UnityUnboxBool(Get(loader, "get_IsLoading"))) {
            if (didScan) {
                BOOL missing = !dataLoading && ![self isSlotAlive:&_loadingScreenHandle];
                GameFrameScheduleNoteTransitionScan(&_scheduler, now, missing);
            }
            if (outReason) *outReason = @"scene_loading";
            return YES;
        }
    }

    if (dataLoadingCovering) {
        if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
        if (outReason) *outReason = dataLoadingReason;
        return YES;
    }
    if (!dataLoading) {
        ClassInfo *loadingType = FindClassIn2("TheBazaar", "", "LoadingScreenController");
        if (loadingType) {
            if (![self isSlotAlive:&_loadingScreenHandle] && canScan) didScan = YES;
            Object *loading = [self cachedObjectInSlot:&_loadingScreenHandle type:loadingType allowSearch:canScan];
            NSString *loadingReason = nil;
            if (LoadingControllerCoversScreen(loading, &loadingReason)) {
                if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
                if (outReason) *outReason = loadingReason;
                return YES;
            }
        }
    }

    if (covered) {
        if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
        if (outReason) *outReason = newDayActive ? @"new_day" : @"search_opp";
        return YES;
    }

    ClassInfo *betweenType = FindClassIn2("", "TheBazaar", "BetweenSceneController");
    if (betweenType) {
        if (![self isSlotAlive:&_betweenSceneHandle] && canScan) didScan = YES;
        Object *between = [self cachedObjectInSlot:&_betweenSceneHandle type:betweenType allowSearch:canScan];
        if (between && UnityIsActiveInHierarchy(between) &&
            CanvasGroupVisible(UnityFieldObject(between, "_baseGroup"), 0.01f)) {
            if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
            if (outReason) *outReason = @"between_scene";
            return YES;
        }
    }

    if (searchType) {
        if (![self isSlotAlive:&_searchTransitionHandle] && canScan) didScan = YES;
        Object *search = [self cachedObjectInSlot:&_searchTransitionHandle type:searchType allowSearch:canScan];
        if (search && UnityIsActiveInHierarchy(search) &&
            CanvasGroupVisible(UnityFieldObject(search, "_canvasGroup"), 0.01f)) {
            if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
            if (outReason) *outReason = @"search_opp_alpha";
            return YES;
        }
    }

    ClassInfo *appLoadingType = FindClassIn2("TheBazaar", "", "UIAppLoadingScreen");
    if (appLoadingType) {
        if (![self isSlotAlive:&_appLoadingHandle] && canScan) didScan = YES;
        Object *appLoading = [self cachedObjectInSlot:&_appLoadingHandle type:appLoadingType allowSearch:canScan];
        if (appLoading && UnityIsActiveInHierarchy(appLoading)) {
            if (didScan) GameFrameScheduleNoteTransitionScan(&_scheduler, now, YES);
            if (outReason) *outReason = @"app_loading";
            return YES;
        }
    }

    if (didScan) {
        BOOL anyMissing =
            (loaderType && ![self isSlotAlive:&_sceneLoaderHandle]) ||
            (!dataLoading && ![self isSlotAlive:&_loadingScreenHandle]) ||
            (betweenType && ![self isSlotAlive:&_betweenSceneHandle]) ||
            (searchType && ![self isSlotAlive:&_searchTransitionHandle]) ||
            (appLoadingType && ![self isSlotAlive:&_appLoadingHandle]);
        GameFrameScheduleNoteTransitionScan(&_scheduler, now, anyMissing);
    }
    if (outReason) *outReason = @"-";
    return NO;
}

- (Object *)resolvePopupManagerAllowSearch:(BOOL)allowSearch now:(NSTimeInterval)now {
    Object *popup = self.popupManager ? unity.gchandle_get_target(self.popupManager) : NULL;
    if (popup && Get(popup, "get_gameObject")) return popup;
    if (self.popupManager) {
        unity.gchandle_free(self.popupManager);
        self.popupManager = 0;
    }
    if (!allowSearch || now < self.nextPopupCheck) return NULL;
    self.nextPopupCheck = now + 0.5;
    ClassInfo *popupType = FindClassIn2("TheBazaar", "", "PopupManager");
    Object *found = FindSceneObject(popupType);
    if (found) {
        self.popupManager = unity.gchandle_new(found, false);
        return found;
    }
    return NULL;
}

- (void)ensureCanvasCallback {
    if (self.attemptedCanvas) return;
    if (!FindClass("UnityEngine", "Canvas")) return;
    self.attemptedCanvas = YES;
    self.hasCanvasCallback = InstallCanvasCallback("add_preWillRenderCanvases", (void *)BeforeCanvasFrame);
    if (self.hasCanvasCallback)
        InstallCanvasCallback("add_willRenderCanvases", (void *)FinalCanvasFrame);
    if (self.onCanvasCallbackStatus) self.onCanvasCallbackStatus(self.hasCanvasCallback);
}

- (void)requestFightHistory {
    // Recheck the active menu and game state on the Unity frame before opening.
    self.fightHistoryRequested = !CGRectIsEmpty(self.lastFightRect);
}

- (CGRect)historyAnchor:(GameFrameSnapshot *)snapshot {
    HistoryAccess access = {
        .settingsOpen = snapshot.isSettingsOpen,
        .inRun = snapshot.inGameScene && snapshot.run && (snapshot.clockInRun || snapshot.role),
        .playing = snapshot.combat || snapshot.isReplay,
        .blocked = !snapshot.appState || snapshot.changing || snapshot.endOfRun ||
            snapshot.inspecting || [CoreWebHost sharedHost].isAnyPanelVisible,
    };
    if (!access.inRun && _fightHistoryDialog) {
        unity.gchandle_free(_fightHistoryDialog);
        _fightHistoryDialog = 0;
    }
    if (!access.inRun || access.settingsOpen || access.playing || access.blocked) return CGRectZero;
    BOOL scan = snapshot.now >= self.nextFightLookup;
    if (scan) self.nextFightLookup = snapshot.now + 1;
    Object *dialog = [self cachedObjectInSlot:&_fightHistoryDialog
        type:scan ? FindClassIn2("", "TheBazaar", "FightMenuDialog") : NULL allowSearch:scan];
    Object *panel = UnityFieldObject(dialog, "fightMenuDialog");
    if (!UnityIsActiveInHierarchy(dialog) || !UnityUnboxBool(Get(panel, "get_activeInHierarchy")))
        return CGRectZero;
    Object *holder = UnityFieldObject(dialog, "continueButton");
    Object *resume = Get(holder, "GetButton") ?: holder;
    BOOL options = NO;
    access.fightMenuOpen = UnityIsActiveInHierarchy(resume) &&
        UnityFieldBool(dialog, "IsInOptionMenu", &options) && !options;
    if (HistoryPath(access) != HistoryFightMenu) return CGRectZero;
    return NormalizedScreenRect(resume);
}

- (void)updateShortcutHudWithSnapshot:(GameFrameSnapshot *)snapshot anchor:(Object *)anchor {
    CGRect fightRect = [self historyAnchor:snapshot];
    if (self.fightHistoryRequested) {
        self.fightHistoryRequested = NO;
        if (!CGRectIsEmpty(fightRect) && CGRectEqualToRect(fightRect, self.lastFightRect)) {
            [[CoreWebHost sharedHost] openHistory];
            fightRect = CGRectZero;
        }
    }
    BOOL anchorAvailable = anchor && UnityIsActiveInHierarchy(anchor);
    CGRect gearRect = (anchorAvailable && !snapshot.isInCombat && !snapshot.hasPopup &&
                       !snapshot.inspecting && !snapshot.changing && !snapshot.endOfRun)
        ? NormalizedScreenRect(anchor) : CGRectZero;
    BOOL visible = !CGRectIsEmpty(gearRect);
    // Hiding the gear for combat or a popup doesn't imply a return to the lobby.
    BOOL inRun = anchorAvailable ? self.settingsInRun :
        (snapshot.activeScene.length ? snapshot.inGameScene : self.lastHudInRun);
    BOOL runChanged = inRun != self.lastHudInRun;
    BOOL latencyEnabled = BPPLatencyPreference(NSUserDefaults.standardUserDefaults);
    BOOL latencyChanged = NO;
    if (visible && latencyEnabled && ![CoreWebHost sharedHost].isAnyPanelVisible) {
        if (BPPLatencyVisible()) BPPLatencyHeartbeat();
        // Measure before posting the first visible frame, even without a running probe.
        if (!self.lastHudVisible || runChanged || !self.nextLatencyAnchor || snapshot.now >= self.nextLatencyAnchor) {
            latencyChanged = !self.nextLatencyAnchor;
            self.nextLatencyAnchor = snapshot.now + .5;
            Object *prefs = UnityStaticProperty(FindClassIn2("", "TheBazaar", "PlayerPreferences"), "Data");
            NSString *language = UnityManagedString(Get(prefs, "get_LanguageCode")) ?: @"";
            latencyChanged = latencyChanged || ![language isEqual:self.hudLanguage];
            self.hudLanguage = language;
            CGRect clock = CGRectZero;
            BPPClockState state = inRun ? ReadWallClock(&clock) : BPPClockUnknown;
            CGFloat currency = inRun ? 0 : MainMenuCurrencyLeft();
            BOOL missed = !runChanged && (inRun
                ? state == BPPClockUnknown && self.clockState == BPPClockVisible
                : !currency && self.currencyLeftNorm > 0);
            if ((!missed || self.anchorMiss) && (state != self.clockState ||
                fabs(currency - self.currencyLeftNorm) > .002 ||
                fabs(CGRectGetMinX(clock) - CGRectGetMinX(self.wallClock)) > .002 ||
                fabs(CGRectGetMidY(clock) - CGRectGetMidY(self.wallClock)) > .002)) {
                self.clockState = state;
                self.currencyLeftNorm = currency;
                self.wallClock = clock;
                latencyChanged = YES;
            }
            self.anchorMiss = missed;
        }
    } else if (self.nextLatencyAnchor && (!latencyEnabled || snapshot.changing || runChanged)) {
        self.nextLatencyAnchor = 0;
        self.anchorMiss = NO;
        self.clockState = BPPClockUnknown;
        self.currencyLeftNorm = 0;
        self.wallClock = CGRectZero;
        latencyChanged = YES;
    }

    if (BPPDebugLogIsEnabled()) {
        BPPDebugLog(@"hud", [NSString stringWithFormat:
            @"visible=%d run=%d anchor=%d combat=%d popup=%d inspecting=%d changing=%d reason=%@ end=%d",
            visible, inRun, anchorAvailable, snapshot.isInCombat, snapshot.hasPopup,
            snapshot.inspecting, snapshot.changing, snapshot.chgReason ?: @"-", snapshot.endOfRun]);
    }

    BOOL rectChanged = !CGRectEqualToRect(fightRect, self.lastFightRect) || fabs(gearRect.origin.x - self.lastGearRect.origin.x) > 0.002 ||
        fabs(gearRect.origin.y - self.lastGearRect.origin.y) > 0.002 ||
        fabs(gearRect.size.width - self.lastGearRect.size.width) > 0.002 ||
        fabs(gearRect.size.height - self.lastGearRect.size.height) > 0.002;
    if (latencyChanged || !self.hudPosted || visible != self.lastHudVisible || runChanged || rectChanged) {
        self.hudPosted = YES;
        self.lastHudVisible = visible;
        self.lastHudInRun = inRun;
        self.lastGearRect = gearRect;
        self.lastFightRect = fightRect;
        NSDictionary *info = @{
            @"visible": @(visible),
            @"inRun": @(inRun),
            @"fightRect": [NSValue valueWithCGRect:fightRect],
            @"latencyAnchorReady": @(self.nextLatencyAnchor > 0),
            @"wallClock": [NSValue valueWithCGRect:self.wallClock],
            @"clockState": @(self.clockState),
            @"currencyLeftNorm": @(self.currencyLeftNorm),
            @"language": self.hudLanguage ?: @"",
            @"gearRect": [NSValue valueWithCGRect:gearRect],
        };
        [NSNotificationCenter.defaultCenter postNotificationName:BPPShortcutHudChanged object:nil userInfo:info];
    }
}

- (void)tickFromCanvas:(BOOL)fromCanvas {
    if (self.inFrame || UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !BindUnity()) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    // Subscribe before the lobby can dispatch initialization or the first sync.
    BPPInstallRunSkills();
    GameFrameTickPlan plan = GameFrameScheduleTick(&_scheduler, now, fromCanvas, self.hasCanvasCallback);
    if (!plan.shouldRun) return;

    self.inFrame = YES;
    if (plan.isLowFreq) [self ensureCanvasCallback];

    // No stale Unity references from the lobby. Only the replay driver and clock
    // consume this sample. The full path resumes as soon as return starts.
    if (NativeReplayReducedFrame()) {
        BPPHapticsSilence();
        BPPAudioBankReset();
        BPPDisplayTick(FindAllObjects, now, BPPProtected, 0);
        BPPRankDisplayTick(false, false, false, now, NULL);
        BPPCollectionFilterTick(false, false, now);
        if (!_replayFrame) {
            _replayFrame = [GameFrameSnapshot new];
            [self updateShortcutHudWithSnapshot:_replayFrame anchor:NULL];
            [[CoreWebHost sharedHost] setInRun:YES];
        }
        _replayFrame.now = now;
        _replayFrame.isLowFreq = plan.isLowFreq;
        _replayFrame.isFallbackTick = plan.isFallback;
        if (plan.isLowFreq) {
            ClassInfo *data = FindClass("TheBazaar", "Data");
            Object *active = UnityStaticGetter(data, "get_IsInCombat");
            if (UnityIsClass(active, "Boolean")) _replayFrame.isInCombat = UnityUnboxBool(active);
            Object *tooltip = UnityStaticProperty(data, "TooltipParentComponent");
            _replayFrame.inspecting = UnityUnboxBool(Get(tooltip, "get_IsPrimaryTooltipVisible"));
            Object *popup = [self resolvePopupManagerAllowSearch:NO now:now];
            _replayFrame.hasPopup = UnityUnboxBool(Get(popup, "get_IsAnyPopupOpen")) ||
                UnityUnboxBool(Get(popup, "get_IsSettingsOpen"));
        }
        BPPCombatStatusTick(plan.isFallback, _replayFrame.hasPopup, _replayFrame.inspecting,
                           NO, NO, NO, YES, _replayFrame.isInCombat, now);
        NRPlaybackTick(_replayFrame);
        self.inFrame = NO;
        return;
    }
    _replayFrame = nil;

    ClassInfo *data = FindClass("TheBazaar", "Data");
    ClassInfo *app = FindClassIn2("TheBazaar", "", "AppState");
    Object *appState = UnityStaticProperty(app, "CurrentState");
    Object *currentState = UnityStaticProperty(data, "CurrentState");
    Object *run = UnityStaticProperty(data, "Run");
    Object *player = Get(run, "get_Player");
    Object *parent = UnityStaticProperty(data, "TooltipParentComponent");
    Object *primaryCtrl = Get(parent, "get_CardTooltipController");
    BOOL primaryVisible = UnityUnboxBool(Get(parent, "get_IsPrimaryTooltipVisible"));
    Object *primaryCurrentCard = Get(primaryCtrl, "get_CurrentCard");
    BOOL isInCombat = UnityUnboxBool(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL));
    NSString *role = EncounterRoleForAppState(appState);
    BOOL combat = [role isEqual:@"combat"] || isInCombat;
    BOOL endOfRun = IsEndOfRunForAppState(appState);

    Object *anchor = self.settingsAnchor ? unity.gchandle_get_target(self.settingsAnchor) : NULL;
    if (plan.isLowFreq && !isInCombat && (!anchor || !UnityIsActiveInHierarchy(anchor)) && now >= self.nextAnchorCheck) {
        self.nextAnchorCheck = now + 0.25;
        if (self.settingsAnchor) {
            unity.gchandle_free(self.settingsAnchor);
            self.settingsAnchor = 0;
        }
        BOOL inRun = NO;
        Object *found = FindSettingsButton(&inRun);
        if (found) {
            self.settingsAnchor = unity.gchandle_new(found, false);
            self.settingsInRun = inRun;
            anchor = found;
        } else {
            self.settingsInRun = NO;
            anchor = NULL;
        }
    }
    BOOL anchorAvailable = anchor && UnityIsActiveInHierarchy(anchor);

    Object *popup = [self resolvePopupManagerAllowSearch:plan.isLowFreq now:now];
    BOOL hasPopupManager = popup != NULL;
    BOOL anyPopupOpen = hasPopupManager && UnityUnboxBool(Get(popup, "get_IsAnyPopupOpen"));
    BOOL settingsOpen = hasPopupManager && UnityUnboxBool(Get(popup, "get_IsSettingsOpen"));
    BOOL hasPopup = anyPopupOpen || settingsOpen;
    BOOL inspecting = (primaryVisible && primaryCurrentCard != NULL) ||
        (self.inspectingProvider ? self.inspectingProvider() : NO);

    NSString *activeScene = nil;
    NSString *chgReason = @"-";
    BOOL changing = [self isChangingOrLoadingWithData:data appState:appState now:now
                                            isLowFreq:plan.isLowFreq activeScene:&activeScene reason:&chgReason];
    BOOL clockInRun = NO, isReplay = NO;
    ReadRunAndReplayForAppState(appState, endOfRun, isInCombat, &clockInRun, &isReplay);
    BOOL inGameScene = (!activeScene.length || [activeScene isEqual:@"GameScene"]);
    BOOL clockInRunReady = inGameScene && clockInRun &&
        (isInCombat || isReplay || (anchorAvailable && self.settingsInRun));

    GameFrameSnapshot *snap = self.snapshot;
    BOOL refreshHud = BPPHudRefresh(plan.isLowFreq, changing, snap.changing);
    snap.now = now;
    snap.isLowFreq = plan.isLowFreq;
    snap.isFallbackTick = plan.isFallback;
    snap.dataClass = data;
    snap.appState = appState;
    snap.currentState = currentState;
    snap.run = run;
    snap.player = player;
    snap.tooltipParent = parent;
    snap.primaryController = primaryCtrl;
    snap.primaryVisible = primaryVisible;
    snap.primaryCurrentCard = primaryCurrentCard;
    snap.isInCombat = isInCombat;
    snap.role = role;
    snap.combat = combat;
    snap.endOfRun = endOfRun;
    snap.clockInRun = clockInRun;
    snap.isReplay = isReplay;
    snap.hasPopupManager = hasPopupManager;
    if (plan.isLowFreq && inGameScene) snap.mobileSkillOverlay = UnityFieldObject(popup, "_mobileSkillOverlay");
    snap.hasPopup = hasPopup;
    snap.isSettingsOpen = settingsOpen;
    snap.inspecting = inspecting;
    snap.changing = changing;
    snap.activeScene = activeScene;
    snap.chgReason = chgReason;
    snap.settingsAnchorAvailable = anchorAvailable;
    snap.settingsInRun = self.settingsInRun;
    snap.inGameScene = inGameScene;

    BOOL replayGuard = NativeReplayPlaybackActive();
    BPPDisplayContext context = BPPProtected;
    if (!replayGuard && !changing && !isReplay && !combat && !endOfRun && activeScene.length &&
        !UnityIsKind(appState, FindClass("TheBazaar", "EndRunVictoryState")) &&
        !UnityIsKind(appState, FindClass("TheBazaar", "EndRunDefeatState"))) {
        BOOL lobby = !inGameScene && !role && !clockInRun && anchorAvailable && !self.settingsInRun;
        if ([CoreWebHost sharedHost].isAnyPanelVisible) {
            if ((lobby || role || clockInRun) && !BPPCatalogArtworkIsBusy()) context = BPPPanel;
        } else if (lobby && !hasPopup && !inspecting) context = BPPLobby;
        else context = BPPPlaying;
    }
    BPPDisplayTick(FindAllObjects, now, context, (uintptr_t)appState);
    BPPCombatStatusTick(plan.isFallback, hasPopup, inspecting, changing || replayGuard, endOfRun,
        clockInRunReady, inGameScene && isReplay, inGameScene && isInCombat, now);

    if (replayGuard) BPPHapticsSilence();
    if (refreshHud) [self updateShortcutHudWithSnapshot:snap anchor:anchor];
    if (plan.isLowFreq) {
        if (!changing && !replayGuard) BPPFontTick(activeScene, now);
        [[CoreWebHost sharedHost] setInRun:(role != nil || isInCombat || self.settingsInRun)];
    }

    BPPHistoryTick(snap);
    if (!replayGuard) {
        [self updateHistoryMenu:snap];
        if (self.onFrame) self.onFrame(snap);
    }
    bool outsideRun = !replayGuard && !changing && !isReplay && !combat && !clockInRun && !role && !endOfRun;
    bool collections = outsideRun && UnityUnboxBool(UnityStaticGetter(
        FindClass("TheBazaar.UI", "CollectionUIController"), "InCollectionsScene"));
    // Data.Run can retain default player data on the menu. Require the live
    // lobby anchor, a known menu scene and the same run exclusions as rank.
    BOOL audioLobby = context == BPPLobby && outsideRun && !collections && NRLobbyName(activeScene);
    if (!audioLobby) BPPAudioBankReset();
    if (plan.isLowFreq) BPPAudioBankTick(now, audioLobby);
    BPPCollectionFilterTick(collections, plan.isLowFreq, now);
    BPPRankDisplayTick(outsideRun && !collections && ![activeScene isEqual:@"GameScene"],
                       !replayGuard && endOfRun && !changing, plan.isLowFreq, now, player);
    BOOL dockEnabled = inGameScene && !endOfRun && !replayGuard && !isReplay && (role || clockInRun || run);
    BPPTooltipDockTick(dockEnabled ? parent : NULL, primaryCtrl, primaryVisible, now);
    self.inFrame = NO;
}

- (void)updateHistoryMenu:(GameFrameSnapshot *)snap {
    // The navigation menu is itself a popup. It can exist before AppState or the gear HUD.
    BOOL eligible = !snap.clockInRun && !snap.role && !snap.combat && !snap.endOfRun &&
        !snap.changing && ![snap.activeScene isEqual:@"GameScene"];
    if (!eligible && !_historyMenu) return;
    BOOL search = eligible && snap.isLowFreq && snap.now >= _nextHistoryMenuCheck;
    ClassInfo *type = search ? FindClass("TheBazaar.UI.Menu", "NavigationMenuController") : NULL;
    if (search) _nextHistoryMenuCheck = snap.now + 1;
    Object *menu = eligible ? [self cachedObjectInSlot:&_historyMenu type:type allowSearch:search] : NULL;
    if (!UnityIsActiveInHierarchy(menu) || !UnityUnboxBool(Get(menu, "get_isActiveAndEnabled"))) {
        if (_historyMenu) unity.gchandle_free(_historyMenu);
        _historyMenu = 0;
        menu = NULL;
    }
    BPPHistoryMenuTick(menu, snap.now, snap.isLowFreq);
}

- (BOOL)shouldScanSettingsWithMounted:(BOOL)isMounted
                                  now:(NSTimeInterval)now
                      hasPopupManager:(BOOL)hasPopupManager
                       isSettingsOpen:(BOOL)isSettingsOpen {
    return GameFrameScheduleShouldScanSettings(&_scheduler, now, isMounted, hasPopupManager, isSettingsOpen);
}

- (BOOL)shouldRefreshEncounterInventoryForSnapshot:(GameFrameSnapshot *)snapshot
                                     tooltipActive:(BOOL)tooltipActive {
    BOOL inNonCombatRun = snapshot.role != nil && !snapshot.combat;
    return GameFrameScheduleShouldRefreshEncounterInventory(&_scheduler, snapshot.now,
        inNonCombatRun, tooltipActive, (uintptr_t)snapshot.run, (uintptr_t)snapshot.currentState);
}

- (BOOL)shouldPrewarmEnchantmentsForSnapshot:(GameFrameSnapshot *)snapshot
                                 enchantAlways:(BOOL)enchantAlways
                           sceneEnchantDefault:(BOOL)sceneEnchantDefault {
    return GameFrameScheduleShouldPrewarmEnchantments(enchantAlways, sceneEnchantDefault,
        snapshot.combat, snapshot.hasPopup, snapshot.changing);
}

@end
