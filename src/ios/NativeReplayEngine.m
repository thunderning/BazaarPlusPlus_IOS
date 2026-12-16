#import "NativeReplayEngine.h"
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
static BOOL dirty;
static double quietSince;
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
    if (!Handler()) {
        Object *shared=UnityStaticFieldObject(APP,"_sharedVariablesSo");
        if (!shared) shared=FIELD(UnityStaticGetter(GAME("GameInstance"),"get_Instance"),"_sharedVariablesSo");
        if (!UnityIsKind(shared,GAME("SharedVariablesSO")) ||
            !Static(APP,"Initialize",2,(void *[]){shared,proc})) return NO;
    }
    return UnityIsKind(Handler(),GAME("GameSimHandler")) &&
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
BOOL NREnginePrepare(Object *sequence) {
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
static BOOL Suppress(Object *board) {
    Object *c=FIELD(board,"boardRecapReplayButtonsController");
    bool off=false;
    if (c) {
        const char *events[]={"ContinueClicked","ExitClicked","ReplayClicked","RecapClicked","BackClicked"};
        for (unsigned i=0;i<5;i++)
            if (FIELD(c,events[i]) && !UnitySetObjectField(c,events[i],NULL)) return NO;
        Object *shown=Get(c,"get_ShownContinue");
        if (shown) UnitySetArg(shown,"set_interactable",&off);
        const char *buttons[]={"ContinueButton","ReplayButton","RecapButton","BackButton"};
        for (unsigned i=0;i<4;i++) {
            Object *button=FIELD(c,buttons[i]);
            if (Flag(button,"get_interactable")) UnitySetArg(button,"set_interactable",&off);
            Hide(button);
        }
    }
    DisableExit(Get(board,"get_ActiveBoardButtons"));
    DisableExit(FIELD(board,"defaultCombatBoardButtons"));
    DisableExit(FIELD(board,"defaultMerchantBoardButtons"));
    return YES;
}
static BOOL ToggleBoard(Object *board) {
    bool off=false,on=true;
    for (NSValue *v in Components(GAME("BoardButtonsManager"))) DisableExit(v.pointerValue);
    return Invoke(board,"ShowReplayAndRecapButtons",2,(void *[]){&off,&on}) && Suppress(board);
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

static BOOL Inject(void) {
    Object *p=Target(processor),*seq=Target(saved),*msg=FIELD(seq,"SpawnMessage");
    Object *sim=FIELD(msg,"<Data>k__BackingField");
    if (!Normalize(sim) || !Normalize(FIELD(FIELD(seq,"DespawnMessage"),"<Data>k__BackingField"))) return NO;
    if (!Invoke(p,"set_LastCombatSequence",1,(void *[]){seq})) return NO;
    const MethodInfo *handle=Overload(ClassOf(p),"Handle",1,0,ClassOf(msg));
    if (!UnityUnboxBool(Call(handle,p,(void *[]){msg},NULL)) ||
        !Static(DATA,"UpdateFromGameSimAsync",1,(void *[]){msg})) return NO;
    Object *idString=Get(msg,"get_MessageId");
    if (idString && UnityIsClass(idString,"String") && unity.string_length(idString)) {
        Object *handled=FIELD(Handler(),"_handledMessages");
        if (!UnityUnboxBool(Call(Method(ClassOf(handled),"Contains",1),handled,(void *[]){idString},NULL)) &&
            !Invoke(handled,"Add",1,(void *[]){idString})) return NO;
    }
    return YES;
}

// Stage 1 has no separate hand manifest. Reconstruct from the saved spawn
// records and card deltas with the game's own owner/container logic.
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
        for (int i=0,n=Count(skills);i<n;i++) {
            Object *card=CollectionItem(skills,i);
            if (card && !Invoke(list,"Add",1,(void *[]){card})) return NO;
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

static void Health(BOOL bind) {
    Object *ui[2]={0};
    for (NSValue *v in Components(FindClass("TheBazaar.UI.Components","BoardUIController"))) {
        Object *c=v.pointerValue;
        NSString *side=UnityEnumName(FIELD(c,"combatantId"));
        int i=[side isEqual:@"Opponent"] ? 1 : 0;
        if (!ui[i] || UnityIsActiveInHierarchy(c)) ui[i]=c;
    }
    bool on=true,off=false;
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
            UnitySetArg(bar,"ToggleBarParent",&on);
            UnitySetArg(bar,"ToggleStatusNumbers",&on);
            float duration=1;
            UnitySetArg(bar,"RefillHealthBar",&duration);
        }
    }
    if (!bind) {
        Object *xp=UnityStaticGetter(DATA,"get_PlayerExperienceBar");
        UnitySetArg(xp,"ToggleExperienceBarAndText",&off);
        Trigger("TryShowEmptyOpponentHealthBar");
    }
    Object *portrait=Target(portraitHandle) ?: UnityStaticGetter(DATA,"get_CurrentEncounterController");
    if (!portrait && bind) Invoke(Board(),"ShowPlayerPortraitInOpponentSocket",0,NULL);
    UnitySetArg(Get(portrait,"get_gameObject"),"SetActive",&on);
    UnitySetArg(portrait,"ShowCard",&on);
    UnitySetArg(Board(),"ToggleOpponentPortrait",&on);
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
BOOL NREngineReplay(void) {
    Object *state=Current(),*b=Board();
    if (!b || !UnityIsKind(state,GAME("ReplayState")) || Flag(state,"get_IsReplaying")) return NO;
    HidePicker();
    Trigger("TryRefillOpponentHealthBar");
    return ToggleBoard(b) && Invoke(state,"Replay",0,NULL) && Suppress(b);
}

NRPhase NREngineTick(NRPhase phase,double elapsed,NSString **failure) {
#define REQUIRE(x,why) do { if (!(x)) { *failure=why; return phase; } } while (0)
    Object *board=phase>=NRBoard ? Board() : NULL;
    if (board) REQUIRE(Suppress(board),@"无法禁用战后按钮");
    Object *result=NULL;
    if (pending) {
        Object *task=Target(pending);
        if (!Flag(task,"get_IsCompleted")) return phase;
        BOOL fault=Flag(task,"get_IsFaulted") || Flag(task,"get_IsCanceled");
        if (fault) {
            (void)Get(task,"get_Exception");
            REQUIRE(phase==NRPortrait || phase==NRHealth,@"游戏异步任务失败或已取消");
        } else if (phase==NRInit || phase==NRPortrait || phase==NRHealth) result=Get(task,"get_Result");
        Drop(&pending);
    }
    switch (phase) {
        case NRLoadGame:
            dirty=YES;
            REQUIRE(Static(DATA,"ResetRunData",0,NULL),@"重置局内数据失败");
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
            if (board && Flag(Service(),"get_IsInitialized")) return NRReady;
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
                    Inject(),@"开场消息处理或属性初始化失败");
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
            REQUIRE(UnityIsKind(Current(),GAME("ReplayState")) && FIELD(Current(),"_sequence")==Target(saved),
                    @"回放状态或序列不匹配");
            REQUIRE(board && ToggleBoard(board),@"无法隐藏原生控制");
            HidePicker();
            Object *hero=Get(UnityStaticGetter(DATA,"get_SimPvpOpponent"),"get_Hero") ?: Get(Live(1),"get_Hero");
            Object *collection=Registered(GAME("CollectionManager"));
            if (collection && hero && ![UnityEnumName(hero) isEqual:@"Common"] &&
                Await(Call(Method(ClassOf(collection),"GetEquippedHeroSkin",1),collection,
                           (void *[]){unity.object_unbox(hero)},NULL))) return NRPortrait;
            return NRHealth;
        }
        case NRPortrait: {
            Object *side=UnityNamedEnum(FindClass("","AnchorSide"),"Opponent");
            Object *kind=UnityNamedEnum(FindClass("","AnchorType"),"Portrait");
            Object *tier=UnityNamedEnum(CORE("ETier"),"Bronze");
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
            return NRPresent;
        case NRPresent:
            if (elapsed<0.15 || !Ready(board)) { quietSince=0; return phase; }
            if (!quietSince) { quietSince=elapsed; Health(NO); return phase; }
            if (elapsed-quietSince<0.3) return phase;
            REQUIRE(NREngineReplay(),@"调用原生回放失败");
            return NRStarting;
        case NRStarting: case NRPlaying: case NRFinished: {
            Object *state=Current();
            REQUIRE(UnityIsKind(state,GAME("ReplayState")),@"已离开回放状态");
            Object *playing=Get(state,"get_IsReplaying");
            REQUIRE(UnityIsClass(playing,"Boolean"),@"无法读取播放状态");
            if (UnityUnboxBool(playing)) return NRPlaying;
            if (phase==NRPlaying) {
                REQUIRE(ToggleBoard(board),@"无法关闭原生继续按钮");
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
NSString *NREngineExit(BOOL failed) {
    Drop(&pending);
    if (!dirty) return @"未切场";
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
    Drop(&pending); Drop(&manager); Drop(&processor); Drop(&saved); Drop(&previous);
    Drop(&portraitHandle); Drop(&skillLists[0]); Drop(&skillLists[1]);
    pushReplay=NULL;
    dirty=NO;
}
