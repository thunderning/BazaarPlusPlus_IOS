// Exercise the real per-frame driver with a small managed runtime boundary.
// Single translation unit so the fixture can seed pending Tasks and GC roots.
#import <Foundation/Foundation.h>
#ifdef GNUSTEP
#define Method BPPTestMethod
#endif
#import "NativeReplayEngine.m"
#include <assert.h>
#include <string.h>

struct Il2CppObject { const char *kind; };
static Object board={"BoardManager"},controller={"BoardRecapReplayButtonsController"},
    state={"ReplayState"},service={"GameServiceManager"},buttons={"BoardButtonsManager"},
    exitButton={"ExitButton"},continueButton={"Button"},replayButton={"Button"},done={"Boolean"},off={"Boolean"},
    recapButton={"Button"},recapObject={"GameObject"},recapHint={"RecapReplayButtonController"},
    task={"Task"},rm={"RunManager"},handler={"GameSimHandler"},token={"CancellationToken"};
static BOOL hintEnabled=YES,hintVisible,hintInterceptsTouches;
static int hintDisables;
static BOOL recap,backShown,closingRecap,playing,blocked,completed,faulted,reset,returnedToMenu,loadedMenu;
static BOOL replayShown,nativeReplayVisible=YES,nativeExitVisible=YES,hasReplayListener=YES;
static int shows,roots,reads,bindings,writes,searches,boardReads;
static Object action={"Action"},*continueAction,*exitAction;
static BOOL activeButton=YES,interactable=YES,exitEnabled=YES,exitVisible=YES,failAction,failBind;
static uintptr_t callbackToken;
static void (*tap)(uintptr_t,const MethodInfo *);
Object *UnityCreateSessionAction(uintptr_t key,void (*callback)(uintptr_t,const MethodInfo *)) {
    callbackToken=key;
    tap=callback;
    return failAction ? NULL : &action;
}
static Object playerUI={"BoardUIController"},opponentUI={"BoardUIController"},emptyEvent={"Event"};
static Object playerBar={"HealthBarController"},playerGo={"GameObject"};
static int healthAlloc,healthFree,repairs;
static BOOL playerUIDestroyed;
static NSMutableArray *healthTrace;
static GCHandle RootObject(Object *o,bool pinned) {
    if (o==&playerUI || o==&opponentUI) healthAlloc++;
    else if (o!=&task) roots++;
    return (GCHandle)o;
}
static Object player={"Player"},hand={"Hand"},container={"SocketedContainer"},skills={"List"},
    item={"ItemCard"},skill={"SkillCard"},updates={"Dictionary"},update={"SimUpdateCard"},
    stats={"Stats"},attrs={"Attributes"},optional={"Nullable"},enumBox={"Enum"},tags={"HashSet"};
static int created,placed,added,owners,unlocked,updated,tagged,level,damage,section,socketSet,tier,enchant,sizeSet;
static Object *String(const char *s) { return (Object *)s; }
static ClassInfo *FromType(const Type *t) { return (ClassInfo *)t; }
static const Type *Param(const MethodInfo *m,uint32_t index) {
    if (!strcmp((const char *)m,"SetHero") && index==1) return (const Type *)"Boolean";
    return (const Type *)(!strcmp((const char *)m,"set_Tags") ? "HashSet" : "Nullable");
}
static Object *Allocate(ClassInfo *k) { return !strcmp((const char *)k,"HashSet") ? &tags : &optional; }
static int calls,disabled,hidden,initializations;
static BOOL liveLobby,handlerReady,sharedReady;
static Object *servicePlayer,*serviceOpponent;
static int boardSetups,serviceInits;
static Object mak={"EHero"},jules={"EHero"},menuChoice={"MenuSelection"},simOpponent={"SimPvpOpponent"};
static Object *runHero,*menuHero,*liveOpponent;
static Object common={"EHero"},replacement={"SimPvpOpponent"},emptyState={"EmptyState"};
static Object recording={"CombatSequenceMessages"},otherRecording={"CombatSequenceMessages"};
static Object *currentState=&state,*currentSequence=&recording;
static BOOL missingOpponentGetter,missingHeroGetter,throwApply,hasApply,appReset;
static Object *unreadableHero;
static int applyCalls;
static int refreshes,unregisters,opponentReads,failRead,opponentWrites;
static bool ReferenceType(ClassInfo *k) { return false; }
static bool ClassReady(const ClassInfo *k) { return true; }
static uint32_t StaticFlags(const MethodInfo *m,uint32_t *flags) { return 0x10; }
static Object proc={"NetMessageProcessor"},shared={"SharedVariablesSO"},instance={"GameInstance"};
bool NRLiveLobby(void) { return liveLobby; }
NRFlag NRSceneLoaded(int sceneID) { return sceneID==NRGameScene ? NRYes : NRNo; }
static ClassInfo *ObjectClass(Object *obj) { return (ClassInfo *)obj->kind; }
static Object *Unroot(GCHandle h) { return (Object *)h; }
static void Free(GCHandle h) {
    if ((Object *)h==&playerUI || (Object *)h==&opponentUI) healthFree++;
    if ((Object *)h==&controller || (Object *)h==&action) roots--;
}
static Object *TypeObjectStub(const Type *t) {
    return !strcmp((const char *)t,recapHint.kind) ? &recapHint : &rm;
}
static const Type *ClassType(ClassInfo *k) { return (const Type *)k; }
static void *Unbox(Object *o) { return o; }
UnityApi unity={.class_is_valuetype=ReferenceType,.class_is_inited=ClassReady,.method_get_flags=StaticFlags,
    .gchandle_new=RootObject,.string_new=String,.object_new=Allocate,.method_get_param=Param,.class_from_type=FromType,.type_get_object=TypeObjectStub,.class_get_type=ClassType,.object_get_class=ObjectClass,.gchandle_get_target=Unroot,.gchandle_free=Free,.object_unbox=Unbox};
ClassInfo *FindClass(const char *ns,const char *name) { return (ClassInfo *)name; }
BOOL UnityIsClass(Object *o,const char *name) { return o && !strcmp(o->kind,name); }
BOOL UnityIsKind(Object *o,ClassInfo *k) { return k && UnityIsClass(o,(const char *)k); }
BOOL UnityUnboxBool(Object *value) { return value==&done; }
Object *BPPCombatBoard(NSTimeInterval now) { boardReads++; return &board; }
Object *BPPCombatGameService(NSTimeInterval now) { return &service; }
Object *UnityStaticGetter(ClassInfo *k,const char *method) {
    if ((healthTrace || runHero) && !strcmp(method,"get_Run")) return &rm;
    if (!strcmp(method,"get_CurrentState")) { reads++; return currentState; }
    if (!strcmp(method,"get_BlockInput")) return closingRecap ? &done : &off;
    return !strcmp(method,"get_Instance") ? &instance : NULL;
}
Object *UnityStaticFieldObject(ClassInfo *k,const char *field) {
    if (!strcmp(field,"MenuSelection") && menuHero) return &menuChoice;
    if (!strcmp(field,"_sharedVariablesSo")) return sharedReady ? &shared : NULL;
    if (!strcmp(field,"TryShowEmptyOpponentHealthBar")) return &emptyEvent;
    return !strcmp(field,"_serviceMap") ? &rm : !strcmp(field,"_gameSimHandler") && handlerReady ? &handler : !strcmp(field,"_messageProcessor") && handlerReady ? &proc : NULL; }
static Object health={"HealthBarController"},healthGo={"GameObject"};
BOOL UnityUnboxFloat(Object *value,float *out) { return NO; }
NSString *UnityManagedString(Object *value) { return nil; }
Object *UnityFieldObject(Object *o,const char *field) {
    if (o==&recording && !strcmp(field,"CurrentState")) return &state;
    if (o==&state && !strcmp(field,"PvpOpponent")) return &simOpponent;
    if (o==&state && !strcmp(field,"_sequence")) return currentSequence;
    if (o==&service && !strcmp(field,"playerBoardUI")) return servicePlayer;
    if (o==&service && !strcmp(field,"opponentBoardUI")) return serviceOpponent;
    assert(!playerUIDestroyed || o!=&playerUI);
    if (o==&opponentUI && !strcmp(field,"combatantId")) return &enumBox;
    if (o==&playerUI && !strcmp(field,"HealthBar")) return &playerBar;
    if ((o==&controller || o==&opponentUI) && !strcmp(field,"HealthBar")) return &health;
    if (o==&instance && !strcmp(field,"_sharedVariablesSo")) return &shared;
    if (o==&board && !strcmp(field,"boardRecapReplayButtonsController")) return &controller;
    if (o==&controller && !strcmp(field,"ContinueClicked")) return continueAction;
    if (o==&controller && !strcmp(field,"ExitClicked")) return exitAction;
    if (o==&controller && !strcmp(field,"ReplayClicked")) return hasReplayListener ? &handler : NULL;
    if (o==&controller && (!strcmp(field,"RecapClicked") || !strcmp(field,"BackClicked"))) return &handler;
    if (o==&controller && (!strcmp(field,"ReplayButton") || !strcmp(field,"BackButton"))) return &done;
    if (o==&controller && !strcmp(field,"RecapButton")) return &recapButton;
    if (o==&controller && !strcmp(field,"ContinueButton")) return &continueButton;
    if (o==&buttons && !strcmp(field,"exitButton")) return &exitButton;
    return NULL;
}
BOOL UnitySetObjectField(Object *o,const char *name,Object *value) {
    if (o==&rm && !strcmp(name,"BoardBuilder")) return value!=NULL;
    assert(o==&controller && (!value || value==&action));
    assert(!strcmp(name,"ContinueClicked") || !strcmp(name,"ExitClicked"));
    bindings++;
    if (blocked || (failBind && value && !strcmp(name,"ExitClicked"))) return NO;
    if (!strcmp(name,"ContinueClicked")) continueAction=value;
    else exitAction=value;
    return YES;
}
BOOL BPPDebugLogIsEnabled(void) { return NO; }
void BPPDebugLog(NSString *tag,NSString *message) { abort(); }
static int activated,fallback;
static BOOL activeBar;
Object *Get(Object *o,const char *method) {
    if (o==&rm && runHero && !strcmp(method,"get_Player")) return &player;
    if (!strcmp(method,"get_Hero")) {
        if (o==unreadableHero) return NULL;
        if (o==&player) return runHero;
        if (o==&menuChoice) return menuHero;
        if (o==&simOpponent || o==&replacement) return &jules;
    }
    if (o==&simOpponent && !strcmp(method,"get_PlayerLoadout")) return &optional;
    if (!strcmp(method,"get_IsHealthBarActive")) return &done;
    if (healthTrace && o==&rm && (!strcmp(method,"get_Player") || !strcmp(method,"get_Opponent"))) return &player;
    if (o==&playerUI && !strcmp(method,"get_gameObject")) return playerUIDestroyed ? NULL : &playerGo;
    if (o==&opponentUI && !strcmp(method,"get_gameObject")) return &healthGo;
    if (o==&playerBar && !strcmp(method,"get_gameObject")) return &playerGo;
    if (o==&playerGo && !strcmp(method,"get_activeSelf")) return &done;
    if (o==&health && !strcmp(method,"get_gameObject")) return &healthGo;
    if (o==&healthGo && !strcmp(method,"get_activeSelf")) return activeBar ? &done : &off;
    if (!o) return NULL;
    if (o==&player && !strcmp(method,"get_Hand")) return &hand;
    if (o==&hand && !strcmp(method,"get_Container")) return &container;
    if (o==&player && !strcmp(method,"get_Skills")) return &skills;
    if (!strcmp(method,"get_Attributes")) return o==&player ? &stats : &attrs;
    if (o==&service && !strcmp(method,"get_IsInitialized")) return &done;
    if (o==&task && !strcmp(method,"get_Result")) return &board;
    if (o==&task && !strcmp(method,"get_IsCompleted")) return completed ? &done : &off;
    if (o==&task && !strcmp(method,"get_IsFaulted")) return faulted ? &done : &off;
    if (o==&state && !strcmp(method,"get_IsReplaying")) return playing ? &done : &off;
    if (o==&board && !strcmp(method,"get_ActiveBoardButtons")) return &buttons;
    if (o==&board && !strcmp(method,"get_IsRecapViewOpen")) return recap ? &done : &off;
    if (o==&controller && !strcmp(method,"get_ShownBack") && backShown) return &done;
    if (o==&controller && !strcmp(method,"get_ShownContinue")) return &continueButton;
    if (o==&controller && !strcmp(method,"get_ShownReplay")) return replayShown && !recap && nativeReplayVisible ? &replayButton : NULL;
    if (o==&recapButton && !strcmp(method,"get_gameObject")) return &recapObject;
    if (o==&recapButton && (!strcmp(method,"get_isActiveAndEnabled") || !strcmp(method,"IsInteractable"))) return &done;
    if (o==&recapHint && !strcmp(method,"get_enabled")) return hintEnabled ? &done : &off;
    if (o==&replayButton && !strcmp(method,"get_isActiveAndEnabled")) return nativeReplayVisible ? &done : &off;
    if (o==&replayButton && !strcmp(method,"IsInteractable")) return &done;
    if (o==&continueButton && !strcmp(method,"get_isActiveAndEnabled")) return activeButton && nativeExitVisible ? &done : &off;
    if (o==&continueButton && !strcmp(method,"IsInteractable")) return interactable ? &done : &off;
    if (o==&done && (!strcmp(method,"get_interactable") ||
                    !strcmp(method,"get_isActiveAndEnabled") || !strcmp(method,"IsInteractable"))) return &done;
    if (o==&continueButton && !strcmp(method,"get_gameObject")) return o;
    if (o==&continueButton && !strcmp(method,"get_activeSelf")) return activeButton ? &done : &off;
    if (o==&continueButton && !strcmp(method,"get_interactable")) return interactable ? &done : &off;
    if (o==&exitButton && !strcmp(method,"get_IsEnabled")) return exitEnabled ? &done : &off;
    if (o==&exitButton && !strcmp(method,"get_gameObject")) return &exitButton;
    if (o==&exitButton && !strcmp(method,"get_activeSelf")) return exitVisible ? &done : &off;
    return NULL;
}
void UnitySetArg(Object *o,const char *method,void *arg) {
    if (o==&health || o==&playerBar) {
        if (healthTrace) [healthTrace addObject:@(method)];
        if (!strcmp(method,"RefillHealthBar")) {
            if (healthTrace) assert(*(float *)arg==1.0f);
            else if (*(float *)arg==0.25f) repairs++;
        }
    }
    if (o==&healthGo && !strcmp(method,"SetActive")) activeBar=*(bool *)arg;
    assert(o!=&done);
    assert(o!=&recapButton && o!=&recapObject);
    if (o==&recapHint) {
        assert(!strcmp(method,"set_enabled") && !*(bool *)arg && hintEnabled);
        hintDisables++;
        hintEnabled=hintVisible=hintInterceptsTouches=NO;
    }
    if (o==&exitButton) { assert(!*(bool *)arg); hidden++; exitVisible=NO; }
    if (o==&continueButton) {
        writes++;
        if (!strcmp(method,"SetActive")) activeButton=*(bool *)arg;
        else if (!strcmp(method,"set_interactable")) interactable=*(bool *)arg;
        else abort();
    }
}
static BOOL missingBoardToggle;
static int controllerTransitions;
const MethodInfo *Method(ClassInfo *k,const char *name,int arity) {
    if (missingOpponentGetter && !strcmp(name,"get_SimPvpOpponent")) return NULL;
    if (missingHeroGetter && !strcmp(name,"get_Hero")) return NULL;
    if (!strcmp(name,"Trigger") && arity==1) return NULL;
    if (missingBoardToggle && !strcmp(name,"ShowReplayAndRecapButtons") && arity==2) return NULL;
    return k ? (const MethodInfo *)name : NULL;
}
Object *Call(const MethodInfo *m,void *o,void **args,BOOL *ok) {
    if (ok) *ok=m!=NULL;
    if (!m) return NULL;
    const char *name=(const char *)m;
    if (o==&playerUI || o==&opponentUI) [healthTrace addObject:@(name)];
    if (o==&emptyEvent && !strcmp(name,"Trigger")) [healthTrace addObject:@"TryShowEmptyOpponentHealthBar"];
    if (!strcmp(name,"ActivateCombatUI")) { activated++; return NULL; }
    if (!strcmp(name,"ActivateHealthBar")) { fallback++; return NULL; }
    if (!strcmp(name,"GetComponent")) {
        assert(o==&recapObject && args[0]==&recapHint);
        return &recapHint;
    }
    if (!strcmp(name,"SetHero")) { assert(!*(bool *)args[1]); menuHero=args[0]; }
    if (!strcmp(name,"set_Hero")) runHero=args[0];
    if (!strcmp(name,"RefreshPlayerPortraitAsync")) { refreshes++; return &task; }
    if (!strcmp(name,"get_Hero")) {
        assert(ok && o);
        if (o==unreadableHero) { *ok=NO; return NULL; }
        return Get(o,name);
    }
    if (!strcmp(name,"ApplySimPvpOpponent")) {
        assert((throwApply || hasApply) && args[0]==&simOpponent);
        applyCalls++;
        if (throwApply) { if (ok) *ok=NO; }
        else liveOpponent=args[0];
        return NULL;
    }
    if (!strcmp(name,"get_SimPvpOpponent")) {
        assert(ok);
        if (++opponentReads==failRead) { *ok=NO; return NULL; }
        return liveOpponent;
    }
    if (!strcmp(name,"set_SimPvpOpponent")) {
        if (!args[0]) assert(!identity.opponent.target && !identity.player.target && !dirty);
        opponentWrites++;
        liveOpponent=args[0];
    }
    if (!strcmp(name,"UnregisterOpponentCollectibles")) { assert(!liveOpponent); unregisters++; }
    if (!strcmp(name,"GetOrCreateCard")) {
        created++;
        assert(!strcmp(args[1],"43038b47-ca68-440a-aec8-b32f7da96cf6"));
        return !strcmp(args[0],"i") ? &item : &skill;
    }
    if (o==&updates && !strcmp(name,"TryGetValue")) {
        if (strcmp(args[0],"i")) return &off;
        *(Object **)args[1]=&update;
        return &done;
    }
    if (!strcmp(name,"Update")) { assert(args[0]==&item && args[1]==&update && !*(bool *)args[2]); updated++; }
    if (!strcmp(name,"set_Owner")) { assert(args[0]==&player); owners++; }
    if (!strcmp(name,"set_Item") && o==&attrs) { assert(updated); damage=*(int *)args[1]; }
    if (!strcmp(name,"set_Item") && o==&stats) level=*(int *)args[1];
    if (!strcmp(name,"set_Section")) section++;
    if (!strcmp(name,"set_LeftSocketId")) socketSet++;
    if (!strcmp(name,"set_Size")) sizeSet++;
    if (!strcmp(name,"set_Tier")) tier++;
    if (!strcmp(name,"set_Enchantment")) enchant++;
    if (!strcmp(name,"set_Tags")) { assert(args[0]==&tags); tagged++; }
    if (!strcmp(name,"UnlockAllSockets") && o==&container) unlocked++;
    if (!strcmp(name,"GetAtSocket")) return placed ? &item : NULL;
    if (!strcmp(name,"TryAddToContainer")) { assert(unlocked && args[0]==&item); placed++; return &done; }
    if (o==&skills && !strcmp(name,"Add")) { assert(args[0]==&skill); added++; }
    if (o==&controller && (!strcmp(name,"Show") || !strcmp(name,"Disappear"))) {
        assert(missingBoardToggle);
        controllerTransitions++;
        replayShown=!strcmp(name,"Show");
        if (replayShown) shows++;
    }
    if (!strcmp(name,"ShowReplayAndRecapButtons")) {
        assert(*(bool *)args[0] != *(bool *)args[1]);
        replayShown=*(bool *)args[0];
        if (replayShown) shows++;
    }
    if (!strcmp(name,"Initialize")) {
        assert(!o && args[0]==&shared && args[1]==&proc);
        initializations++; handlerReady=sharedReady=YES;
    }
    if (!strcmp(name,"SetUpBoard")) {
        assert(sharedReady && handlerReady);
        boardSetups++;
        return &task;
    }
    if (o==&service && !strcmp(name,"Init")) {
        assert(sharedReady && boardSetups==1 && args[0]==&board);
        serviceInits++;
        return &task;
    }
    if (!strcmp(name,"get_Item")) return &rm;
    if (!strcmp(name,"Replay")) { assert(continueAction==&action && exitAction==&action); calls++; continueAction=&handler; }
    if (!strcmp(name,"DisableButton")) { disabled++; exitEnabled=NO; }
    if (!strcmp(name,"Reset")) appReset=YES;
    if (!strcmp(name,"ResetRunData")) reset=YES;
    if (!strcmp(name,"ReturnToMainMenu")) returnedToMenu=YES;
    if (!strcmp(name,"get_None")) return &token;
    if (!strcmp(name,"LoadScene")) { assert(*(int *)args[0]==NRLobbyScene && NRLobbyScene==2); loadedMenu=YES; return &task; }
    return NULL;
}
const MethodInfo *Overload(ClassInfo *c,const char *n,int count,unsigned i,ClassInfo *k) {
    if ((throwApply || hasApply) && !strcmp(n,"ApplySimPvpOpponent")) return (const MethodInfo *)n;
    if (!strcmp(n,"SetHero") || !strcmp(n,"set_Hero") || !strcmp(n,"RefreshPlayerPortraitAsync"))
        return (const MethodInfo *)n;
    if (!strcmp(n,"FindObjectsByType")) {
        searches++;
        if (healthTrace) return (const MethodInfo *)n;
    }
    if (!strcmp(n,"GetComponent") && !strcmp((const char *)c,recapObject.kind) &&
        count==1 && i==0 && !strcmp((const char *)k,"Type")) return (const MethodInfo *)n;
    return NULL;
}
Object *UnityNamedEnum(ClassInfo *k,const char *s) {
    if (!strcmp(s,"Common")) return &common;
    if (!strcmp(s,"Mak")) return &mak;
    if (!strcmp(s,"Jules")) return &jules;
    return &enumBox;
}
NSString *UnityEnumName(Object *v) {
    if (v==&common) return @"Common";
    if (v==&mak) return @"Mak";
    if (v==&jules) return @"Jules";
    return healthTrace && v==&enumBox ? @"Opponent" : nil;
}
BOOL UnityUnboxInt32(Object *v,int32_t *out) { return NO; }
BOOL UnityIsActiveInHierarchy(Object *c) { return NO; }
NSArray *UnityObjectsInList(Object *o,ClassInfo *k) {
    if (healthTrace && !strcmp((const char *)k,"BoardUIController"))
        return @[[NSValue valueWithPointer:&playerUI],[NSValue valueWithPointer:&opponentUI]];
    return nil;
}
BOOL UnityHasGCWriteBarrier(void) { return NO; }
void UnityGCWriteBarrierSet(Object *o,void **slot,void *v) { abort(); }

static void HotFrames(NRPhase phase,double start) {
    NSString *failure=nil;
    reads=bindings=writes=searches=boardReads=hidden=disabled=0;
    for (int i=1;i<=120;i++)
        assert(NREngineTick(phase,start+i/60.,i%6==0,&failure)==phase && !failure);
    assert(reads==20 && boardReads<=8 && !bindings && !writes && !searches && !hidden && !disabled);
    printf("phase %d, 120 frames, %d state reads, %d board checks, zero writes/searches\n",phase,reads,boardReads);
}

static void EnterRecapPointer(void) {
    if (hintEnabled && CanTap(&recapButton)) hintVisible=hintInterceptsTouches=YES;
}

static void AssertNoRecapHint(void) {
    EnterRecapPointer();
    assert(!hintVisible && !hintInterceptsTouches);
    assert(CanTap(FIELD(&controller,"RecapButton")) && FIELD(&controller,"RecapClicked"));
}

static void RecapFrames(double start,int frames) {
    NSString *failure=nil;
    for (int i=0;i<frames;i++) {
        assert(NREngineTick(NRFinished,start+i/60.,i%6==0,&failure)==NRFinished && !failure);
        NRControls controls=NRFallbackControls(NRFinished,NREngineControls());
        assert(!controls.replay && !controls.exit);
        AssertNoRecapHint();
    }
}

static void StartOwnedReplay(void) {
    saved=(GCHandle)&recording;
    manager=(GCHandle)&rm;
    dirty=YES;
    currentState=&state;
    liveOpponent=&simOpponent;
    opponentReads=failRead=opponentWrites=unregisters=0;
    appReset=reset=returnedToMenu=loadedMenu=NO;
    assert(Claim(&identity.opponent,&simOpponent,NULL,"Jules"));
}

static void AssertSafeExit(void) {
    Object *before=liveOpponent;
    NREngineExit(YES);
    assert(!dirty && !priorOpponent && !identity.opponent.target && !identity.player.target);
    NREngineExit(NO);
    NREngineRelease();
    assert(!appReset && !reset && !returnedToMenu && !loadedMenu);
    assert(liveOpponent==before && !opponentWrites && !unregisters);
}

static void TestLobbyOpponent(void) {
    Object prior={"SimPvpOpponent"};
    for (int i=0;i<6;i++) {
        saved=(GCHandle)&recording;
        manager=(GCHandle)&rm;
        currentState=&emptyState;
        dirty=YES;
        liveOpponent=&prior;
        returnedToMenu=loadedMenu=reset=appReset=NO;
        opponentWrites=unregisters=failRead=opponentReads=0;
        runHero=menuHero=&mak;
        recordedOpening=@{@"player":@{@"hero":@"Jules"}};
        assert(BeginIdentity() && Target(priorOpponent)==&prior);
        ApplyPlayer(i==1 ? &board : NULL);
        assert(identity.warm==(i==1));
        if (i==4) {
            liveOpponent=&replacement;
            assert(!PrepareOpponent(&recording));
            AssertSafeExit();
            continue;
        }
        if (i!=2) {
            assert(PrepareOpponent(&recording));
            assert(Target(identity.opponent.target)==&simOpponent && liveOpponent==&prior);
        }
        if (i==5) {
            liveOpponent=&replacement;
            ApplyOpponent();
            AssertSafeExit();
            continue;
        }
        if (i<2) {
            // Cold board uses the legacy setter, warm board the managed Apply.
            hasApply=i==1;
            applyCalls=0;
            ApplyOpponent();
            hasApply=NO;
            assert(liveOpponent==&simOpponent && opponentWrites==1-i && applyCalls==i);
            currentState=&state;
        }
        assert([NREngineExit(i>=2) isEqual:@"原生返回"] && returnedToMenu && !loadedMenu);
        assert(runHero==&mak && menuHero==&mak);
        assert(!priorOpponent);
        if (i<2) assert(!liveOpponent && opponentWrites==2-i && unregisters==1);
        else assert(liveOpponent==&prior && !opponentWrites && !unregisters);
        NREngineRelease();
    }
    puts("Lobby opponent cold/warm replay, startup abort and replacement guards passed");
}

static void TestCleanupGuards(void) {
    NSString *denial=nil;
    saved=(GCHandle)&recording;
    currentState=NULL;
    reset=liveLobby=NO;
    NREngineTick(NRLoadGame,0,YES,&denial);
    assert(denial && !dirty && !reset);
    NREngineRelease();

    // EmptyState is only acceptable before confirming the saved sequence.
    for (int i=0;i<3;i++) {
        StartOwnedReplay();
        NSString *failure=nil;
        if (i) {
            assert(NREngineTick(NRSkin,0,YES,&failure)==NRHealth && !failure && replayConfirmed);
        }
        currentState=i==2 ? &emptyState : NULL;
        if (i) {
            NREngineTick(NRPlaying,0,YES,&failure);
            assert(failure);
        }
        AssertSafeExit();
        assert(!opponentReads && !replayConfirmed);
    }

    // The pushed sequence is already visible while its task is incomplete.
    StartOwnedReplay();
    completed=faulted=NO;
    pending=(GCHandle)&task;
    NSString *failure=nil;
    assert(NREngineTick(NRSkin,0,YES,&failure)==NRSkin && !failure && pending);
    currentState=&emptyState;
    AssertSafeExit();
    assert(!opponentReads);

    // Identical hero, different instance, while the sequence still matches.
    StartOwnedReplay();
    liveOpponent=&replacement;
    ApplyOpponent();
    AssertSafeExit();
    assert(opponentReads==2);

    // A missing method and a managed exception both fail closed, including
    // the second read just before falling back to the 13334 setter.
    missingOpponentGetter=YES;
    assert(!PrepareOpponent(NULL) && !identity.opponent.target);
    StartOwnedReplay();
    ApplyOpponent();
    AssertSafeExit();
    missingOpponentGetter=NO;
    for (int i=1;i<=2;i++) {
        StartOwnedReplay();
        liveOpponent=i==1 ? &replacement : NULL;
        failRead=i;
        ApplyOpponent();
        assert(opponentReads==i && !opponentWrites);
        liveOpponent=&simOpponent;
        failRead=opponentReads+1;
        AssertSafeExit();
    }

    // A thrown Apply must never be retried via the legacy setter.
    StartOwnedReplay();
    liveOpponent=NULL;
    throwApply=YES;
    ApplyOpponent();
    assert(applyCalls==1 && opponentReads==1 && !liveOpponent && !opponentWrites);
    assert(!unregisters && !reset && !appReset);
    throwApply=NO;
    NREngineRelease();

    // Verified empty allows fallback. A failed post-clear read never proves
    // the slot is empty, so it cannot authorize unregister or a global reset.
    StartOwnedReplay();
    liveOpponent=NULL;
    ApplyOpponent();
    assert(liveOpponent==&simOpponent && opponentWrites==1);
    failRead=opponentReads+2;
    NREngineExit(YES);
    assert(!liveOpponent && opponentWrites==2 && !unregisters && !reset && !appReset);
    NREngineRelease();

    // An unreadable or replaced player invalidates the entire cleanup.
    Object otherPlayer={"Player"};
    for (int i=0;i<4;i++) {
        StartOwnedReplay();
        runHero=i==3 ? &common : &jules;
        assert(Claim(&identity.player,i==2 ? &otherPlayer : &player,"Mak","Jules"));
        unreadableHero=i==0 ? &player : NULL;
        missingHeroGetter=i==1;
        AssertSafeExit();
        assert(!opponentReads && runHero==(i==3 ? &common : &jules));
    }

    StartOwnedReplay();
    runHero=menuHero=&jules;
    assert(Claim(&identity.player,&player,"Mak","Jules"));
    assert(Claim(&identity.menu,&menuChoice,"Mak","Jules"));
    unreadableHero=&menuChoice;
    AssertSafeExit();
    assert(!opponentReads && runHero==&jules && menuHero==&jules);
    unreadableHero=NULL;

    // A later valid menu choice is independent of the owned warm player.
    StartOwnedReplay();
    runHero=menuHero=&mak;
    recordedOpening=@{@"player":@{@"hero":@"Jules"}};
    int before=refreshes;
    liveOpponent=NULL;
    BeginIdentity();
    liveOpponent=&simOpponent;
    ApplyPlayer(&board);
    assert(runHero==&jules && menuHero==&jules && refreshes==before+1);
    menuHero=&common;
    NREngineExit(NO);
    assert(runHero==&mak && menuHero==&common && refreshes==before+2);
    assert(!liveOpponent && opponentWrites==1 && unregisters==1 && returnedToMenu);
    NREngineRelease();
    puts("Replay session, opponent getter and hero readback guards passed");
}

int main(void) {
    ActivateCombat(&controller,&player);
    assert(activeBar && fallback==1); // Shared flag was already true.
    assert(HealthGO(&healthGo)==&healthGo);
    for (unsigned mask=0;mask<8;mask++)
        assert(NeedsHealthRepair(!!(mask&1),!!(mask&2),!!(mask&4))==(mask!=7));
    assert(!HealthProbeStep(0.199,0) && HealthProbeStep(0.2,0)==1u);
    assert(!HealthProbeStep(0.799,1) && HealthProbeStep(0.8,1)==2u);
    assert(HealthProbeStep(1,0)==1u && HealthProbeStep(1,2)==1u && !HealthProbeStep(1,3));
    ActivateCombat(&controller,&player);
    assert(activated==2 && fallback==1);
    assert(NeedsSkills(2,0,0,0) && NeedsSkills(2,1,1,1));
    assert(!NeedsSkills(2,0,1,0) && !NeedsSkills(2,2,0,1));
    assert(!NeedsSkills(0,0,0,0) && !NeedsSkills(2,-1,0,0));
    @autoreleasepool {
        healthTrace=[NSMutableArray array];
        Object *ui[2]={0};
        servicePlayer=&playerUI;
        serviceOpponent=&opponentUI;
        int beforeSearch=searches;
        HealthControllers(ui);
        assert(ui[0]==&playerUI && ui[1]==&opponentUI && searches==beforeSearch);
        serviceOpponent=NULL;
        HealthControllers(ui);
        assert(ui[0]==&playerUI && ui[1]==&opponentUI && searches==beforeSearch+1);
        activeBar=NO;
        Health(NO);
        NSArray *expected=@[@"UpdateAllUI",@"ShowEmptyPlayerHealthBar",@"UpdateAllUI",@"TryShowEmptyOpponentHealthBar",
            @"ActivateCombatUI",@"ToggleBarParent",@"ToggleStatusNumbers",@"RefillHealthBar",
            @"ActivateCombatUI",@"ActivateHealthBar",@"ToggleBarParent",@"ToggleStatusNumbers",@"RefillHealthBar"];
        assert([healthTrace isEqual:expected] && activeBar && fallback==2);
        healthTrace=nil;
        assert(healthAlloc==2 && !healthFree);
        NSDictionary *card=@{@"instanceId":@"i",@"id":@"43038b47-ca68-440a-aec8-b32f7da96cf6",@"type":@"Item",@"slot":@2,
            @"size":@"Medium",@"tier":@"Gold",@"enchantment":@"Shiny",@"attributes":@{@"DamageAmount":@27},@"tags":@[@"Weapon"]};
        NSDictionary *ability=@{@"instanceId":@"s",@"id":@"43038b47-ca68-440a-aec8-b32f7da96cf6",@"type":@"Skill"};
        NSDictionary *sample=@{@"cards":@{@"board":@[card,card],@"skills":@[ability,ability]},
            @"attributes":@{@"Level":@7}};
        // No player Spawn events. Only the item has a matching update.
        RehydrateSide(&player,sample,&updates,[NSMutableSet set]);
        assert(created==2 && placed==1 && added==1 && owners==2 && updated==1);
        assert(section && socketSet && sizeSet && tier && enchant && tagged && damage==27 && level==7);
        RehydrateSide(&player,nil,NULL,[NSMutableSet set]);
        assert(created==2 && added==1);
        // A hand already populated by Spawn must not be placed a second time.
        RehydrateSide(&player,@{@"cards":@{@"board":@[card]}},&updates,[NSMutableSet set]);
        assert(placed==1 && created==3 && added==1);
        NSString *failure=nil;
        assert(!NREngineLobby());
        liveLobby=YES;
        assert(NREngineLobby());
        processor=(GCHandle)&proc;
        assert(EnsureHandler() && initializations==1 && handlerReady);
        assert(EnsureHandler() && initializations==1);
        sharedReady=NO; // Handler survives, but the UI config must be restored before setup.
        manager=(GCHandle)&rm;
        assert(NREngineTick(NRBoard,0,YES,&failure)==NRInit && !failure && initializations==2 && boardSetups==1);
        completed=YES;
        assert(NREngineTick(NRInit,0,YES,&failure)==NRReady && !failure && serviceInits==1);
        Drop(&pending);
        completed=NO;
        manager=0;
        serviceOpponent=&opponentUI;
        assert(NREngineTick(NRBoard,0,YES,&failure)==NRReady && !failure && boardSetups==1);
        processor=0;
        assert(!EnsureHandler());
        EnterRecapPointer();
        assert(hintVisible && hintInterceptsTouches);
        continueAction=exitAction=&handler;
        missingBoardToggle=YES;
        saved=(GCHandle)&recording;
        assert(NREngineReplay() && continueAction==&action && exitAction==&action && disabled && hidden && calls==1);
        AssertNoRecapHint();
        playing=YES; replayShown=NO;
        assert(!NREngineReplay() && calls==1);
        assert(NREngineTick(NRStarting,0.1,YES,&failure)==NRPlaying && !failure);
        continueAction=exitAction=&handler;
        assert(hasPlayingSince && playingSince==0.1 && !healthProbeMask);
        assert(NREngineTick(NRPlaying,0,YES,&failure)==NRPlaying && continueAction==&action && exitAction==&action);
        tap(callbackToken,NULL);
        assert(!NREngineTakeExit() && !activeButton && !interactable);
        assert(hasPlayingSince && playingSince==0 && !healthProbeMask);
        assert(NREngineTick(NRPlaying,0.199,YES,&failure)==NRPlaying && !healthProbeMask);
        playerUIDestroyed=YES;
        activeBar=NO;
        assert(NREngineTick(NRPlaying,0.2,YES,&failure)==NRPlaying && healthProbeMask==1 && repairs==1 && activeBar);
        assert(!healthUI[0] && Target(healthUI[1])==&opponentUI && healthFree==1);
        assert(NREngineTick(NRPlaying,0.799,YES,&failure)==NRPlaying && healthProbeMask==1);
        assert(NREngineTick(NRPlaying,0.8,YES,&failure)==NRPlaying && healthProbeMask==3 && repairs==1);
        HotFrames(NRPlaying,1);
        assert(repairs==1 && fallback==2 && healthFree==1);
        AssertNoRecapHint();
        playing=NO;
        assert(NREngineTick(NRPlaying,3.1,YES,&failure)==NRFinished && !failure);
        assert(controllerTransitions==2);
        missingBoardToggle=NO;
        assert(shows==1 && activeButton && interactable && roots==2);
        assert(NREngineTick(NRFinished,0,NO,&failure)==NRFinished);
        assert(NREngineControls().replay && NREngineControls().exit);
        AssertNoRecapHint();
        HotFrames(NRFinished,0);
        continueAction=exitAction=&handler;
        exitVisible=exitEnabled=YES;
        assert(NREngineTick(NRFinished,3,YES,&failure)==NRFinished && shows==1);
        assert(continueAction==&action && exitAction==&action && !exitVisible && !exitEnabled);
        assert(activeButton && interactable);
        nativeReplayVisible=NO; nativeExitVisible=NO;
        assert(NREngineTick(NRFinished,3.3,YES,&failure)==NRFinished && !failure);
        NRControls unavailable=NRFallbackControls(NRFinished,NREngineControls());
        assert(unavailable.replay && unavailable.exit);
        nativeReplayVisible=YES; nativeExitVisible=YES; hasReplayListener=NO;
        assert(NREngineTick(NRFinished,3.6,YES,&failure)==NRFinished && !failure);
        assert(!NREngineControls().replay && NREngineControls().exit);
        hasReplayListener=YES;
        playing=YES; replayShown=NO;
        assert(NREngineReplay() && calls==1 && !activeButton);
        assert(NREngineTick(NRFinished,4,YES,&failure)==NRPlaying && calls==1);
        playing=NO;
        assert(!healthProbeMask && hasPlayingSince && playingSince==4);
        assert(NREngineTick(NRPlaying,5,YES,&failure)==NRFinished && shows==2);
        for (int i=0;i<3;i++) {
            double start=6+i*65;
            recap=YES;
            nativeReplayVisible=nativeExitVisible=NO;
            backShown=NO;
            RecapFrames(start,60);            // Opening before Back is visible.
            backShown=YES;
            RecapFrames(start+1,3600);        // One minute in native recap.
            recap=NO;
            RecapFrames(start+61,36);        // Back is still shown during close.
            backShown=NO;
            closingRecap=YES;
            RecapFrames(start+61.6,120);     // Unity is still blocking input.
            closingRecap=NO;
            nativeReplayVisible=nativeExitVisible=YES;
            RecapFrames(start+63.6,60);
            assert(NREngineControls().replay && NREngineControls().exit && shows==2);
        }
        // After closing recap, a Unity replay starts directly and returns to Continue.
        playing=YES; replayShown=NO;
        assert(NREngineTick(NRFinished,201,YES,&failure)==NRPlaying && !failure && calls==1);
        assert(hasPlayingSince && playingSince==201 && !healthProbeMask);
        assert(NREngineTick(NRPlaying,0,YES,&failure)==NRPlaying && playingSince==0);
        assert(NREngineTick(NRPlaying,0.2,YES,&failure)==NRPlaying && healthProbeMask==1 && repairs==1);
        activeBar=NO;
        assert(NREngineTick(NRPlaying,0.8,YES,&failure)==NRPlaying && healthProbeMask==3 && repairs==2 && activeBar);
        playing=NO;
        assert(NREngineTick(NRPlaying,1,YES,&failure)==NRFinished && !failure);
        assert(NREngineTick(NRFinished,0,YES,&failure)==NRFinished && !failure);
        assert(NREngineControls().replay && NREngineControls().exit);
        AssertNoRecapHint();
        assert(hintDisables==1);
        uintptr_t old=callbackToken;
        tap(old,NULL); tap(old,NULL);
        assert(NREngineTakeExit() && !NREngineTakeExit());
        NREngineRelease();
        assert(!healthUI[0] && !healthUI[1] && healthAlloc>0 && healthFree==healthAlloc);
        assert(!hasPlayingSince && !healthProbeMask);
        assert(!continueAction && !exitAction && roots==0);
        assert(!NREngineControls().replay && !NREngineControls().exit);
        tap(old,NULL);
        assert(!NREngineTakeExit());
        assert(Suppress(&board,YES) && callbackToken!=old && continueAction==&action && exitAction==&action);
        tap(old,NULL);
        assert(!NREngineTakeExit());
        NREngineRelease();
        failAction=YES;
        continueAction=exitAction=&handler;
        assert(Suppress(&board,YES) && !continueAction && !exitAction && !activeButton && !interactable);
        assert(NREngineControls().replay && !NREngineControls().exit);
        NREngineRelease();
        failAction=NO; failBind=YES; activeButton=interactable=YES;
        continueAction=exitAction=&handler;
        assert(Suppress(&board,YES) && !continueAction && !exitAction && !activeButton && !interactable);
        assert(NREngineControls().replay && !NREngineControls().exit);
        NREngineRelease();
        saved=(GCHandle)&recording;
        failBind=NO; blocked=YES; continueAction=exitAction=&handler;
        NREngineTick(NRFinished,3,YES,&failure);
        assert(failure && !activeButton && !interactable);
        blocked=NO; failure=nil;
        pending=(GCHandle)&task;
        assert(NREngineTick(NRInit,1,YES,&failure)==NRInit && !failure);
        completed=faulted=YES;
        NREngineTick(NRInit,2,YES,&failure);
        assert(failure && !returnedToMenu);
        NREngineExit(YES);
        assert(!reset && !returnedToMenu && !loadedMenu);
        dirty=YES; manager=(GCHandle)&rm;
        NREngineExit(NO);
        assert(returnedToMenu && !reset && !loadedMenu);
        manager=0;
        NREngineExit(YES);
        assert(!reset && !loadedMenu); // repeated exit consumed the session
        dirty=YES;
        NREngineExit(YES);
        assert(reset && loadedMenu);
        NREngineRelease();
        assert(!dirty && !pending);

        // A genuinely stranded native recap exits through the existing error path.
        saved=(GCHandle)&recording;
        recap=YES;
        backShown=NO;
        failure=nil;
        assert(NREngineTick(NRFinished,1,YES,&failure)==NRFinished && !failure);
        NRControls controls=NRFallbackControls(NRFinished,NREngineControls());
        assert(!controls.replay && !controls.exit);
        assert(NREngineTick(NRFinished,6,YES,&failure)==NRFinished && failure);
        dirty=YES;
        manager=(GCHandle)&rm;
        reset=returnedToMenu=NO;
        NREngineExit(YES);
        assert(reset && returnedToMenu);
        NREngineRelease();
        // 13334 startup failure while still in EmptyState. Common can be
        // restored from a snapshot, but must never be used as an override.
        saved=(GCHandle)&recording;
        currentState=&emptyState;
        recordedOpening=@{@"player":@{@"hero":@"Jules"}};
        runHero=&common;
        dirty=YES;
        BeginIdentity();
        ApplyPlayer(NULL);
        assert(runHero==&jules && !identity.menu.target && !refreshes);
        liveOpponent=&simOpponent;
        assert(Claim(&identity.opponent,liveOpponent,NULL,"Jules"));
        NREngineExit(YES);
        NREngineExit(NO);
        assert(runHero==&common && !liveOpponent && unregisters==1);
        NREngineRelease();

        currentState=&state;
        runHero=menuHero=&mak;
        recordedOpening=@{@"player":@{@"hero":@"Common"}};
        BeginIdentity();
        ApplyPlayer(&board);
        assert(!identity.player.target && !identity.menu.target && !recordedHero);
        assert(runHero==&mak && menuHero==&mak && !refreshes);
        NREngineRelease();

        recordedOpening=@{@"player":@{@"hero":@"Jules"}};
        dirty=YES;
        menuHero=&mak;
        BeginIdentity();
        ApplyPlayer(&board);
        assert(runHero==&jules && menuHero==&jules && refreshes==1);
        menuHero=&mak;
        liveOpponent=&simOpponent; // a native replay replaced ours
        saved=(GCHandle)&recording;
        currentSequence=&otherRecording;
        assert(Claim(&identity.opponent,liveOpponent,NULL,"Jules"));
        reset=returnedToMenu=NO;
        NREngineExit(YES);
        NREngineRelease();
        assert(!reset && !returnedToMenu && runHero==&jules && menuHero==&mak);
        assert(liveOpponent==&simOpponent && unregisters==1 && refreshes==1);
        currentSequence=&recording;
        TestCleanupGuards();
        TestLobbyOpponent();
        puts("Replay isolation, completion, task failure, native exit and fallback passed");
    }
}
