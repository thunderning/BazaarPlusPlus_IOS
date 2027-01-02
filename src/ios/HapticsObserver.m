#import "HapticsObserver.h"
#import "HistoryValues.h"
#import "NativeReplay.h"
#import "QoL.h"
#import "RunMessageHooks.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>

static HapticsPolicy policy = {.muted = true};
static BOOL enabled, active, touched, combat, changing, gamepad, armed, confirmEnable;
static NSString *dragID, *section, *socket;
static uintptr_t hover, focused, pressed;
static uint64_t pressSequence;
static unsigned hooks, listeners;
static HPFrame beats;
static uint64_t sampleUntil, prewarmAfter;
static BOOL dragging, lost, syncing;
static uintptr_t lastState;

static void CancelBeats(void) {
    for (unsigned i = 0; i < beats.count; i++)
        if (beats.queue[i].guard) unity.gchandle_free(beats.queue[i].guard);
    beats = (HPFrame){0};
}

unsigned BPPHapticsHookMask(void) { return hooks; }
unsigned BPPHapticsListenerCount(void) { return listeners; }

static uint64_t Now(void) { return (uint64_t)(CACurrentMediaTime() * 1000); }

static void Interrupt(BOOL muted) {
    if (muted) BPPHapticsCancelPlaying();
    CancelBeats();
    dragging = NO;
    HPInterrupt(&policy, muted);
    dragID = section = socket = nil;
    hover = focused = pressed = 0;
    armed = NO;
}

void BPPHapticsSilence(void) {
    if (!policy.muted || beats.count) Interrupt(YES);
    else BPPHapticsCancelPlaying();
    policy.nextMuteProbe = 0; // Recheck immediately after the replay/transition guard clears.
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
    if (active && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        touched = YES;
        uint64_t now = Now();
        sampleUntil = now + 450;
        if (enabled && !policy.muted && !NativeReplayPlaybackActive() && now >= prewarmAfter) {
            prewarmAfter = now + 350;
            BPPHapticsPlay(HPConfirm, true);
        }
    }
}

static BOOL Live(void) {
    return active && enabled && touched && !gamepad && !lost && !syncing && !policy.muted && !NativeReplayPlaybackActive() &&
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

static int32_t GameFrame(void) {
    int32_t frame;
    return UnityUnboxInt32(UnityStaticGetter(FindClass("UnityEngine", "Time"), "get_frameCount"), &frame)
        ? frame : (int32_t)Now();
}

static uint64_t CardKey(Object *card) {
    NSString *key = BPPHistoryInstance(Get(card, "get_InstanceId"));
    return key.length ? key.hash : 0;
}

static void Queue(HPCue cue, double ms, float scale, float bias, uint64_t card, Object *guard) {
    if (!Live() || changing) return;
    HPBeat b = {.cue=cue, .remaining=ms, .scale=scale, .bias=bias, .card=card,
                .frame=GameFrame(), .guard=guard ? unity.gchandle_new(guard, false) : 0};
    if (guard && !b.guard) return;
    if (cue == HPDrop && guard) b.action = ms == 400 ? HPCarpet : HPStash;
    if (!HPEnqueue(&beats, b)) {
        if (b.guard) unity.gchandle_free(b.guard);
        return;
    }
    ++policy.sequence;
    if (ms > 0) BPPHapticsBeat(b, true);
}

static void Beat(HPCue cue) { Queue(cue, 0, 1, 0, 0, NULL); }

static int CardSize(Object *card) {
    int32_t size = 2;
    UnityReadInt32(Get(card, "get_Size"), &size);
    return size;
}

static Object *Player(void) {
    return Get(UnityStaticProperty(FindClass("TheBazaar", "Data"), "Run"), "get_Player");
}

static void Result(Object *sim) {
    CancelBeats();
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
    Level, Reject, Simulation, Died, EndCombat, Interrupted, Scheme,
    Stopped, Cancelled, Fusion, Enchantment, Effect, Health, Countdown, Storm, Landed
} Interaction;

static void Rhythm(int kind, Object *event) {
    if (!combat || policy.deaths || beats.finished || !event) return;
    if (kind == Countdown) { Beat(HPCountdown); return; }
    if (kind == Storm) { Beat(HPStorm); return; }
    if (kind == Effect) {
        Object *source = Get(Get(event, "get_Data"), "get_SourceCard");
        Object *player = Player();
        if (!player || !UnityIsKind(source, FindClass("BazaarGameClient.Domain.Models.Cards","ItemCard")) ||
            Get(source, "get_Owner") != player) return;
        float speed = 1;
        UnityUnboxFloat(UnityStaticGetter(FindClass("TheBazaar", "CombatSimHandler"), "get_SpeedMultiplier"), &speed);
        int size = CardSize(source);
        Queue(speed > 1.5f ? HPFastTrigger : HPTrigger, 0, size >= 3 ? .56f : size == 2 ? .48f : .40f,
              .16f, 0, NULL);
        return;
    }
    Object *update = Get(event, "get_Update");
    NSNumber *amount = UnityBoxedInt(UnityFieldObject(update, "Amount"));
    if (!amount.longLongValue) return;
    NSString *type = UnityEnumName(UnityFieldObject(update, "DamageType"));
    if ([type isEqual:@"Sandstorm"]) Queue(HPStormTick,0,.54f,0,0,NULL);
    else if ([type isEqual:@"Damage"] && UnityUnboxBool(UnityFieldObject(update, "IsCrit"))) {
        BOOL dealt = Side(Get(event, "get_CombatantId")) == HPOpponent;
        Queue(HPCritical,0,dealt ? .86f : .76f,dealt ? .26f : .12f,0,NULL);
    }
}

static HPCue DragCue(Interaction event, Object *controller) {
    Object *card = Get(controller, "get_CardData");
    NSString *identifier = BPPHistoryInstance(Get(card, "get_InstanceId"));
    NSString *origin = dragID;
    dragID = nil;
    hover = 0;
    dragging = event == Drag;
    if (identifier.length) HPSuppressCard(&beats, identifier.hash, Now() + 650);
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
        if (event == Scheme) { ReadScheme(); if (gamepad) Interrupt(YES); return; }
        if (event == Interrupted) { Interrupt(YES); return; }
        if (!Live()) return;
        HPCue cue = HPNone;
        switch (event) {
            case Drag: case Drop: case Pedestal: cue = DragCue(event, (Object *)arg); break;
            case Trade:
                HPSuppressCard(&beats, CardKey((Object *)arg) ?: dragID.hash, Now()+650);
                dragID = nil;
                dragging = NO;
                hover = 0;
                cue = HPAcquire;
                break;
            case Stopped: dragging = NO; hover = 0; return;
            case Cancelled: Interrupt(NO); return;
            case Effect: case Health: case Countdown: case Storm: Rhythm(event, (Object *)arg); return;
            case Fusion: case Enchantment: if (!combat) Beat(HPFusion); return;
            case Landed:
                if (!combat && !dragging && arg) {
                    NSString *key = BPPHistoryInstance(Get((Object *)arg, "get_InstanceId"));
                    if (key.length) Queue(HPLand, 0, .80f, 0, key.hash, NULL);
                }
                return;
            case Reroll: cue = HPHeavy; break;
            case Select: cue = HPImpact; break;
            case ExitState: cue = HPConfirm; break;
            case Reject:
                HPSuppressCard(&beats, dragID.hash, Now()+650);
                dragID = nil;
                dragging = NO;
                hover = 0;
                cue = HPReject;
                break;
            case Storage: if (!combat) Beat(arg ? HPOpen : HPClose); return;
            case Upgrade: if (!combat) Beat(HPFusion); return;
            case Level:
                if (arg) policy.levelActive = false;
                else if (!combat && !changing && !policy.levelActive) {
                    policy.levelActive = true;
                    Queue(HPLevelBurst,1417,1,0,0,NULL);
                }
                return;
            case Simulation: Result((Object *)arg); return;
            case Died:
                if (combat && arg) HPDeath(&policy, Side(Get((Object *)arg, "get_CombatantId")));
                return;
            case EndCombat:
                // CombatEnded and the lethal event may arrive before the same render.
                if (!policy.deaths) HPEndCombat(&policy);
                CancelBeats();
                beats.finished = true;
                return;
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
ONE(OnStopped, Stopped)
ONE(OnCancelled, Cancelled)
ONE(OnEffect, Effect)
ONE(OnHealth, Health)
ONE(OnCountdown, Countdown)
ONE(OnStorm, Storm)
ONE(OnFusion, Fusion)
ONE(OnEnchant, Enchantment)
ONE(OnDealt, Landed)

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
    {"CardStoppedMoving", OnStopped, "CardController", 0},
    {"ItemMoveCancelled", OnCancelled, "ItemController", 0},
    {"CardDealtSimEvent", OnDealt, "GameSimEventCardDealt", 0},
    {"CardEnchantedSimEvent", OnEnchant, "GameSimEventCardEnchanted", 0},
    {"EffectTriggered", OnEffect, "EffectTriggeredEvent", 0},
    {"PlayerHealthChanged", OnHealth, "PlayerHealthChangedEvent", 0},
    {"SandstormCountdownStarted", OnCountdown, "CombatSimEventSandstormCountdownStarted", 0},
    {"SandstormStarted", OnStorm, "CombatSimEventSandstormStarted", 0},
    {"CardFusedSimEvent", OnFusion, "GameSimEventCardFused", 0},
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

// Guarded MethodInfo dispatch. Do not infer argument ABI from arity alone.
typedef struct { float x,y,z; } HPVector;
enum { PortraitFX, RewardFX, DealFX, RevealFX, CardFX, UpgradeFX, EnchantFX, EncounterFX,
       SkillFX, CarpetFX, StashFX, HitFX, LevelFX, SkillUpdateFX, FXCount };
static void *fx[FXCount];

static void Land(Object *controller, HPCue cue, unsigned index) {
    Object *card = Get(controller, "get_CardData");
    if (!card || dragging || [dragID isEqual:BPPHistoryInstance(Get(card, "get_InstanceId"))]) return;
    int32_t tier = 0;
    UnityReadInt32(Get(card, "get_Tier"), &tier);
    int size = CardSize(card);
    Queue(cue, cue == HPReveal ? 120 + index * 140 : 0,
          size >= 3 ? 1 : size == 2 ? .88f : .76f, fminf(.18f, tier*.04f), CardKey(card), NULL);
}

static void Animate(unsigned kind, Object *view, Object *arg) {
    if (!NSThread.isMainThread || !Live() || changing || !view || (kind == HitFX) != combat) return;
    @try {
        if (kind == PortraitFX) Queue(HPPortrait,0,.82f,-.04f,0,NULL);
        else if (kind == RewardFX) Queue(HPReward,0,.86f,.10f,0,NULL);
        else if (kind == DealFX) {
            if (UnityIsKind(arg, FindClass("", "ItemController")) &&
                [UnityEnumName(UnityFieldObject(arg, "boardSection")) isEqual:@"Opponent"]) Land(arg,HPDeal,0);
        } else if (kind == RevealFX) {
            unsigned j = 0;
            for (NSValue *v in UnityObjectsInList(arg, FindClass("", "CardController"))) {
                if (UnityIsKind(v.pointerValue, FindClass("", "SkillController"))) Land(v.pointerValue, HPReveal, j++);
                if (j == 6) break;
            }
        } else if (kind == CardFX) {
            NSString *name = UnityManagedString(arg);
            if ([name isEqual:@"Fusion"]) Beat(HPFusion);
            else if ([name isEqual:@"CardToStashFlash"] || [name isEqual:@"ToStashFlash"]) Beat(HPFlash);
            else if ([name isEqual:@"EnchantDustFall"]) Beat(HPSlam);
            else if ([name isEqual:@"Impact"]) {
                ClassInfo *card = FindClass("", "CardController");
                const MethodInfo *get = Overload(FindClass("UnityEngine","Component"), "GetComponent", 1, 0,
                                                  FindClass("System", "Type"));
                if (!card || !get) return;
                Object *control = Call(get,view,(void *[]){unity.type_get_object(unity.class_get_type(card))},NULL);
                if ([UnityEnumName(Get(control, "CardAction")) isEqual:@"ToFuse"]) Beat(HPSlam);
                else Land(control, HPLand, 0);
            }
        } else if (kind == UpgradeFX || (kind == EnchantFX &&
                   [UnityEnumName(Get(view, "CardAction")) isEqual:@"ToEnchant"])) Beat(HPFusion);
        else if (kind == EncounterFX) {
            for (NSValue *v in UnityComponentsInChildren(view, FindClass("UnityEngine.Playables","PlayableDirector"))) {
                Object *director = v.pointerValue;
                if (![UnityEnumName(Get(director,"get_state")) isEqual:@"Playing"]) continue;
                NSString *asset = UnityManagedString(Get(Get(director,"get_playableAsset"),"get_name"));
                if ([asset localizedCaseInsensitiveContainsString:@"SplineTrack"])
                    Queue(HPSlam,667,1,0,0,director);
                else if ([asset localizedCaseInsensitiveContainsString:@"MagicMirror"])
                    Queue(HPSlam,1295,1,0,0,director);
                break;
            }
        } else if (kind == SkillFX || kind == CarpetFX || kind == StashFX) {
            Object *card = Get(arg,"get_CardData"), *player = Player();
            if (!card || !player || Get(card,"get_Owner") != player) return;
            if (kind == SkillFX) Queue(HPSkill,883,1,0,0,arg);
            else Queue(HPDrop,kind == CarpetFX ? 400 : 585,1,0,0,arg);
        } else if (kind == LevelFX) Queue(HPLevelBurst,1417,1,0,0,view);
        else if (kind == SkillUpdateFX &&
                 [UnityEnumName(Get(view,"get_SelectedPresentationType")) isEqual:@"Player"] &&
                 !Flag(Singleton("BoardManager"),"get_IsPlayingUpgradeOrFuseAnimation")) Beat(HPFusion);
        else if (kind == HitFX) {
            Object *projectile = UnityFieldObject(arg,"projectile");
            float travel = 0, before = 0, after = 0;
            if (!UnityUnboxFloat(Get(projectile,"get_TravelTime"), &travel) || !isfinite(travel)) return;
            Object *data = Get(arg,"get_data");
            float loss = .35f;
            if (UnityFieldFloat(data,"HealthBefore",&before) && before > 0 &&
                UnityFieldFloat(data,"HealthAfter",&after)) {
                if (after <= 0) return; // lethal impacts belong to CombatantDied
                loss = fminf(1, fmaxf(.15f,(before-after)/before));
            }
            Queue(HPHit,fmin(2000,fmax(0,travel*1000)),fminf(.98f,.68f+(loss-.15f)*.36f),
                  .06f-(loss-.15f)*.12f,0,NULL);
        }
    } @catch (NSException *error) { BPPDebugLog(@"haptics", @"animation=failed"); }
}

#define ORIGINAL(k, ret, ...) ((ret (*)(Object *, __VA_ARGS__))__atomic_load_n(&fx[k], __ATOMIC_ACQUIRE))
#define END_ARG const MethodInfo *
static void Portrait(Object *v, HPVector x, END_ARG m) {
    ORIGINAL(PortraitFX,void,HPVector,END_ARG)(v,x,m); Animate(PortraitFX,v,NULL);
}
static void Reward(Object *v, Object *x, END_ARG m) {
    ORIGINAL(RewardFX,void,Object *,END_ARG)(v,x,m); Animate(RewardFX,v,x);
}
static Object *Deal(Object *v, Object *x, int32_t y, END_ARG m) {
    Animate(DealFX,v,x); return ORIGINAL(DealFX,Object *,Object *,int32_t,END_ARG)(v,x,y,m);
}
static Object *Reveal(Object *v, Object *x, bool y, bool z, END_ARG m) {
    Object *task = ORIGINAL(RevealFX,Object *,Object *,bool,bool,END_ARG)(v,x,y,z,m);
    Animate(RevealFX,v,x); return task;
}
static void Vfx(Object *v, Object *x, END_ARG m) {
    Animate(CardFX,v,x); ORIGINAL(CardFX,void,Object *,END_ARG)(v,x,m);
}
static void Upgraded(Object *v, END_ARG m) {
    ORIGINAL(UpgradeFX,void,END_ARG)(v,m); Animate(UpgradeFX,v,NULL);
}
static void Enchanted(Object *v, END_ARG m) {
    Animate(EnchantFX,v,NULL); ORIGINAL(EnchantFX,void,END_ARG)(v,m);
}
static Object *Encounter(Object *v, END_ARG m) {
    Object *task = ORIGINAL(EncounterFX,Object *,END_ARG)(v,m); Animate(EncounterFX,v,NULL); return task;
}
static Object *SkillFly(Object *v, Object *x, HPVector y, HPVector z, END_ARG m) {
    Object *task = ORIGINAL(SkillFX,Object *,Object *,HPVector,HPVector,END_ARG)(v,x,y,z,m);
    Animate(SkillFX,v,x); return task;
}
static Object *Carpet(Object *v, Object *x, HPVector y, END_ARG m) {
    Object *task = ORIGINAL(CarpetFX,Object *,Object *,HPVector,END_ARG)(v,x,y,m);
    Animate(CarpetFX,v,x); return task;
}
static Object *Stash(Object *v, Object *x, END_ARG m) {
    Object *task = ORIGINAL(StashFX,Object *,Object *,END_ARG)(v,x,m); Animate(StashFX,v,x); return task;
}
static void Hit(Object *v, Object *x, Object *y, END_ARG m) {
    Animate(HitFX,v,x); ORIGINAL(HitFX,void,Object *,Object *,END_ARG)(v,x,y,m);
}
static void LevelStart(Object *v, END_ARG m) {
    ORIGINAL(LevelFX,void,END_ARG)(v,m); Animate(LevelFX,v,NULL);
}
static void SkillUpdate(Object *v, int32_t x, END_ARG m) {
    ORIGINAL(SkillUpdateFX,void,int32_t,END_ARG)(v,x,m); Animate(SkillUpdateFX,v,NULL);
}
#undef END_ARG
#undef ORIGINAL

static BOOL MatchesArgument(const MethodInfo *method, unsigned j, const char *expected) {
    ClassInfo *param = Parameter(method,j);
    if (!param || strcmp(unity.class_get_name(param) ?: "", expected)) return NO;
    Object *reflected = unity.type_get_object(unity.method_get_param(method,j));
    Object *byRef = Get(reflected,"get_IsByRef");
    if (!UnityIsClass(byRef,"Boolean") || UnityUnboxBool(byRef)) return NO;
    if (!strcmp(expected,"Boolean")) return param == FindClass("System","Boolean");
    if (!strcmp(expected,"Vector3")) {
        uint32_t align = 0;
        return param == FindClass("UnityEngine","Vector3") && unity.class_is_valuetype(param) &&
            unity.class_value_size(param,&align) == (int32_t)sizeof(HPVector);
    }
    if (!strcmp(expected,"ActionType") || !strcmp(expected,"ETier")) {
        uint32_t align = 0;
        return unity.class_get_parent(param) == FindClass("System","Enum") && unity.class_value_size(param,&align) == 4;
    }
    return !unity.class_is_valuetype(param);
}

static void InstallAnimations(void) {
#define ANIM "TheBazaar.Game.Cards.Animation"
    static const struct {
        const char *ns, *owner, *method;
        void *hook;
        unsigned flags;
        bool task;
        unsigned count;
        const char *params[3];
    } specs[FXCount] = {
        {"TheBazaar","SoundPortraitHandler","SoundPortraitAppear",Portrait,0x83,false,1,{"Vector3"}},
        {"TheBazaar","SoundRewardHandler","PlayRewardAppear",Reward,0x83,false,1,{"GameObject"}},
        {"TheBazaar","BaseCardBoardAnimationController","PlayCardDealVFX",Deal,0xc4,true,2,{"CardController","ActionType"}},
        {ANIM,"BaseCardRevealAnimationDriver","Play",Reveal,0x86,true,3,{"List`1","Boolean","Boolean"}},
        {"TheBazaar.Game.Cards","CardVFXController","PlayCardVFX",Vfx,0x86,false,1,{"String"}},
        {"TheBazaar.Game.Cards","CardVFXController","PlayCardUpgradeVFX",Upgraded,0x86,false,0,{0}},
        {"","ItemController","OnEnchanted",Enchanted,0x86,false,0,{0}},
        {"TheBazaar","EncounterCardClickPresentation","PlayClickPresentation",Encounter,0x86,true,0,{0}},
        {"TheBazaar","SkillPurchaseAnimationDriver","Play",SkillFly,0x86,true,3,{"CardController","Vector3","Vector3"}},
        {ANIM,"CardPlayerCarpetAnimationDriver","Play",Carpet,0x86,true,2,{"ItemController","Vector3"}},
        {ANIM,"CardStashAnimationDriver","Play",Stash,0x86,true,1,{"ItemController"}},
        {"TheBazaar","HitStunAVFXMod","StartHitStunFX",Hit,0x81,false,2,{"AbilityVFX","ModEntry"}},
        {"TheBazaar","LevelUpVisualController","StartLevelUp",LevelStart,0x81,false,0,{0}},
        {"TheBazaar","SkillPresentationManager","PlayUpdateImpact",SkillUpdate,0x86,false,1,{"ETier"}}
    };
#undef ANIM
    static unsigned skipped;
    if (strcmp(BPPRunMessageHooksHealthStatus(), "ok")) return;
    for (unsigned k = 0; k < FXCount; k++) {
        if (fx[k] || (skipped & (1u << k))) continue;
        ClassInfo *owner = FindClass(specs[k].ns,specs[k].owner);
        if (!owner || !unity.class_is_inited(owner)) continue;
        const MethodInfo *m = Method(owner,specs[k].method,specs[k].count);
        // 13334 lacks PlayCardDealVFX/2. Never substitute WaitForCardDealVFX.
        if (!m || unity.method_get_class(m) != owner || unity.method_get_flags(m,NULL) != specs[k].flags) {
            skipped |= 1u << k;
            continue;
        }
        const Type *ret = unity.method_get_return_type(m);
        ClassInfo *type = specs[k].task ? FindClass("System.Threading.Tasks","Task") : FindClass("System","Void");
        BOOL valid = ret && type && unity.class_from_type(ret) == type;
        for (unsigned j = 0; valid && j < specs[k].count; j++) valid = MatchesArgument(m,j,specs[k].params[j]);
        if (!valid) skipped |= 1u << k;
        else if (BPPInstallAnimationHook(m,specs[k].hook,&fx[k])) hooks |= 1u << (HookCount+k);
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
    if (dragging && !drag && !UnityUnboxBool(UnityStaticGetter(FindClass("", "CardController"), "get_IsAnyCardDragging"))) {
        dragging = NO;
        dragID = nil;
    }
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
            InstallAnimations();
            ReadScheme();
        }
        BOOL stateChanged = lastState != (uintptr_t)frame.appState;
        BOOL edge = combat != frame.combat || changing != frame.changing || stateChanged;
        lastState = (uintptr_t)frame.appState;
        combat = frame.combat;
        changing = frame.changing;
        if (frame.isReplay || NativeReplayPlaybackActive() || changing || gamepad) {
            BPPHapticsSilence();
            return;
        }
        uint64_t now = Now();
        // ObserveUI cannot update focused while muted. A visible card is not a recurring edge.
        BOOL sample = now <= sampleUntil || (!policy.muted && (dragging || hover || pressed || armed ||
            focused != (frame.primaryVisible ? (uintptr_t)frame.primaryCurrentCard : 0)));
        if (!HPNeedsTick(&beats, &policy, edge || sample || confirmEnable, now)) return;
        Object *board = Singleton("BoardManager");
        lost = Flag(board,"get_SocketConnectionLost");
        syncing = UnityUnboxBool(UnityStaticGetter(FindClass("TheBazaar","AppState"),"get_IsSyncingRun"));
        BOOL muted = lost || syncing ||
            UnityIsKind(frame.appState, FindClass("TheBazaar", "StartTournamentSpectateAppState")) ||
            Flag(UnityService("Networking", "TournamentSpectatorService"), "get_IsSpectating") ||
            UnityUnboxBool(UnityStaticGetter(FindClass("", "BoardManager"), "IsObservedBoardSyncActive")) ||
            Flag(board, "get_IsRecapViewOpen");
        if (muted != policy.muted) Interrupt(muted);
        if (confirmEnable) {
            confirmEnable = NO;
            if (!muted) Emit(HPInteraction(&policy, HPImpact, now, true));
        }
        if (muted) return;
        if (sample) ObserveUI(frame, board);
        // Lost drag callbacks must not suppress the next automatically dealt card.
        if (!dragging) dragID = nil;
        if (!touched) return;
        BOOL waiting = policy.banner || policy.deaths;
        BOOL animating = waiting && Flag(Singleton("EndBattleDialog"), "get_IsBannerAnimating");
        BOOL paused = (waiting || beats.count) && Flag(Singleton("GameServiceManager"), "get_GamePaused");
        BOOL death = policy.deaths != 0;
        HPCue cue = HPFlush(&policy, now, animating, paused);
        if (cue && policy.banner) BPPHapticsPlay(policy.banner, true);
        Emit(cue);
        if (!beats.count && !death) return;
        int32_t currentFrame = GameFrame();
        if (stateChanged && !combat) HPExpireReveals(&beats, currentFrame);
        GCHandle handles[HPQueueCapacity];
        unsigned n = 0;
        for (unsigned j = 0; j < beats.count; j++) {
            HPBeat *b = &beats.queue[j];
            if (!b->guard) continue;
            handles[n++] = b->guard;
            Object *target = unity.gchandle_get_target(b->guard);
            if (!Flag(target,"get_isActiveAndEnabled") ||
                (b->cue == HPSlam && ![UnityEnumName(Get(target,"get_state")) isEqual:@"Playing"]) ||
                (b->cue == HPLevelBurst && !Flag(target,"ShouldUseTimeMachine")) ||
                (b->cue == HPDrop && ![UnityEnumName(Get(target,"CardAction"))
                    isEqual:(b->action == HPStash ? @"ToStash" : @"ToCarpet")])) b->cue = HPNone;
        }
        float dt = 0;
        BOOL timed = UnityUnboxFloat(UnityStaticGetter(FindClass("UnityEngine","Time"),"get_deltaTime"), &dt);
        if (!timed || !isfinite(dt) || dt < 0) { CancelBeats(); return; }
        HPBeat beat = HPAdvance(&beats,currentFrame,dt*1000.,now,combat,paused,death && !policy.loser,
                                death || cue || now < policy.quietUntil);
        for (unsigned j = 0; j < n; j++) {
            BOOL retained = NO;
            for (unsigned k = 0; k < beats.count; k++) if (beats.queue[k].guard == handles[j]) retained = YES;
            if (!retained) unity.gchandle_free(handles[j]);
        }
        if (beat.cue && Live()) BPPHapticsBeat(beat,false);
    } @catch (NSException *error) {
        Interrupt(YES);
        BPPDebugLog(@"haptics", @"frame=failed");
    }
}
