#import "NativeReplayEngine.h"
#include "NativeReplayIdentity.h"
#import "CombatStatus.h"
#include <dlfcn.h>

#define GAME(n) FindClass("TheBazaar",n)
#define FIELD UnityFieldObject
#define DATA GAME("Data")
#define APP GAME("AppState")
#define LOADER FindClass("","SceneLoader")
#define SIM(n) FindClass("BazaarGameShared.Infra.Messages.GameSimEvents",n)
#define CORE(n) FindClass("BazaarGameShared.Domain.Core.Types",n)
#define MODEL(n) FindClass("BazaarGameClient.Domain.Models.Cards",n)
static GCHandle saved, pending, manager, processor, previous, skillLists[2], portraitHandle;
static const MethodInfo *pushReplay;
static BOOL dirty,replayConfirmed;
static NSDictionary *recordedOpening;
static double quietSince;
static unsigned retriedSkills;
static ClassInfo *ClassOf(Object *o) { return o ? unity.object_get_class(o) : NULL; }
static Object *Target(GCHandle h) { return h ? unity.gchandle_get_target(h) : NULL; }
static void Drop(GCHandle *h) { if (*h) unity.gchandle_free(*h); *h=0; }
static Object *New(ClassInfo *k) {
    Object *o=k ? unity.object_new(k) : NULL;
    BOOL ok=NO;
    if (o) Call(Method(k,".ctor",0),o,NULL,&ok);
    return ok ? o : NULL;
}
static BOOL Invoke(Object *o,const char *name,int count,void **args) {
    BOOL ok=NO;
    if (o) Call(Method(ClassOf(o),name,count),o,args,&ok);
    return ok;
}
static BOOL Static(ClassInfo *k,const char *name,int count,void **args) {
    BOOL ok=NO;
    Call(Method(k,name,count),NULL,args,&ok);
    return ok;
}
static BOOL Trigger(const char *name) {
    Object *e=UnityStaticFieldObject(GAME("Events"),name);
    const MethodInfo *m=Method(ClassOf(e),"Trigger",1);
    if (!m) return Invoke(e,"Trigger",0,NULL);
    ClassInfo *arg=unity.class_from_type(unity.method_get_param(m,0));
    if (!arg || unity.class_is_valuetype(arg)) return NO;
    return Invoke(e,"Trigger",1,(void *[]){NULL});
}
static Object *TypeObject(ClassInfo *k) { return k ? unity.type_get_object(unity.class_get_type(k)) : NULL; }
static Object *Current(void) { return UnityStaticGetter(APP,"get_CurrentState"); }
static Object *Board(void) { return BPPCombatBoard(NSProcessInfo.processInfo.systemUptime); }
static Object *Service(void) { return BPPCombatGameService(NSProcessInfo.processInfo.systemUptime); }
static Object *Live(int side) {
    return Get(UnityStaticGetter(DATA,"get_Run"),side ? "get_Opponent" : "get_Player");
}
static Object *Skills(int side) {
    return UnityStaticGetter(DATA,side ? "get_OpponentSkillPresenationManager" : "get_PlayerSkillPresentationManager");
}
static Object *Handler(void) { return UnityStaticFieldObject(APP,"_gameSimHandler"); }
static BOOL Flag(Object *o,const char *name) { return UnityUnboxBool(Get(o,name)); }
// Cold lobby precedes GameInstance.StartNewRun. Use its existing shared
// variables and the local message processor, without starting a run.
static BOOL EnsureHandler(void) {
    Object *proc=Target(processor);
    if (!proc) return NO;
    if (!Handler() || !UnityStaticFieldObject(APP,"_sharedVariablesSo")) {
        Object *shared=UnityStaticFieldObject(APP,"_sharedVariablesSo");
        if (!shared) shared=FIELD(UnityStaticGetter(GAME("GameInstance"),"get_Instance"),"_sharedVariablesSo");
        if (!UnityIsKind(shared,GAME("SharedVariablesSO")) ||
            !Static(APP,"Initialize",2,(void *[]){shared,proc})) return NO;
    }
    return UnityIsKind(Handler(),GAME("GameSimHandler")) &&
           UnityIsKind(UnityStaticFieldObject(APP,"_sharedVariablesSo"),GAME("SharedVariablesSO")) &&
           UnityStaticFieldObject(APP,"_messageProcessor")==proc;
}
static Object *Scene(const char *name,int scene) {
    Object *token=Call(Method(FindClass("System.Threading","CancellationToken"),"get_None",0),NULL,NULL,NULL);
    if (!token) return NULL;
    void *ct=unity.object_unbox(token);
    bool unload=true,show=false;
    if (!strcmp(name,"LoadScene"))
        return Call(Method(LOADER,name,6),NULL,(void *[]){&scene,&unload,&show,NULL,NULL,ct},NULL);
    return Call(Method(LOADER,name,2),NULL,(void *[]){&scene,ct},NULL);
}
static BOOL Await(Object *task) {
    if (pending || !UnityIsKind(task,FindClass("System.Threading.Tasks","Task"))) return NO;
    pending=unity.gchandle_new(task,false);
    return pending!=0;
}

// Resolve the existing IL2CPP specialization via managed reflection. No native
// method pointer patching or calls through inferred generic sharing signatures.
static const MethodInfo *ReplayMethod(void) {
    Object *(*reflect)(const MethodInfo *,ClassInfo *)=dlsym(RTLD_DEFAULT,"il2cpp_method_get_object");
    const MethodInfo *(*resolve)(Object *)=dlsym(RTLD_DEFAULT,"il2cpp_method_get_from_reflection");
    const MethodInfo *definition=Method(APP,"TryPushState",0);
    if (!reflect || !resolve || !definition || !UnityHasGCWriteBarrier()) return NULL;
    Object *open=reflect(definition,APP);
    Object *type=TypeObject(GAME("ReplayState"));
    Object *types=unity.array_new(FindClass("System","Type"),1);
    if (!type || !types || !open) return NULL;
    UnityGCWriteBarrierSet(types,(void **)((uint8_t *)types+unity.array_object_header_size()),type);
    Object *closed=Call(Method(ClassOf(open),"MakeGenericMethod",1),open,(void *[]){types},NULL);
    return closed ? resolve(closed) : NULL;
}
static Object *Registered(ClassInfo *type) {
    Object *map=UnityStaticFieldObject(FindClass("TheBazaar.AppFramework","Services"),"_serviceMap");
    Object *value=map && type ? Call(Method(ClassOf(map),"get_Item",1),map,(void *[]){TypeObject(type)},NULL) : NULL;
    return UnityIsKind(value,type) ? value : NULL;
}
BOOL NREnginePrepare(Object *sequence,NSDictionary *opening) {
    ClassInfo *run=FindClass("","RunManager");
    Object *rm=Registered(run);
    Object *existing=UnityStaticFieldObject(APP,"_messageProcessor");
    pushReplay=ReplayMethod();
    ClassInfo *network=FindClass("Networking","NetworkManager");
    Object *instance=Call(Method(network,"GetInstance",0),NULL,NULL,NULL);
    Object *proc=FIELD(instance,"_netMessageProcessor");
    if (existing && existing!=proc) return NO;
    if (!pushReplay || !UnityIsKind(rm,run) || !UnityIsKind(proc,GAME("NetMessageProcessor")) ||
        !FIELD(rm,"_baseBoardReference") || !NRLiveLobby()) return NO;
    recordedOpening=opening;
    saved=unity.gchandle_new(sequence,false);
    manager=unity.gchandle_new(rm,false);
    processor=unity.gchandle_new(proc,false);
    Object *old=Get(proc,"get_LastCombatSequence");
    if (old) previous=unity.gchandle_new(old,false);
    return saved && manager && processor && (!old || previous);
}
static NSArray<NSValue *> *Components(ClassInfo *type) {
    ClassInfo *obj=FindClass("UnityEngine","Object");
    const MethodInfo *find=Overload(obj,"FindObjectsByType",3,0,FindClass("System","Type"));
    int32_t inactive=1,order=0;
    if (!type || !find) return @[];
    return UnityObjectsInList(Call(find,NULL,(void *[]){TypeObject(type),&inactive,&order},NULL),type) ?: @[];
}
static void Hide(Object *component) {
    Object *go=Get(component,"get_gameObject");
    bool off=false;
    if (Flag(go,"get_activeSelf")) UnitySetArg(go,"SetActive",&off);
}
static void HidePicker(void) {
    for (NSValue *v in Components(FindClass("TheBazaar.UI.EncounterPicker","EncounterPickerMapController"))) Hide(v.pointerValue);
    for (NSValue *v in Components(GAME("InjectedEncounterPickerMapController"))) Hide(v.pointerValue);
}
static void DisableExit(Object *buttons) {
    Object *exit=FIELD(buttons,"exitButton");
    if (!exit) return;
    if (Flag(exit,"get_IsEnabled")) Invoke(exit,"DisableButton",0,NULL);
    Hide(exit);
}
// Only our own Action is rooted. Never chain or restore the live run listeners.
static GCHandle exitActionHandle,exitController;
static uintptr_t exitSerial,exitKey;
static BOOL requested,exitEnabledForPlayback,actionAttempted;
static NRControls nativeControls;
static BOOL recapHasBack;
static NRPhase lastPhase;
static double lastCheck,lastRecapSeen,recapBackMissingSince;
static const double RecapRecoverySeconds=5.0;

static void ContinuePlaybackExit(uintptr_t key,const MethodInfo *method) {
    (void)method;
    if (NSThread.isMainThread && key && key==exitKey && exitEnabledForPlayback) requested=YES;
}

// Drain on the next tick, outside Unity's button dispatch stack.
BOOL NREngineTakeExit(void) {
    if (!requested) return NO;
    requested=exitEnabledForPlayback=NO;
    return YES;
}

NRControls NREngineControls(void) { return nativeControls; }

static BOOL CanTap(Object *button) {
    return button && Flag(button,"get_isActiveAndEnabled") && Flag(button,"IsInteractable");
}

static void SetContinue(Object *button,bool on) {
    if (!button) return;
    Object *go=Get(button,"get_gameObject");
    if (Flag(button,"get_interactable")!=on) UnitySetArg(button,"set_interactable",&on);
    if (go && Flag(go,"get_activeSelf")!=on) UnitySetArg(go,"SetActive",&on);
}

static void DetachContinue(void) {
    exitKey=0;
    requested=exitEnabledForPlayback=actionAttempted=NO;
    nativeControls=(NRControls){0};
    Object *c=Target(exitController),*action=Target(exitActionHandle);
    if (c && action) {
        SetContinue(FIELD(c,"ContinueButton"),false);
        if (FIELD(c,"ContinueClicked")==action) UnitySetObjectField(c,"ContinueClicked",NULL);
        if (FIELD(c,"ExitClicked")==action) UnitySetObjectField(c,"ExitClicked",NULL);
    }
    Drop(&exitController);
    Drop(&exitActionHandle);
}

static BOOL ReplaceAction(Object *c,const char *name,Object *value) {
    return FIELD(c,name)==value || UnitySetObjectField(c,name,value);
}

static void DisableRecapHint(Object *controller) {
    // The magnifier's sibling behaviour owns the auxiliary pointer tooltip.
    // Disabling it also dismisses an open hint via its native OnDisable.
    Object *go=Get(FIELD(controller,"RecapButton"),"get_gameObject");
    ClassInfo *hintClass=GAME("RecapReplayButtonController");
    if (!go || !hintClass) return;
    const MethodInfo *get=Overload(ClassOf(go),"GetComponent",1,0,FindClass("System","Type"));
    Object *type=TypeObject(hintClass);
    Object *hint=get && type ? Call(get,go,(void *[]){type},NULL) : NULL;
    if (Flag(hint,"get_enabled")) {
        bool off=false;
        UnitySetArg(hint,"set_enabled",&off);
    }
}

static BOOL Suppress(Object *board,BOOL finished) {
    Object *c=FIELD(board,"boardRecapReplayButtonsController");
    if (exitController && Target(exitController)!=c) DetachContinue();
    BOOL safe=YES;
    Object *back=finished ? Get(c,"get_ShownBack") : NULL;
    BOOL recap=finished && (Flag(board,"get_IsRecapViewOpen") || back);
    nativeControls=(NRControls){.recap=recap};
    recapHasBack=CanTap(back) && FIELD(c,"BackClicked");
    if (c) {
        DisableRecapHint(c);
        if (!actionAttempted) {
            actionAttempted=YES;
            exitController=unity.gchandle_new(c,false);
            exitKey=++exitSerial;
            Object *action=exitController ? UnityCreateSessionAction(exitKey,ContinuePlaybackExit) : NULL;
            if (action) exitActionHandle=unity.gchandle_new(action,false);
        }
        Object *action=Target(exitActionHandle);
        BOOL owned=action && ReplaceAction(c,"ContinueClicked",action) && ReplaceAction(c,"ExitClicked",action);
        if (!owned) {
            BOOL cleared=ReplaceAction(c,"ContinueClicked",NULL);
            safe=ReplaceAction(c,"ExitClicked",NULL) && cleared;
            exitKey=0;
            Drop(&exitActionHandle);
        }
        exitEnabledForPlayback=owned && finished && !recap;
        Object *button=FIELD(c,"ContinueButton"),*shown=Get(c,"get_ShownContinue");
        // Recap switches native button containers. Leave a safely bound Continue
        // in its native state until Unity returns to the post-fight controls.
        if (!recap || !owned) {
            SetContinue(button,exitEnabledForPlayback);
            if (shown!=button) SetContinue(shown,exitEnabledForPlayback);
        }
        nativeControls.exit=exitEnabledForPlayback && CanTap(shown ?: button);
        nativeControls.replay=finished && !recap && FIELD(c,"ReplayClicked") && CanTap(Get(c,"get_ShownReplay"));
    }
    DisableExit(Get(board,"get_ActiveBoardButtons"));
    DisableExit(FIELD(board,"defaultCombatBoardButtons"));
    DisableExit(FIELD(board,"defaultMerchantBoardButtons"));
    return safe;
}
static BOOL ToggleBoard(Object *board,bool show) {
    bool deactivate=!show;
    for (NSValue *v in Components(GAME("BoardButtonsManager"))) DisableExit(v.pointerValue);
    // Replay normally shows the controls itself. Do not reset an open recap.
    Object *controller=FIELD(board,"boardRecapReplayButtonsController");
    if (show && (Flag(board,"get_IsRecapViewOpen") || Get(controller,"get_ShownBack") ||
                 Get(controller,"get_ShownReplay")))
        return Suppress(board,show);
    if (Method(ClassOf(board),"ShowReplayAndRecapButtons",2))
        return Invoke(board,"ShowReplayAndRecapButtons",2,(void *[]){&show,&deactivate}) && Suppress(board,show);
    return Invoke(controller,show ? "Show" : "Disappear",0,NULL) && Suppress(board,show);
}

static Object *CollectionItem(Object *list,int index) {
    return Call(Method(ClassOf(list),"get_Item",1),list,(void *[]){&index},NULL);
}
static int Count(Object *list) {
    int32_t n=0;
    return UnityUnboxInt32(Get(list,"get_Count"),&n) && n>=0 && n<=10000 ? n : -1;
}
static Object *BlankField(Object *o,const char *name) {
    FieldInfo *field=o ? unity.class_get_field_from_name(ClassOf(o),name) : NULL;
    ClassInfo *k=field ? unity.class_from_type(unity.field_get_type(field)) : NULL;
    Object *value=k && !unity.class_is_valuetype(k) ? New(k) : NULL;
    return value && UnitySetObjectField(o,name,value) ? value : NULL;
}
static BOOL EnsureStats(Object *stats) {
    if (!stats) return NO;
    ClassInfo *attr=CORE("EPlayerAttributeType");
    Object *type=TypeObject(attr);
    Object *all=Call(Overload(FindClass("System","Enum"),"GetValues",1,0,FindClass("System","Type")),NULL,(void *[]){type},NULL);
    if (!all || unity.array_length(all)>256) return NO;
    uint32_t align=0;
    int width=unity.class_value_size(attr,&align);
    if (width!=4) return NO;
    int32_t *keys=(void *)((uint8_t *)all+unity.array_object_header_size());
    Object *level=UnityNamedEnum(attr,"Level"),*health=UnityNamedEnum(attr,"Health"),*max=UnityNamedEnum(attr,"HealthMax");
    if (!level || !health || !max) return NO;
    const MethodInfo *get=Method(ClassOf(stats),"TryGetValue",2);
    for (uintptr_t i=0;i<unity.array_length(all);i++) {
        int32_t key=keys[i],v=0;
        BOOL present=UnityUnboxBool(Call(get,stats,(void *[]){&key,&v},NULL));
        if (key==*(int32_t *)unity.object_unbox(level) && v<1) v=1;
        else if (present) continue;
        if (!Invoke(stats,"set_Item",2,(void *[]){&key,&v})) return NO;
    }
    int32_t hp=0,hpMax=0;
    Call(get,stats,(void *[]){unity.object_unbox(health),&hp},NULL);
    Call(get,stats,(void *[]){unity.object_unbox(max),&hpMax},NULL);
    if (hpMax<=0 && hp>0) return Invoke(stats,"set_Item",2,(void *[]){unity.object_unbox(max),&hp});
    return YES;
}
static BOOL Normalize(Object *sim) {
    Object *run=FIELD(sim,"Run") ?: BlankField(sim,"Run");
    if (!run) return NO;
    for (const char **f=(const char *[]){"Day","Hour",NULL};*f;f++) {
        Object *value=FIELD(run,*f);
        if (!value || !UnityIsClass(value,"UInt32")) return NO;
        if (!*(uint32_t *)unity.object_unbox(value)) {
            void (*set)(Object *,FieldInfo *,void *)=dlsym(RTLD_DEFAULT,"il2cpp_field_set_value");
            FieldInfo *field=unity.class_get_field_from_name(ClassOf(run),*f);
            uint32_t one=1;
            if (!set || !field) return NO;
            set(run,field,&one);
        }
    }
    for (int i=0;i<2;i++) {
        const char *name=i ? "Opponent" : "Player";
        Object *player=FIELD(sim,name);
        if (!player) {
            player=BlankField(sim,name);
            Object *side=UnityNamedEnum(CORE("ECombatantId"),name);
            void (*set)(Object *,FieldInfo *,void *)=dlsym(RTLD_DEFAULT,"il2cpp_field_set_value");
            FieldInfo *field=player ? unity.class_get_field_from_name(ClassOf(player),"CombatantId") : NULL;
            if (!side || !field || !set) return NO;
            set(player,field,unity.object_unbox(side));
        }
        if (!EnsureStats(FIELD(player,"Attributes") ?: BlankField(player,"Attributes"))) return NO;
    }
    return YES;
}

// Only the saved single-battle session owns these handles. No selection is saved.
static NRIScope identity;
static GCHandle priorOpponent;
static BOOL ReadSimOpponent(Object **value);
static const char *recordedHero, *originalHero, *portraitTier;

static const char *Token(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length]>128) return NULL;
    const char *text=[value UTF8String];
    return text && strlen(text)==[value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ? text : NULL;
}

static Object *HeroBox(const char *name) {
    if (!name) return NULL;
    ClassInfo *type=CORE("EHero");
    Object *hero=UnityNamedEnum(type,name);
    const char *alias=NRIHeroAlternative(name);
    return hero ?: (alias ? UnityNamedEnum(type,alias) : NULL);
}

static BOOL ReadHero(Object *target,const char **heroOut) {
    *heroOut=NULL;
    if (!target) return NO;
    BOOL ok=NO;
    Object *value=Call(Method(ClassOf(target),"get_Hero",0),target,NULL,&ok);
    if (!ok || !value) return ok; // A nullable hero can be successfully read as empty.
    if (!UnityIsKind(value,CORE("EHero"))) return NO;
    NSString *name=UnityEnumName(value);
    // Common is a valid snapshot, never an override.
    *heroOut=[name isEqual:@"Common"] ? "Common" : NRIHero(name.UTF8String);
    return *heroOut!=NULL;
}

static BOOL Claim(NRIClaim *slot,Object *target,const char *before,const char *hero) {
    if (!target || slot->target) return NO;
    GCHandle handle=unity.gchandle_new(target,false);
    if (NRIClaimIdentity(slot,handle,before,hero)) return YES;
    Drop(&handle);
    return NO;
}

static BOOL StillOwned(NRIClaim slot,Object *current) {
    const char *hero=NULL;
    return slot.target && ReadHero(current,&hero) && NRIMatches(slot,current==Target(slot.target),hero);
}

static Object *MenuSelection(void) {
    Object *menu=UnityStaticFieldObject(DATA,"MenuSelection");
    return UnityIsKind(menu,GAME("MenuSelection")) ? menu : NULL;
}

static void WriteHero(Object *target,const char *name,BOOL menu) {
    Object *hero=HeroBox(name);
    if (!target || !hero) return;
    const MethodInfo *method=Overload(ClassOf(target),menu ? "SetHero" : "set_Hero",
                                      menu ? 2 : 1,0,ClassOf(hero));
    if (!method || (menu && unity.class_from_type(unity.method_get_param(method,1))!=FindClass("System","Boolean"))) return;
    bool notify=false;
    Call(method,target,(void *[]){unity.object_unbox(hero),&notify},NULL);
}

static BOOL BeginIdentity(void) {
    // Snapshot before ResetRunData, even if no player portrait is available.
    Object *prior=NULL;
    if (!ReadSimOpponent(&prior)) return NO;
    if (prior && !(priorOpponent=unity.gchandle_new(prior,false))) return NO;
    recordedHero=NRIHero(Token([[recordedOpening objectForKey:@"player"] objectForKey:@"hero"]));
    if (!HeroBox(recordedHero)) { recordedHero=NULL; return YES; }
    ReadHero(Live(0),&originalHero);
    Object *menu=MenuSelection();
    const char *before=NULL;
    if (ReadHero(menu,&before) && before && strcmp(before,recordedHero) &&
        Claim(&identity.menu,menu,before,recordedHero))
        WriteHero(menu,recordedHero,YES);
    return YES;
}

static Object *RefreshHero(NRIScope scope,Object *board) {
    if (!scope.warm || !board) return NULL;
    const MethodInfo *method=Overload(ClassOf(board),"RefreshPlayerPortraitAsync",1,0,FindClass("System","Boolean"));
    if (!NRIRefresh(scope,method!=NULL)) return NULL;
    bool rebuild=true;
    return Call(method,board,(void *[]){&rebuild},NULL);
}

static void ApplyPlayer(Object *warmBoard) {
    if (!recordedHero) return;
    Object *player=Live(0);
    const char *current=NULL;
    if (!ReadHero(player,&current) || !current) return;
    // Scene bootstrap can install a fresh Player after ResetRunData.
    if (Target(identity.player.target)!=player) {
        Drop(&identity.player.target);
        if (!Claim(&identity.player,player,originalHero ?: current,recordedHero)) return;
    }
    if (strcmp(current,recordedHero)) WriteHero(player,recordedHero,NO);
    if (warmBoard && StillOwned(identity.player,player)) {
        identity.warm=true;
        Await(RefreshHero(identity,warmBoard));
    }
}

// SimPvpOpponent uses nullable value parameters. Let the managed binder handle
// boxing instead of assuming a Nullable<T> layout or a constructor ABI.
static void SetOptionalEnum(Object *target,const char *setter,Object *value) {
    const MethodInfo *method=Method(ClassOf(target),setter,1);
    Object *(*reflect)(const MethodInfo *,ClassInfo *)=dlsym(RTLD_DEFAULT,"il2cpp_method_get_object");
    ClassInfo *type=FindClass("System","Object");
    if (!target || !method || !reflect || !value || !type || !UnityHasGCWriteBarrier()) return;
    Object *info=reflect(method,ClassOf(target)),*args=unity.array_new(type,1);
    if (!info || !args) return;
    UnityGCWriteBarrierSet(args,(void **)((uint8_t *)args+unity.array_object_header_size()),value);
    Invoke(info,"Invoke",2,(void *[]){target,args});
}

static Object *EmptyLoadout(void) {
    ClassInfo *strings=FindClass("System","String");
    Object *loadout=New(FindClass("BazaarGameShared.TempoNet.Models","BazaarCollectionLoadout"));
    Object *empty=strings ? unity.array_new(strings,0) : NULL;
    if (!loadout || !empty || !UnitySetObjectField(loadout,"accountId",unity.string_new("")) ||
        !UnitySetObjectField(loadout,"heroSkinIds",empty) || !UnitySetObjectField(loadout,"cardSkinIds",empty)) return NULL;
    return loadout;
}

// Keep UnityStaticGetter's static/initialization guards, but distinguish an
// empty slot from a missing getter or a managed exception.
static BOOL ReadSimOpponent(Object **value) {
    ClassInfo *data=DATA;
    *value=NULL;
    if (!data || (!unity.class_is_inited(data) && Method(data,".cctor",0))) return NO;
    const MethodInfo *getter=Method(data,"get_SimPvpOpponent",0);
    if (!getter || !(unity.method_get_flags(getter,NULL)&0x10)) return NO;
    BOOL ok=NO;
    *value=Call(getter,NULL,NULL,&ok);
    return ok;
}

static BOOL KnownOpponentSlot(Object *opponent) {
    Object *current=NULL;
    return ReadSimOpponent(&current) &&
        (!current || current==opponent || current==Target(priorOpponent));
}

static BOOL PrepareOpponent(Object *sim) {
    // Handle can publish the payload even when portrait metadata is missing.
    if (!KnownOpponentSlot(NULL)) return NO;
    ClassInfo *type=SIM("SimPvpOpponent");
    Object *payload=FIELD(FIELD(sim,"CurrentState"),"PvpOpponent");
    if (!type || unity.class_is_valuetype(type) || (payload && ClassOf(payload)!=type)) return YES;
    NSDictionary *row=[recordedOpening objectForKey:@"opponent"];
    NSString *name=UnityManagedString(Get(payload,"get_Name"));
    const char *hero=NULL;
    ReadHero(payload,&hero);
    const char *rank=Token(UnityEnumName(Get(payload,"get_Rank")));
    NRIParticipant chosen=NRIOpponent((NRIParticipant){hero,rank,Token(name)},
        (NRIParticipant){Token([row objectForKey:@"hero"]),Token([row objectForKey:@"rank"]),Token([row objectForKey:@"name"])});
    portraitTier=chosen.rank;
    Object *box=HeroBox(chosen.hero);
    if (!box) return YES;
    // Claim the decoded instance before Handle can publish it, including on
    // partial startup failure. Never adopt a pre-existing live opponent.
    Object *opponent=payload ?: unity.object_new(type);
    if (!opponent || opponent==Target(priorOpponent) ||
        !Claim(&identity.opponent,opponent,NULL,chosen.hero)) return NO;
    if (!NRIHero(hero)) SetOptionalEnum(opponent,"set_Hero",box);
    if (!name.length && chosen.name)
        Invoke(opponent,"set_Name",1,(void *[]){unity.string_new(chosen.name)});
    if (chosen.rank && (!rank || strcmp(rank,chosen.rank)))
        SetOptionalEnum(opponent,"set_Rank",UnityNamedEnum(FindClass("BazaarGameShared.TempoNet.Enums","ERank"),chosen.rank));
    if (!Get(opponent,"get_PlayerLoadout")) {
        Object *empty=EmptyLoadout();
        if (empty) Call(Overload(type,"set_PlayerLoadout",1,0,ClassOf(empty)),opponent,(void *[]){empty},NULL);
    }
    return YES;
}

static void ApplyOpponent(void) {
    Object *opponent=Target(identity.opponent.target);
    if (!StillOwned(identity.opponent,opponent) || !KnownOpponentSlot(opponent)) return;
    const MethodInfo *apply=Overload(DATA,"ApplySimPvpOpponent",1,0,ClassOf(opponent));
    if (apply) {
        Call(apply,NULL,(void *[]){opponent},NULL);
        return; // A throwing Apply may already have changed game state.
    }
    if (KnownOpponentSlot(opponent))
        Static(DATA,"set_SimPvpOpponent",1,(void *[]){opponent});
}

static BOOL tryingRecordedSkin;
static BOOL LoadOpponentSkin(BOOL allowPair) {
    Object *opponent=Target(identity.opponent.target);
    Object *hero=HeroBox(identity.opponent.applied);
    Object *collection=Registered(GAME("CollectionManager"));
    if (!collection || !hero) return NO;
    Object *loadout=Get(opponent,"get_PlayerLoadout");
    const MethodInfo *pair=Overload(ClassOf(collection),"GetEquippedHeroSkin",2,0,ClassOf(hero));
    const MethodInfo *single=Overload(ClassOf(collection),"GetEquippedHeroSkin",1,0,ClassOf(hero));
    if (pair && !UnityIsKind(loadout,unity.class_from_type(unity.method_get_param(pair,1)))) pair=NULL;
    unsigned arity=NRISkinArity(loadout!=NULL,allowPair && pair!=NULL,single!=NULL);
    void *args[]={unity.object_unbox(hero),loadout};
    tryingRecordedSkin=arity==2 && Await(Call(pair,collection,args,NULL));
    if (tryingRecordedSkin) return YES;
    return single && Await(Call(single,collection,args,NULL));
}

static BOOL Inject(NSString **failure) {
    Object *p=Target(processor),*seq=Target(saved),*msg=FIELD(seq,"SpawnMessage");
    Object *sim=FIELD(msg,"<Data>k__BackingField");
    if (!Normalize(sim) || !Normalize(FIELD(FIELD(seq,"DespawnMessage"),"<Data>k__BackingField"))) return NO;
    if (!PrepareOpponent(sim)) {
        *failure=@"无法安全准备回放对手";
        return NO;
    }
    if (!Invoke(p,"set_LastCombatSequence",1,(void *[]){seq})) return NO;
    const MethodInfo *handle=Overload(ClassOf(p),"Handle",1,0,ClassOf(msg));
    if (!UnityUnboxBool(Call(handle,p,(void *[]){msg},NULL)) ||
        !Static(DATA,"UpdateFromGameSimAsync",1,(void *[]){msg})) return NO;
    ApplyOpponent();
    Object *idString=Get(msg,"get_MessageId");
    if (idString && UnityIsClass(idString,"String") && unity.string_length(idString)) {
        Object *handled=FIELD(Handler(),"_handledMessages");
        if (!UnityUnboxBool(Call(Method(ClassOf(handled),"Contains",1),handled,(void *[]){idString},NULL)) &&
            !Invoke(handled,"Add",1,(void *[]){idString})) return NO;
    }
    return YES;
}

// The opening sample can contain an entire hand absent from SpawnMessage.
static NSString *RecordedText(id value) {
    return [value isKindOfClass:NSString.class] && [value length] && [value length]<=128 ? value : nil;
}
static Object *RecordedEnum(const char *type,id value) {
    NSString *text=RecordedText(value);
    return text ? UnityNamedEnum(CORE(type),text.UTF8String) : NULL;
}
static ClassInfo *SetterType(Object *card,const char *setter) {
    const MethodInfo *m=Method(ClassOf(card),setter,1);
    return m ? unity.class_from_type(unity.method_get_param(m,0)) : NULL;
}
static BOOL AssignEnum(Object *card,const char *setter,Object *value,bool nullable) {
    if (!value) return NO;
    void *arg=unity.object_unbox(value);
    if (nullable) {
        // Match the iOS preview adapter: construct Nullable<T> before passing its value.
        ClassInfo *type=SetterType(card,setter);
        Object *box=type ? unity.object_new(type) : NULL;
        if (!box) return NO;
        BOOL ok=NO;
        Call(Method(type,".ctor",1),unity.object_unbox(box),(void *[]){arg},&ok);
        if (!ok) return NO;
        arg=unity.object_unbox(box);
    }
    return Invoke(card,setter,1,(void *[]){arg});
}

static void RestoreValues(Object *target,NSDictionary *values,BOOL player) {
    if (![values isKindOfClass:NSDictionary.class] || values.count>512) return;
    Object *attrs=Get(target,"get_Attributes");
    if (!attrs) return;
    for (NSString *key in values) {
        if (player && ![@[@"Level",@"Gold",@"Income",@"Prestige"] containsObject:key]) continue;
        NSNumber *n=[values objectForKey:key];
        if (![n isKindOfClass:NSNumber.class] || n.doubleValue!=n.intValue ||
            ([key isEqual:@"Level"] && n.intValue<1)) continue;
        int32_t v=n.intValue;
        Object *k=RecordedEnum(player ? "EPlayerAttributeType" : "ECardAttributeType",key);
        if (k) Invoke(attrs,"set_Item",2,(void *[]){unity.object_unbox(k),&v});
    }
}

static void RestoreTags(Object *card,NSArray *tags) {
    if (![tags isKindOfClass:NSArray.class] || !tags.count || tags.count>256) return;
    Object *set=New(SetterType(card,"set_Tags"));
    if (!set) return;
    BOOL any=NO;
    for (NSString *tag in tags) {
        Object *key=RecordedEnum("ECardTag",tag);
        if (key && Invoke(set,"Add",1,(void *[]){unity.object_unbox(key)})) any=YES;
    }
    if (any) Invoke(card,"set_Tags",1,(void *[]){set});
}

static Object *RecordedCard(NSDictionary *row,BOOL skill,Object *owner,Object *updates,NSMutableSet *seen) {
    if (![row isKindOfClass:NSDictionary.class]) return NULL;
    NSString *instance=RecordedText([row objectForKey:@"instanceId"]);
    NSString *templateID=RecordedText([row objectForKey:@"id"]);
    NSString *type=skill ? @"Skill" : @"Item";
    if (!instance || !templateID || ![[NSUUID alloc] initWithUUIDString:templateID] || [seen containsObject:instance] ||
        ![type isEqual:[row objectForKey:@"type"]]) return NULL;
    NSNumber *slot=[row objectForKey:@"slot"];
    Object *socket=NULL,*size=NULL;
    if (!skill) {
        if (![slot isKindOfClass:NSNumber.class] || slot.doubleValue!=slot.intValue ||
            slot.intValue<0 || slot.intValue>9) return NULL;
        NSString *name=[row objectForKey:@"size"];
        int width=[name isEqual:@"Large"] ? 3 : [name isEqual:@"Medium"] ? 2 : [name isEqual:@"Small"] ? 1 : 0;
        if (!width || slot.intValue+width>10) return NULL;
        socket=RecordedEnum("EContainerSocketId",[NSString stringWithFormat:@"Socket_%d",slot.intValue]);
        size=RecordedEnum("ECardSize",name);
        if (!socket || !size) return NULL;
    }
    Object *kind=RecordedEnum("ECardType",type);
    Object *key=unity.string_new(instance.UTF8String),*tid=unity.string_new(templateID.UTF8String);
    if (!kind || !key || !tid) return NULL;
    Object *card=Call(Method(DATA,"GetOrCreateCard",3),NULL,(void *[]){key,tid,unity.object_unbox(kind)},NULL);
    if (!UnityIsKind(card,MODEL(skill ? "SkillCard" : "ItemCard"))) return NULL;
    [seen addObject:instance];
    Object *update=NULL;
    bool notify=false;
    if (updates && UnityUnboxBool(Call(Method(ClassOf(updates),"TryGetValue",2),updates,
                                       (void *[]){key,&update},NULL)) && UnityIsKind(update,SIM("SimUpdateCard")))
        Static(GAME("DataExtensions"),"Update",3,(void *[]){card,update,&notify});
    RestoreValues(card,[row objectForKey:@"attributes"],NO);
    RestoreTags(card,[row objectForKey:@"tags"]);
    AssignEnum(card,"set_Tier",RecordedEnum("ETier",[row objectForKey:@"tier"]),false);
    if (!skill) {
        id enchant=[row objectForKey:@"enchantment"] ?: [row objectForKey:@"enchant"];
        AssignEnum(card,"set_Enchantment",RecordedEnum("EEnchantmentType",enchant),true);
        AssignEnum(card,"set_Size",size,false);
    }
    if (!Invoke(card,"set_Owner",1,(void *[]){owner})) return NULL;
    if (skill) return card;
    if (!AssignEnum(card,"set_Section",RecordedEnum("EInventorySection",@"Hand"),true) ||
        !AssignEnum(card,"set_LeftSocketId",socket,true)) return NULL;
    Object *container=Get(Get(owner,"get_Hand"),"get_Container");
    if (!container) return NULL;
    // ProcessCardSpawnedEvents may already have placed this exact instance.
    Object *existing=Call(Method(ClassOf(container),"GetAtSocket",1),container,
                          (void *[]){unity.object_unbox(socket)},NULL);
    if (!existing) {
        bool force=false;
        if (!UnityUnboxBool(Call(Method(GAME("DataExtensions"),"TryAddToContainer",2),NULL,
                                 (void *[]){card,&force},NULL))) return NULL;
    } else if (existing!=card) return NULL;
    return card;
}

static void RehydrateSide(Object *owner,NSDictionary *sample,Object *updates,NSMutableSet *seen) {
    if (!owner || !sample) return;
    RestoreValues(owner,[sample objectForKey:@"attributes"],YES);
    NSDictionary *cards=[sample objectForKey:@"cards"];
    NSArray *items=[cards objectForKey:@"board"],*abilities=[cards objectForKey:@"skills"];
    if ([items isKindOfClass:NSArray.class] && items.count && items.count<=10) {
        Invoke(Get(Get(owner,"get_Hand"),"get_Container"),"UnlockAllSockets",0,NULL);
        for (NSDictionary *row in items) RecordedCard(row,NO,owner,updates,seen);
    }
    if (![abilities isKindOfClass:NSArray.class] || !abilities.count || abilities.count>128) return;
    Object *skills=Get(owner,"get_Skills");
    BOOL replaced=NO;
    for (NSDictionary *row in abilities) {
        Object *card=RecordedCard(row,YES,owner,updates,seen);
        if (!card) continue;
        if (!replaced && !Invoke(skills,"Clear",0,NULL)) return;
        replaced=YES;
        Invoke(skills,"Add",1,(void *[]){card});
    }
}

static BOOL Restore(void) {
    Object *sim=FIELD(FIELD(Target(saved),"SpawnMessage"),"<Data>k__BackingField");
    Object *events=FIELD(sim,"Events"),*opening=New(ClassOf(events));
    int count=Count(events),spawnCount=0;
    ClassInfo *spawn=SIM("GameSimEventCardSpawned"),*equipped=SIM("GameSimEventPlayerSkillEquipped");
    if (!opening || count<0 || !spawn || !equipped) return NO;
    for (int i=0;i<2;i++)
        if (!EnsureStats(Get(Live(i),"get_Attributes"))) return NO;
    for (int i=0;i<count;i++) {
        Object *e=CollectionItem(events,i);
        if (ClassOf(e)==spawn) spawnCount++;
        if ((ClassOf(e)==SIM("GameSimEventSocketsUnlocked") || ClassOf(e)==SIM("GameSimEventPlayerInitialized")) &&
            !Invoke(opening,"Add",1,(void *[]){e})) return NO;
    }
    Object *spawns=unity.array_new(spawn,spawnCount);
    if (!spawns) return NO;
    Object **slots=(void *)((uint8_t *)spawns+unity.array_object_header_size());
    int j=0;
    for (int i=0;i<count;i++) {
        Object *e=CollectionItem(events,i);
        if (ClassOf(e)==spawn) UnityGCWriteBarrierSet(spawns,(void **)&slots[j++],e);
    }
    bool notify=false;
    Object *h=Handler();
    const MethodInfo *process=Method(ClassOf(h),"ProcessCardSpawnedEvents",3);
    if (!process || !UnityIsKind(spawns,unity.class_from_type(unity.method_get_param(process,0)))) return NO;
    if (spawnCount && !Call(process,h,(void *[]){spawns,FIELD(sim,"Cards"),&notify},NULL)) return NO;
    NSMutableSet *seen=[NSMutableSet set];
    const MethodInfo *init=Method(GAME("SkillPresentationManager"),"Initialize",1);
    if (!init) return NO;
    for (int side=0;side<2;side++) {
        Object *list=New(unity.class_from_type(unity.method_get_param(init,0)));
        if (!list || !(skillLists[side]=unity.gchandle_new(list,false))) return NO;
        Object *owner=Live(side),*skills=Get(owner,"get_Skills");
        for (int i=0;i<count;i++) {
            Object *e=CollectionItem(events,i);
            if (ClassOf(e)!=equipped || ![UnityEnumName(Get(e,"get_Owner")) isEqual:(side ? @"Opponent" : @"Player")]) continue;
            Object *card=Call(Method(DATA,"GetCard",1),NULL,(void *[]){Get(e,"get_InstanceId")},NULL);
            if (!UnityIsKind(card,MODEL("SkillCard"))) continue;
            UnitySetArg(card,"set_Owner",owner);
            if (!UnityUnboxBool(Call(Method(ClassOf(skills),"Contains",1),skills,(void *[]){card},NULL)) &&
                !Invoke(skills,"Add",1,(void *[]){card})) return NO;
        }
        RehydrateSide(owner,[recordedOpening objectForKey:side ? @"opponent" : @"player"],FIELD(sim,"Cards"),seen);
        for (int i=0,n=Count(skills);i<n;i++) {
            Object *card=CollectionItem(skills,i);
            if (card && !Invoke(list,"Add",1,(void *[]){card})) return NO;
        }
    }
    if ([[[recordedOpening objectForKey:@"player"] objectForKey:@"attributes"] count]) {
        for (NSValue *v in Components(FindClass("TheBazaar.UI.Components","PrestigeBarController")))
            Invoke(v.pointerValue,"ImmediateUpdate",0,NULL);
        Object *run=UnityStaticGetter(DATA,"get_Run");
        for (NSValue *v in Components(GAME("BankToyController"))) {
            Object *toy=v.pointerValue;
            if (Method(ClassOf(toy),"RefreshFromRun",1)) {
                if (run) Invoke(toy,"RefreshFromRun",1,(void *[]){run});
            } else Invoke(toy,"UpdateUI",0,NULL);
        }
    }
    for (int i=count-1;i>=0;i--) {
        Object *e=CollectionItem(events,i);
        if (ClassOf(e)==spawn && [UnityEnumName(Get(e,"get_CombatantId")) isEqual:@"Opponent"] &&
            ![UnityEnumName(Get(e,"get_Type")) isEqual:@"SocketEffect"] &&
            ![UnityEnumName(Get(e,"get_Section")) isEqual:@"Hand"])
            if (!Invoke(events,"RemoveAt",1,(void *[]){&i})) return NO;
    }
    return !Count(opening) || Await(Call(Method(ClassOf(h),"ProcessEvents",1),h,(void *[]){opening},NULL));
}

static BOOL NeedsSkills(int expected,int actual,unsigned retries,int side) {
    return expected>0 && actual>=0 && actual<expected && !(retries & (1u<<side));
}

static GCHandle healthUI[2];
static double playingSince;
static BOOL hasPlayingSince;
static unsigned healthProbeMask;
static void ResetHealthProbes(void) {
    playingSince=0;
    hasPlayingSince=NO;
    healthProbeMask=0;
}

static BOOL NeedsHealthRepair(BOOL barActive,BOOL barParentActive,BOOL statusParentActive) {
    return !barActive || !barParentActive || !statusParentActive;
}

static unsigned HealthProbeStep(double playedSeconds,unsigned probedMask) {
    if (playedSeconds>=0.2 && !(probedMask&1u)) return 1u;
    if (playedSeconds>=0.8 && !(probedMask&2u)) return 2u;
    return 0u;
}

static Object *HealthGO(Object *o) {
    return !o || UnityIsClass(o,"GameObject") ? o : Get(o,"get_gameObject");
}
static BOOL SelfActive(Object *go) { return go && Flag(go,"get_activeSelf"); }
static BOOL HierActive(Object *go) { return go && Flag(go,"get_activeInHierarchy"); }

typedef struct { Object *bar,*go,*parent,*status; } HealthNodes;
static HealthNodes HealthOf(Object *c) {
    Object *bar=FIELD(c,"HealthBar");
    return (HealthNodes){bar,HealthGO(bar),HealthGO(FIELD(bar,"BarParent")),
                         HealthGO(FIELD(bar,"StatusNumberParent"))};
}

static void ShowHealthNode(Object *go) {
    bool on=true;
    if (go && !SelfActive(go)) UnitySetArg(go,"SetActive",&on);
}

static void FillHealth(HealthNodes n,float duration) {
    bool on=true;
    ShowHealthNode(n.go);
    UnitySetArg(n.bar,"ToggleBarParent",&on);
    UnitySetArg(n.bar,"ToggleStatusNumbers",&on);
    ShowHealthNode(n.parent);
    ShowHealthNode(n.status);
    UnitySetArg(n.bar,"RefillHealthBar",&duration);
}

static void ActivateCombat(Object *c,Object *player) {
    Invoke(c,"ActivateCombatUI",1,(void *[]){player});
    HealthNodes n=HealthOf(c);
    if (!SelfActive(n.go)) Invoke(c,"ActivateHealthBar",0,NULL);
    FillHealth(n,1.0f);
}

static NSString *HiddenAncestor(Object *go) {
    if (!SelfActive(go) || HierActive(go)) return nil;
    Object *t=Get(go,"get_transform");
    for (int i=0;t && i<8;i++) {
        t=Get(t,"get_parent");
        Object *a=HealthGO(t);
        if (a && !SelfActive(a)) return UnityManagedString(Get(a,"get_name"));
    }
    return nil;
}

static NSString *HealthSnapshot(Object *c,NSString *side) {
    HealthNodes n=c ? HealthOf(c) : (HealthNodes){0};
    NSString *a=HiddenAncestor(n.go) ?: HiddenAncestor(n.parent) ?: HiddenAncestor(n.status);
    return [NSString stringWithFormat:@"%@ ui=%d/%d barGo=%d/%d barParent=%d/%d statusParent=%d/%d %@Anc=%@",
        side,!!c,HierActive(HealthGO(c)),SelfActive(n.go),HierActive(n.go),
        SelfActive(n.parent),HierActive(n.parent),SelfActive(n.status),HierActive(n.status),side,a ?: @"-"];
}

static void LogHealth(NSString *stage,Object **ui,unsigned mask) {
    if (!BPPDebugLogIsEnabled()) return;
    float scale;
    if (!UnityUnboxFloat(UnityStaticGetter(FindClass("UnityEngine","Time"),"get_timeScale"),&scale)) scale=-1;
    BPPDebugLog(@"replay",[NSString stringWithFormat:@"%@ %@ %@ repairMask=%u timeScale=%g shared=%d",
        stage,HealthSnapshot(ui[0],@"p"),HealthSnapshot(ui[1],@"o"),mask,scale,!!UnityStaticFieldObject(APP,"_sharedVariablesSo")]);
}

static void HealthControllers(Object **ui) {
    ClassInfo *ctrlClass=FindClass("TheBazaar.UI.Components","BoardUIController");
    Object *svc=Service();
    Object *direct[]={FIELD(svc,"playerBoardUI"),FIELD(svc,"opponentBoardUI")};
    for (int i=0;i<2;i++) ui[i]=UnityIsKind(direct[i],ctrlClass) ? direct[i] : NULL;
    if (ui[0] && ui[1]) return;
    Object *fallback[2]={0};
    for (NSValue *v in Components(ctrlClass)) {
        Object *c=v.pointerValue;
        NSString *side=UnityEnumName(FIELD(c,"combatantId"));
        int i=[side isEqual:@"Opponent"] ? 1 : 0;
        if (!ui[i] && (!fallback[i] || UnityIsActiveInHierarchy(c))) fallback[i]=c;
    }
    for (int i=0;i<2;i++) if (!ui[i]) ui[i]=fallback[i];
}

static void ProbeHealth(unsigned bit) {
    Object *ui[2]={Target(healthUI[0]),Target(healthUI[1])};
    unsigned repaired=0;
    for (int i=0;i<2;i++) {
        if (!ui[i] || !Get(ui[i],"get_gameObject")) {
            Drop(&healthUI[i]);
            ui[i]=NULL;
            continue;
        }
        HealthNodes n=HealthOf(ui[i]);
        // Only a closed local node warrants a refill.
        if (!n.bar || !NeedsHealthRepair(!n.go || SelfActive(n.go),!n.parent || SelfActive(n.parent),
                                         !n.status || SelfActive(n.status))) continue;
        FillHealth(n,0.25f);
        repaired|=1u<<i;
    }
    LogHealth(bit==1u ? @"probe1" : @"probe2",ui,repaired);
}

static void Health(BOOL bind) {
    Object *ui[2]={0};
    HealthControllers(ui);
    bool on=true,off=false;
    if (!bind) UnitySetArg(UnityStaticGetter(DATA,"get_PlayerExperienceBar"),"ToggleExperienceBarAndText",&off);
    for (int i=0;i<2;i++) {
        Object *c=ui[i],*player=Live(i),*bar=FIELD(c,"HealthBar");
        if (!c || !player) continue;
        if (bind) {
            Call(Overload(ClassOf(c),"Init",1,0,ClassOf(player)),c,(void *[]){player},NULL);
            Invoke(c,"SetBattlePlayer",1,(void *[]){player});
            Object *config=FIELD(c,"healthBarDividerConfigSO");
            if (config) UnitySetArg(bar,"SetDividerConfig",config);
            Invoke(bar,"Init",1,(void *[]){player});
            if (!i) Static(DATA,"RegisterPlayerHealthBar",1,(void *[]){c});
        } else {
            Invoke(c,"UpdateAllUI",1,(void *[]){player});
            if (!i) Invoke(c,"ShowEmptyPlayerHealthBar",0,NULL);
        }
    }
    if (!bind) {
        Trigger("TryShowEmptyOpponentHealthBar");
        for (int i=0;i<2;i++) {
            Object *player=Live(i);
            Drop(&healthUI[i]);
            if (ui[i]) healthUI[i]=unity.gchandle_new(ui[i],false);
            if (ui[i] && player) ActivateCombat(ui[i],player);
        }
        if (BPPDebugLogIsEnabled()) {
            BPPDebugLog(@"replay",[NSString stringWithFormat:
                @"skills expected=%d/%d proxies=%d/%d retryMask=%u",
                Count(Target(skillLists[0])),Count(Target(skillLists[1])),
                Count(Get(Skills(0),"GetOrderedSkillProxies")),Count(Get(Skills(1),"GetOrderedSkillProxies")),
                retriedSkills]);
        }
    }
    Object *portrait=Target(portraitHandle) ?: UnityStaticGetter(DATA,"get_CurrentEncounterController");
    UnitySetArg(Get(portrait,"get_gameObject"),"SetActive",&on);
    UnitySetArg(portrait,"ShowCard",&on);
    UnitySetArg(Board(),"ToggleOpponentPortrait",&on);
    if (!bind) LogHealth(@"present",ui,0);
}

static BOOL Ready(Object *board) {
    if (!Flag(board,"get_IsInitialized")) return NO;
    const char *checks[]={"get_StorageMoving","get_IsUpdatingBoard","get_IsUpdatingSkillBoard",
                          "get_isUpdatingPresentation","get_IsCarpetUnrolling","HasCardsToReveal"};
    for (unsigned i=0;i<sizeof checks/sizeof *checks;i++) {
        Object *value=Get(board,checks[i]);
        if (!UnityIsClass(value,"Boolean") || UnityUnboxBool(value)) return NO;
    }
    return !Flag(Skills(0),"get_IsUpdatingSkillBoard") && !Flag(Skills(1),"get_IsUpdatingSkillBoard");
}
static BOOL MatchesReplay(Object *state) {
    Object *sequence=Target(saved);
    return sequence && UnityIsKind(state,GAME("ReplayState")) && FIELD(state,"_sequence")==sequence;
}

static BOOL ConflictsWithStartup(Object *state) {
    return UnityIsKind(state,GAME("ReplayState")) ||
           UnityIsKind(state,GAME("PVPCombatState")) || UnityIsKind(state,GAME("RunAppState")) ||
           UnityIsKind(state,GAME("StartRunAppState")) || UnityIsKind(state,GAME("StartTournamentSpectateAppState"));
}

BOOL NREngineReplay(void) {
    Object *state=Current(),*b=Board();
    if (!b || !MatchesReplay(state)) return NO;
    // A native replay may already have started before the next low-frequency poll.
    if (Flag(state,"get_IsReplaying")) return lastPhase==NRFinished && Suppress(b,NO);
    HidePicker();
    Trigger("TryRefillOpponentHealthBar");
    return ToggleBoard(b,false) && Invoke(state,"Replay",0,NULL) && Suppress(b,NO);
}

NRPhase NREngineTick(NRPhase phase,double elapsed,BOOL lowFreq,NSString **failure) {
#define REQUIRE(x,why) do { if (!(x)) { *failure=why; return phase; } } while (0)
    BOOL changed=phase!=lastPhase;
    lastPhase=phase;
    if (changed) {
        lastRecapSeen=-1;
        recapBackMissingSince=-1;
    }
    BOOL playback=phase>=NRStarting && phase<=NRFinished;
    if (playback && !changed && !lowFreq) return phase;
    BOOL inspect=changed || (lowFreq && (elapsed<lastCheck || elapsed-lastCheck>=0.25));
    if (inspect) lastCheck=elapsed;
    Object *state=NULL;
    if (playback || (saved && (inspect || phase>=NRBoard))) {
        state=Current();
        // TryPushState can expose the sequence before its task completes.
        if (MatchesReplay(state)) replayConfirmed=YES;
        else REQUIRE(!playback && !replayConfirmed && !ConflictsWithStartup(state),@"游戏已切换对局或回放序列");
    }
    Object *board=phase>=NRBoard && (!playback || inspect) ? Board() : NULL;
    // Init installs the live run listeners. Bind only once that task has finished.
    if (inspect && phase>=NRActivate) {
        if (board) REQUIRE(Suppress(board,phase==NRFinished),@"无法隔离原生退出委托");
        else {
            nativeControls=(NRControls){0};
            exitEnabledForPlayback=NO;
        }
        if (phase==NRFinished && nativeControls.recap) {
            lastRecapSeen=elapsed;
            if (recapHasBack) recapBackMissingSince=-1;
            else if (recapBackMissingSince<0) recapBackMissingSince=elapsed;
            REQUIRE(recapBackMissingSince<0 || elapsed-recapBackMissingSince<RecapRecoverySeconds,@"战报返回按钮不可用");
        } else if (phase==NRFinished) {
            recapBackMissingSince=-1;
            if (nativeControls.replay && nativeControls.exit) lastRecapSeen=-1;
            if (lastRecapSeen>=0) {
                // RecapBack blocks input and waits for the board to settle.
                double since=elapsed-lastRecapSeen;
                nativeControls.recap=since<1.0 || (since<RecapRecoverySeconds &&
                    (Flag(board,"get_isUpdatingPresentation") ||
                     UnityUnboxBool(UnityStaticGetter(APP,"get_BlockInput"))));
            }
        }
    }
    Object *result=NULL;
    if (pending) {
        Object *task=Target(pending);
        if (!Flag(task,"get_IsCompleted")) return phase;
        BOOL fault=Flag(task,"get_IsFaulted") || Flag(task,"get_IsCanceled");
        if (fault) {
            (void)Get(task,"get_Exception");
            REQUIRE((phase==NRReady && identity.warm) || phase==NRPortrait || phase==NRHealth,@"游戏异步任务失败或已取消");
        } else if (phase==NRInit || phase==NRPortrait || phase==NRHealth) result=Get(task,"get_Result");
        Drop(&pending);
    }
    switch (phase) {
        case NRLoadGame:
            // Only preflight can positively identify the cold, unset lobby.
            REQUIRE(Target(saved) && (UnityIsKind(state,GAME("EmptyState")) || (!state && NRLiveLobby())),
                    @"无法确认大厅状态");
            REQUIRE(BeginIdentity(),@"无法保存大厅对手");
            dirty=YES;
            REQUIRE(Static(DATA,"ResetRunData",0,NULL),@"重置局内数据失败");
            ApplyPlayer(NULL);
            REQUIRE(Await(Scene("LoadScene",NRGameScene)),@"加载游戏场景失败");
            return NRLoadScreen;
        case NRLoadScreen: {
            REQUIRE(NRSceneLoaded(NRGameScene)==NRYes,@"游戏场景未加载");
            NRFlag screen=NRSceneLoaded(NRGameplayLoading);
            REQUIRE(screen!=NRUnknown,@"无法确认过渡场景状态");
            if (screen==NRNo) REQUIRE(Await(Scene("LoadSceneAdditive",NRGameplayLoading)),@"加载过渡场景失败");
            return NRManagers;
        }
        case NRManagers:
            if (!Service()) return phase;
            return NRBoard;
        case NRBoard: {
            REQUIRE(EnsureHandler(),@"初始化开场处理器失败");
            Object *svc=Service();
            if (board && Flag(svc,"get_IsInitialized") &&
                FIELD(svc,"playerBoardUI") && FIELD(svc,"opponentBoardUI")) {
                ApplyPlayer(board);
                return NRReady;
            }
            ApplyPlayer(NULL);
            Object *rm=Target(manager),*builder=New(FindClass("","BoardBuilder"));
            REQUIRE(builder && UnitySetObjectField(rm,"BoardBuilder",builder),@"棋盘构造器不可用");
            REQUIRE(Await(Call(Method(ClassOf(builder),"SetUpBoard",1),builder,
                               (void *[]){FIELD(rm,"_baseBoardReference")},NULL)),@"建板失败");
            return NRInit;
        }
        case NRInit: {
            Object *service=Service();
            REQUIRE(service && UnityIsKind(result,FindClass("","BoardManager")),@"未取得棋盘实例");
            REQUIRE(Await(Call(Method(ClassOf(service),"Init",1),service,(void *[]){result},NULL)),@"初始化游戏服务失败");
            return NRReady;
        }
        case NRReady:
            REQUIRE(EnsureHandler(),@"初始化开场处理器失败");
            if (NRSceneLoaded(NRGameScene)!=NRYes || !Flag(board,"get_IsInitialized") ||
                !Flag(Service(),"get_IsInitialized") || !Handler()) return phase;
            REQUIRE(Await(Scene("SetActiveScene",NRGameScene)),@"切换活动场景失败");
            return NRActivate;
        case NRActivate: {
            REQUIRE(Static(LOADER,"LoadingComplete",0,NULL),@"加载收尾失败");
            NRFlag screen=NRSceneLoaded(NRGameplayLoading);
            REQUIRE(screen!=NRUnknown,@"无法确认过渡场景状态");
            if (screen==NRYes) REQUIRE(Await(Scene("UnloadScene",NRGameplayLoading)),@"卸载过渡场景失败");
            return NRFade;
        }
        case NRFade:
            REQUIRE(Trigger("LoadingScreenFadeOut"),@"解除加载静音失败");
            return NRInject;
        case NRInject:
            REQUIRE(Handler() && Target(processor)==UnityStaticFieldObject(APP,"_messageProcessor") &&
                    Inject(failure),*failure ?: @"开场消息处理或属性初始化失败");
            return NROpening;
        case NROpening:
            REQUIRE(Restore(),@"开场事件、棋盘或技能恢复失败");
            return NRPlayerSkills;
        case NRPlayerSkills: case NROpponentSkills: {
            int side=phase==NROpponentSkills;
            Object *skills=Skills(side);
            if (skills) REQUIRE(Await(Call(Method(ClassOf(skills),"Initialize",1),skills,
                                           (void *[]){Target(skillLists[side])},NULL)),@"技能展示初始化失败");
            return side ? NRPublish : NROpponentSkills;
        }
        case NRPublish: {
            Object *callback=FIELD(Target(processor),"CombatSequenceCreated");
            REQUIRE(callback && Invoke(callback,"Invoke",0,NULL),@"战斗序列通知失败");
            return NRPush;
        }
        case NRPush:
            if (elapsed<0.05) return phase;
            REQUIRE(Await(Call(pushReplay,NULL,NULL,NULL)),@"进入回放状态失败");
            return NRSkin;
        case NRSkin: {
            REQUIRE(replayConfirmed,@"回放状态或序列不匹配");
            REQUIRE(board && ToggleBoard(board,false),@"无法隐藏原生控制");
            HidePicker();
            return LoadOpponentSkin(YES) ? NRPortrait : NRHealth;
        }
        case NRPortrait: {
            if (!result && tryingRecordedSkin && LoadOpponentSkin(NO)) return NRPortrait;
            Object *side=UnityNamedEnum(FindClass("","AnchorSide"),"Opponent");
            Object *kind=UnityNamedEnum(FindClass("","AnchorType"),"Portrait");
            Object *tier=UnityNamedEnum(CORE("ETier"),portraitTier ?: "Bronze");
            Object *anchor=board && side && kind ? Call(Method(ClassOf(board),"GetAnchor",2),board,
                (void *[]){unity.object_unbox(side),unity.object_unbox(kind)},NULL) : NULL;
            bool keep=false;
            if (result && anchor && tier)
                Await(Call(Method(FindClass("","BoardBuilder"),"LoadHeroPortraitAsync",4),NULL,
                    (void *[]){result,unity.object_unbox(tier),anchor,&keep},NULL));
            return NRHealth;
        }
        case NRHealth:
            if (UnityIsKind(result,FindClass("","EncounterController"))) {
                portraitHandle=unity.gchandle_new(result,false);
                bool off=false;
                UnitySetArg(UnityStaticGetter(DATA,"get_CurrentEncounterController"),"ShowCard",&off);
            }
            HidePicker();
            Health(YES);
            quietSince=0;
            retriedSkills=0;
            return NRPresent;
        case NRPresent:
            if (elapsed<0.15 || !Ready(board)) { quietSince=0; return phase; }
            if (!quietSince) { quietSince=elapsed; return phase; }
            if (elapsed-quietSince<0.3) return phase;
            for (int side=0;side<2;side++) {
                Object *skills=Skills(side),*list=Target(skillLists[side]);
                if (!skills || !NeedsSkills(Count(list),Count(Get(skills,"GetOrderedSkillProxies")),
                                            retriedSkills,side)) continue;
                retriedSkills|=1u<<side;
                quietSince=0;
                REQUIRE(Await(Call(Method(ClassOf(skills),"Initialize",1),skills,(void *[]){list},NULL)),
                        @"技能展示补初始化失败");
                return phase;
            }
            ResetHealthProbes();
            Health(NO);
            REQUIRE(NREngineReplay(),@"调用原生回放失败");
            return NRStarting;
        case NRStarting: case NRPlaying: case NRFinished: {
            Object *playing=Get(state,"get_IsReplaying");
            REQUIRE(UnityIsClass(playing,"Boolean"),@"无法读取播放状态");
            // The Unity Replay button starts playback directly, without ReplayAgain.
            if (UnityUnboxBool(playing)) {
                if (phase==NRFinished) REQUIRE(Suppress(board ?: Board(),NO),@"重播控制接管失败");
                if (phase!=NRPlaying) {
                    ResetHealthProbes();
                    playingSince=elapsed;
                    hasPlayingSince=YES;
                } else {
                    if (!hasPlayingSince || elapsed<playingSince) {
                        playingSince=elapsed;
                        hasPlayingSince=YES;
                    }
                    unsigned bit=HealthProbeStep(elapsed-playingSince,healthProbeMask);
                    if (bit) {
                        healthProbeMask|=bit;
                        ProbeHealth(bit);
                    }
                }
                return NRPlaying;
            }
            if (phase==NRPlaying) {
                REQUIRE(ToggleBoard(board ?: Board(),true),@"无法显示原生重播和战报");
                HidePicker();
                return NRFinished;
            }
            return phase;
        }
        default: return phase;
    }
#undef REQUIRE
}

BOOL NREngineLobby(void) { return NRLiveLobby(); }
static void ReleaseIdentity(NRIScope *scope) {
    Drop(&scope->menu.target);
    Drop(&scope->player.target);
    Drop(&scope->opponent.target);
    Drop(&priorOpponent);
}

static BOOL RestoreIdentity(NRIScope owned) {
    // Validate both surviving targets before writing either. A later menu
    // selection is legitimate, but a different run player invalidates cleanup.
    Object *player=owned.player.target ? Live(0) : NULL;
    if (player && !StillOwned(owned.player,player)) return NO;
    Object *menu=owned.menu.target ? MenuSelection() : NULL;
    if (menu) {
        const char *hero=NULL;
        if (!ReadHero(menu,&hero)) return NO;
        if (NRIMatches(owned.menu,menu==Target(owned.menu.target),hero))
            WriteHero(menu,owned.menu.original,YES);
    }
    if (player) {
        WriteHero(player,owned.player.original,NO);
        if (owned.warm) RefreshHero(owned,Board());
    }
    // A global reset could also clear an unreadable or replaced opponent.
    Object *current=NULL;
    if (!ReadSimOpponent(&current)) return NO;
    // Startup may fail on either side of the claim, before publication.
    if (!current || current==Target(priorOpponent)) return YES;
    if (!owned.opponent.target || !StillOwned(owned.opponent,current) ||
        !Static(DATA,"set_SimPvpOpponent",1,(void *[]){NULL}) ||
        !ReadSimOpponent(&current) || current) return NO;
    Static(GAME("CollectionManager"),"UnregisterOpponentCollectibles",0,NULL);
    return YES;
}

NSString *NREngineExit(BOOL failed) {
    if (!dirty) return @"未切场";
    dirty=NO;
    NRIScope owned=NRIConsume(&identity);
    @try {
        // Startup may still be in EmptyState. Once the replay was observed,
        // only its exact non-null sequence authorizes any game-state cleanup.
        Object *state=Current();
        BOOL startup=!replayConfirmed && Target(saved) && UnityIsKind(state,GAME("EmptyState"));
        if ((!startup && !MatchesReplay(state)) || !RestoreIdentity(owned)) {
            // The shared controller may now belong to native post-combat UI.
            Drop(&exitController);
            Drop(&exitActionHandle);
            return @"已切换对局";
        }
    } @finally {
        ReleaseIdentity(&owned);
    }
    DetachContinue();
    Drop(&pending);
    Object *portrait=Target(portraitHandle);
    if (portrait) {
        Hide(portrait);
        Object *go=Get(portrait,"get_gameObject");
        if (go) Static(FindClass("UnityEngine","Object"),"Destroy",1,(void *[]){go});
    }
    Object *proc=Target(processor);
    if (Get(proc,"get_LastCombatSequence")==Target(saved))
        UnitySetArg(proc,"set_LastCombatSequence",Target(previous));
    Object *rm=Target(manager);
    if (failed) {
        Trigger("RunInterrupted");
        Static(APP,"Reset",0,NULL);
        Static(DATA,"ResetRunData",0,NULL);
    }
    if (rm && rm==Registered(FindClass("","RunManager")) && Invoke(rm,"ReturnToMainMenu",0,NULL)) return @"原生返回";
    if (!failed) {
        Trigger("RunInterrupted");
        Static(APP,"Reset",0,NULL);
        Static(DATA,"ResetRunData",0,NULL);
    }
    return Scene("LoadScene",NRLobbyScene) ? @"回退加载大厅" : @"回退失败";
}
void NREngineRelease(void) {
    DetachContinue();
    ResetHealthProbes();
    Drop(&healthUI[0]); Drop(&healthUI[1]);
    lastPhase=NRIdle; lastCheck=0;
    Drop(&pending); Drop(&manager); Drop(&processor); Drop(&saved); Drop(&previous);
    Drop(&portraitHandle); Drop(&skillLists[0]); Drop(&skillLists[1]);
    ReleaseIdentity(&identity);
    identity=(NRIScope){0};
    recordedHero=originalHero=portraitTier=NULL;
    tryingRecordedSkin=NO;
    recordedOpening=nil;
    replayConfirmed=NO;
    pushReplay=NULL;
    dirty=NO;
}
