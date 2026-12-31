#import "HapticsObserver.h"
#import "HistoryValues.h"
#import "NativeReplay.h"
#import "QoL.h"
#import "RunMessageHooks.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static HapticsPolicy policy = {.muted = true};
static BOOL enabled, active, touched, combat, changing, gamepad, armed, confirmEnable;
static NSString *dragID, *section, *socket;
static uintptr_t hover, focused, pressed;
static uint64_t pressSequence;
static unsigned hooks, listeners;

unsigned BPPHapticsHookMask(void) { return hooks; }
unsigned BPPHapticsListenerCount(void) { return listeners; }

static uint64_t Now(void) { return (uint64_t)(CACurrentMediaTime() * 1000); }

static void Interrupt(BOOL muted) {
    HPInterrupt(&policy, muted);
    dragID = section = socket = nil;
    hover = focused = pressed = 0;
    armed = NO;
}

void BPPHapticsActivate(BOOL foreground) {
    active = foreground;
    touched = NO;
    confirmEnable = NO;
    enabled = BPPHapticsPreference(NSUserDefaults.standardUserDefaults);
    Interrupt(YES);
    BPPHapticsSetActive(active && enabled);
}

// Only the game window's UIKit observer can unlock feedback for this foreground session.
void BPPHapticsTouchBegan(void) {
    if (active && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) touched = YES;
}

static BOOL Live(void) {
    return active && enabled && touched && !policy.muted && !NativeReplayPlaybackActive() &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

static void Emit(HPCue cue) {
    if (cue && Live()) BPPHapticsPlay(cue, false);
}

void BPPHapticsTap(HPCue cue) {
    if (Live()) Emit(HPInteraction(&policy, cue, Now(), false));
}

void BPPHapticsSetEnabled(BOOL value) {
    enabled = value;
    BPPHapticsSetActive(active && enabled);
    // While disabled there is no live frame. Recheck replay/spectator guards before confirming.
    Interrupt(YES);
    confirmEnable = enabled && active && touched;
}

static Object *Singleton(const char *name) {
    ClassInfo *type = FindClassIn2("", "TheBazaar", name);
    Object *object = UnityStaticFieldObject(type, "Instance") ?: UnityStaticGetter(type, "get_Instance");
    return UnityIsKind(object, type) ? object : NULL;
}

static BOOL Flag(Object *object, const char *getter) {
    return UnityUnboxBool(Get(object, getter));
}

static HPCombatant Side(Object *value) {
    NSString *name = UnityEnumName(value);
    if ([name isEqual:@"Player"]) return HPPlayer;
    if ([name isEqual:@"Opponent"]) return HPOpponent;
    return HPUnknown;
}

static void Result(Object *sim) {
    dragID = nil;
    Object *draw = UnityFieldObject(sim, "IsDraw");
    HPResult(&policy, Side(UnityFieldObject(sim, "Winner")), Side(UnityFieldObject(sim, "Loser")),
             !UnityIsClass(draw, "Boolean") || UnityUnboxBool(draw));
}

static BOOL simSubscribed;
static void ObserveMessage(BPPRunMessage kind, Object *message) {
    if (!NSThread.isMainThread || !Live()) return;
    if (kind == BPPInitialized) Interrupt(NO);
    if (kind == BPPCombatSim && !simSubscribed)
        Result(UnityFieldObject(message, "Data") ?: UnityFieldObject(message, "<Data>k__BackingField"));
}

typedef enum {
    Drag, Drop, Pedestal, Trade, Reroll, Select, ExitState, Storage, Upgrade,
    Level, Reject, Simulation, Died, EndCombat, Interrupted, Scheme
} Interaction;

static HPCue DragCue(Interaction event, Object *controller) {
    Object *card = Get(controller, "get_CardData");
    NSString *identifier = BPPHistoryInstance(Get(card, "get_InstanceId"));
    NSString *origin = dragID;
    dragID = nil;
    hover = 0;
    if (event == Pedestal) return [origin isEqual:identifier] ? HPDrop : HPNone;
    Object *owner = Get(card, "get_Owner");
    Object *player = Get(UnityStaticProperty(FindClass("TheBazaar", "Data"), "Run"), "get_Player");
    NSString *area = UnityEnumName(Get(card, "get_Section"));
    NSString *slot = UnityEnumName(Get(card, "get_LeftSocketId"));
    BOOL valid = owner && owner == player && identifier.length && area.length && slot.length;
    if (event == Drag) {
        if (valid) {
            dragID = identifier;
            section = area;
            socket = slot;
        }
        BPPHapticsPlay(HPDrop, true);
        return HPTick;
    }
    if (!valid || ![origin isEqual:identifier]) return HPNone;
    return [area isEqual:section] && [slot isEqual:socket] ? HPTick : HPDrop;
}

static void ReadScheme(void) {
    Object *input = UnityService("TheBazaar.Inputs", "InputManager");
    NSString *name = UnityEnumName(Get(input, "get_Scheme"));
    if (name) gamepad = [name isEqual:@"SteamDeck"] || [name isEqual:@"Gamepad"];
}

static void Receive(Interaction event, uintptr_t arg) {
    if (!NSThread.isMainThread) return;
    @try {
        if (event == Scheme) { ReadScheme(); return; }
        if (event == Interrupted) { Interrupt(YES); return; }
        if (!Live()) return;
        HPCue cue = HPNone;
        switch (event) {
            case Drag: case Drop: case Pedestal: cue = DragCue(event, (Object *)arg); break;
            case Trade: dragID = nil; cue = HPAcquire; break;
            case Reroll: cue = HPHeavy; break;
            case Select: cue = HPImpact; break;
            case ExitState: cue = HPConfirm; break;
            case Reject: cue = HPReject; break;
            case Storage: if (!combat && !changing) cue = HPDrop; break;
            case Upgrade: if (!combat) cue = HPUpgrade; break;
            case Level:
                if ((bool)arg || (!combat && !changing)) Emit(HPLevelVisual(&policy, (bool)arg, Now()));
                return;
            case Simulation: Result((Object *)arg); return;
            case Died:
                if (combat && arg) HPDeath(&policy, Side(Get((Object *)arg, "get_CombatantId")));
                return;
            case EndCombat: HPEndCombat(&policy); return;
            default: return;
        }
        if (cue) Emit(HPInteraction(&policy, cue, Now(), true));
    } @catch (NSException *error) { BPPDebugLog(@"haptics", @"listener=failed"); }
}

// Match the arm64 Invoke signatures verified by UnityCreateInvokeDelegate.
#define ZERO(name, event) static void name(void *target, const MethodInfo *m) { Receive(event, 0); }
#define ONE(name, event) static void name(void *target, uintptr_t x, const MethodInfo *m) { Receive(event, x); }
ZERO(OnSelect, Select)
ZERO(OnExit, ExitState)
ZERO(OnReject, Reject)
ZERO(OnEnd, EndCombat)
ZERO(OnInterrupt, Interrupted)
ONE(OnDrag, Drag)
ONE(OnDrop, Drop)
ONE(OnPedestal, Pedestal)
ONE(OnTrade, Trade)
ONE(OnReroll, Reroll)
ONE(OnStorage, Storage)
ONE(OnUpgrade, Upgrade)
ONE(OnLevel, Level)
ONE(OnRejectCard, Reject)
ONE(OnSimulation, Simulation)
ONE(OnDeath, Died)
ONE(OnSpectate, Interrupted)
ONE(OnScheme, Scheme)

typedef struct {
    const char *name;
    void *callback;
    const char *argument;
    GCHandle handle;
} Listener;

static Listener bindings[] = {
    {"CardStartedMoving", OnDrag, "CardController", 0},
    {"ItemDropped", OnDrop, "ItemController", 0},
    {"ItemDroppedOnPedestal", OnPedestal, "ItemController", 0},
    {"add_ItemPurchased", OnTrade, "Card", 0},
    {"CardSoldLocal", OnTrade, "ItemCard", 0},
    {"RerollButtonPressed", OnReroll, "GameObject", 0},
    {"add_SkillSelected", OnSelect, NULL, 0}, {"add_EncounterEntered", OnSelect, NULL, 0},
    {"add_EncounterStepSelected", OnSelect, NULL, 0}, {"add_StateExited", OnExit, NULL, 0},
    {"CardSelected", OnSelect, NULL, 0}, {"StorageToggled", OnStorage, "Boolean", 0},
    {"ItemUpgradedThroughPedestal", OnUpgrade, "ItemController", 0},
    {"CardUpgradedSimEvent", OnUpgrade, "GameSimEventCardUpgraded", 0},
    {"CardFusedSimEvent", OnUpgrade, "GameSimEventCardFused", 0},
    {"ItemEnchantedThroughPedestal", OnUpgrade, "CardController", 0},
    {"LevelUpVisuals", OnLevel, "Boolean", 0},
    {"CantAffordCard", OnRejectCard, "Card", 0}, {"NotEnoughSpace", OnRejectCard, "Card", 0},
    {"UnsellableItemSaleAttempt", OnRejectCard, "Card", 0},
    {"PedestalRequirementNotMet", OnReject, NULL, 0},
    {"CombatSimReceived", OnSimulation, "CombatSim", 0},
    {"CombatantDied", OnDeath, "CombatSimEventCombatantDied", 0},
    {"CombatEnded", OnEnd, NULL, 0}, {"ReplayStarted", OnInterrupt, NULL, 0}, {"RecapStarted", OnInterrupt, NULL, 0},
    {"RunEnded", OnInterrupt, NULL, 0}, {"RunInterrupted", OnInterrupt, NULL, 0},
    {"TournamentSpectateStarted", OnSpectate, "TournamentSpectateSessionDto", 0},
    {"InputSchemeChanged", OnScheme, "InputScheme", 0}
};

static ClassInfo *Parameter(const MethodInfo *method, unsigned index) {
    const Type *type = method && unity.method_get_param_count(method) > index ?
        unity.method_get_param(method, index) : NULL;
    return type ? unity.class_from_type(type) : NULL;
}

static void Subscribe(Listener *item) {
    BOOL app = !strncmp(item->name, "add_", 4);
    ClassInfo *type = FindClass("TheBazaar", app ? "AppState" : "Events");
    if (!type || !unity.class_is_inited(type)) return;
    Object *target = app ? NULL : UnityStaticFieldObject(type, item->name);
    const MethodInfo *add = app ? Method(type, item->name, 1) :
        target ? Method(unity.object_get_class(target), "AddListener", 2) : NULL;
    if (!add || !!(unity.method_get_flags(add, NULL) & 0x10) != app) return;
    ClassInfo *context = app ? NULL : Parameter(add, 1);
    if (!app && (!context || unity.class_is_valuetype(context))) return;
    ClassInfo *delegate = Parameter(add, 0);
    ClassInfo *base = FindClass("System", "Delegate");
    if (!base || !delegate || !unity.class_is_assignable_from(base, delegate)) return;
    if (item->argument) {
        ClassInfo *arg = Parameter(Method(delegate, "Invoke", 1), 0);
        BOOL scalar = item->callback == OnLevel || item->callback == OnStorage || item->callback == OnScheme;
        if (!arg || strcmp(unity.class_get_name(arg) ?: "", item->argument) ||
            unity.class_is_valuetype(arg) != scalar) return;
    }
    static const uint32_t abi[][5] = {
        {0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040},
        {0xf9400c03, 0xf9402008, 0xf9401402, 0xaa0803e0, 0xd61f0060}
    };
    int arity = item->argument != NULL;
    Object *action = UnityCreateInvokeDelegate(delegate, arity, abi[arity], item->callback);
    if (!action) return;
    GCHandle handle = unity.gchandle_new(action, false);
    if (!handle) return;
    BOOL ok = NO;
    Call(add, target, (void *[]){action, NULL}, &ok);
    if (!ok) { unity.gchandle_free(handle); return; }
    item->handle = handle;
    listeners++;
    if (item->callback == OnSimulation) simSubscribed = YES;
}

enum { Button, Toggle, Card, Quick, HookCount };
typedef void (*NoArg)(Object *, const MethodInfo *);
typedef void (*SetState)(Object *, int32_t, const MethodInfo *);
static void *original[HookCount];
static BOOL inside;

static BOOL Eligible(Object *view) {
    return Flag(view, "IsActive") && Flag(view, "IsInteractable");
}

static void QuickChanged(BOOL before, BOOL after) {
    armed = after;
    if (!before && after) BPPHapticsTap(HPTick);
    if (before && !after) HPQuickEnded(&policy, Now());
}

static void Hook(unsigned index, Object *view, int32_t state, const MethodInfo *method) {
    void *fn = __atomic_load_n(&original[index], __ATOMIC_ACQUIRE);
    BOOL observe = NSThread.isMainThread && view && !inside && Live();
    BOOL valid = NO, before = NO;
    uint64_t sequence = 0;
    if (observe) {
        inside = YES;
        @try {
            sequence = policy.sequence;
            if (index <= Toggle) valid = Eligible(view);
            else {
                Object *flag = Get(view, index == Card ? "get_IsCursorOverCard" : "get_IsArmed");
                valid = UnityIsClass(flag, "Boolean");
                before = UnityUnboxBool(flag);
            }
        } @catch (NSException *error) { valid = NO; }
    }
    @try {
        if (index == Quick) ((SetState)fn)(view, state, method);
        else ((NoArg)fn)(view, method);
    } @finally {
        if (observe) inside = NO;
    }
    if (!valid || sequence != policy.sequence || !Live()) return;
    inside = YES;
    @try {
        if (index <= Toggle) BPPHapticsTap(HPConfirm);
        else if (index == Quick) {
            Object *flag = Get(view, "get_IsArmed");
            if (UnityIsClass(flag, "Boolean")) QuickChanged(before, UnityUnboxBool(flag));
        } else if (!before && Flag(view, "get_IsCardVisible") && Flag(view, "get_IsCursorOverCard")) {
            Emit(HPFocus(&policy, Now()));
        }
    } @catch (NSException *error) { BPPDebugLog(@"haptics", @"ui=failed"); }
    @finally { inside = NO; }
}

static void Press(Object *v, const MethodInfo *m) { Hook(Button, v, 0, m); }
static void InternalToggle(Object *v, const MethodInfo *m) { Hook(Toggle, v, 0, m); }
static void Focus(Object *v, const MethodInfo *m) { Hook(Card, v, 0, m); }
static void QuickState(Object *v, int32_t s, const MethodInfo *m) { Hook(Quick, v, s, m); }

static void InstallUI(void) {
    static const struct { const char *space, *type, *name; void *fn; } targets[] = {
        {"UnityEngine.UI", "Button", "Press", Press},
        {"UnityEngine.UI", "Toggle", "InternalToggle", InternalToggle},
        {"", "CardController", "Select", Focus},
        {"TheBazaar", "QuickConfirmDragPresenter", "SetState", QuickState}
    };
    for (unsigned i = 0; i < HookCount; i++) {
        if (hooks & (1u << i)) continue;
        ClassInfo *type = FindClass(targets[i].space, targets[i].type);
        if (!type || !unity.class_is_inited(type)) continue;
        const MethodInfo *method = Method(type, targets[i].name, i == Quick);
        if (!method || unity.method_get_class(method) != type) continue;
        if (i == Quick) {
            ClassInfo *param = Parameter(method, 0);
            uint32_t align = 0;
            if (!param || strcmp(unity.class_get_name(param) ?: "", "ConfirmDragState") ||
                unity.class_get_parent(param) != FindClass("System", "Enum") ||
                unity.class_value_size(param, &align) != 4) continue;
        }
        if (BPPInstallPrivateVoidHook(method, targets[i].fn, &original[i])) hooks |= 1u << i;
    }
}

// Direct AOT calls bypass MethodInfo. Sample transitions on the shared render callback.
// Keep only identity tokens between frames, never dereference a stale Unity pointer.
static void ObserveUI(GameFrameSnapshot *frame, Object *board) {
    Object *quick = Get(board, "get_QuickConfirmDragPresenter");
    Object *flag = Get(quick, "get_IsArmed");
    uintptr_t card = frame.primaryVisible ? (uintptr_t)frame.primaryCurrentCard : 0;
    if (!touched) {
        // Seed defaults silently so the first touch cannot replay a loading transition.
        armed = UnityIsClass(flag, "Boolean") && UnityUnboxBool(flag);
        focused = card;
        return;
    }
    if (UnityIsClass(flag, "Boolean")) QuickChanged(armed, UnityUnboxBool(flag));
    else armed = NO;
    Object *drag = UnityStaticProperty(FindClass("", "CardController"), "DraggedCard");
    uintptr_t slot = (uintptr_t)Get(drag, "get_CardSocketController");
    if (slot && hover && hover != slot) BPPHapticsTap(HPSlot);
    hover = slot;
    if (card && card != focused && !drag && !combat) Emit(HPFocus(&policy, Now()));
    focused = card;

    Object *system = UnityStaticGetter(FindClass("UnityEngine.EventSystems", "EventSystem"), "get_current");
    Object *go = Get(system, "get_currentSelectedGameObject");
    ClassInfo *selectable = FindClass("UnityEngine.UI","Selectable");
    ClassInfo *sys = FindClass("System", "Type");
    const MethodInfo *get = go && selectable && sys ?
        Overload(unity.object_get_class(go), "GetComponent", 1, 0, sys) : NULL;
    const Type *type = get ? unity.class_get_type(selectable) : NULL;
    Object *control = type ? Call(get, go, (void *[]){unity.type_get_object(type)}, NULL) : NULL;
    BOOL down = Flag(control, "get_isPointerDown");
    if (down && !pressed) pressSequence = policy.sequence;
    if (!down && pressed && pressed == (uintptr_t)control && pressSequence == policy.sequence &&
        Flag(control, "get_isPointerInside") && Eligible(control) &&
        (UnityIsKind(control, FindClass("UnityEngine.UI","Button")) ||
         UnityIsKind(control, FindClass("UnityEngine.UI","Toggle")))) BPPHapticsTap(HPConfirm);
    pressed = down ? (uintptr_t)control : 0;
}

void BPPHapticsTick(GameFrameSnapshot *frame) {
    if (!enabled || !active || !frame || !NSThread.isMainThread) return;
    @try {
        static double retry;
        if (frame.now >= retry) {
            retry = frame.now + 2;
            BPPSubscribeRunMessages(ObserveMessage);
            BPPInstallRunMessageHooks();
            for (size_t i = 0; i < sizeof(bindings)/sizeof(*bindings); i++)
                if (!bindings[i].handle) Subscribe(&bindings[i]);
            InstallUI();
            ReadScheme();
        }
        combat = frame.combat;
        changing = frame.changing;
        Object *board = Singleton("BoardManager");
        BOOL muted = frame.isReplay || NativeReplayPlaybackActive() || gamepad ||
            UnityIsKind(frame.appState, FindClass("TheBazaar", "StartTournamentSpectateAppState")) ||
            Flag(UnityService("Networking", "TournamentSpectatorService"), "get_IsSpectating") ||
            UnityUnboxBool(UnityStaticGetter(FindClass("TheBazaar", "AppState"), "get_IsSyncingRun")) ||
            UnityUnboxBool(UnityStaticGetter(FindClass("", "BoardManager"), "IsObservedBoardSyncActive")) ||
            Flag(board, "get_IsRecapViewOpen");
        if (muted != policy.muted) Interrupt(muted);
        if (confirmEnable) {
            confirmEnable = NO;
            if (!muted) Emit(HPInteraction(&policy, HPImpact, Now(), true));
        }
        if (muted) return;
        ObserveUI(frame, board);
        if (!touched) return;
        BOOL waiting = policy.banner || policy.deaths;
        BOOL animating = waiting && Flag(Singleton("EndBattleDialog"), "get_IsBannerAnimating");
        BOOL paused = waiting && Flag(Singleton("GameServiceManager"), "get_GamePaused");
        HPCue cue = HPFlush(&policy, Now(), animating, paused);
        if (cue && policy.banner) BPPHapticsPlay(policy.banner, true);
        Emit(cue);
    } @catch (NSException *error) {
        Interrupt(YES);
        BPPDebugLog(@"haptics", @"frame=failed");
    }
}
