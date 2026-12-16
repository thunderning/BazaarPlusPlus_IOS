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
    exitButton={"ExitButton"},continueButton={"Button"},done={"Boolean"},off={"Boolean"},
    task={"Task"},rm={"RunManager"},handler={"GameSimHandler"},token={"CancellationToken"};
static BOOL playing,exposed,blocked,completed,faulted,reset,returnedToMenu,loadedMenu;
static int calls,disabled,hidden,initializations;
static BOOL liveLobby,handlerReady;
static Object proc={"NetMessageProcessor"},shared={"SharedVariablesSO"},instance={"GameInstance"};
bool NRLiveLobby(void) { return liveLobby; }
NRFlag NRSceneLoaded(int sceneID) { return sceneID==NRGameScene ? NRYes : NRNo; }
static ClassInfo *ObjectClass(Object *obj) { return (ClassInfo *)obj->kind; }
static Object *Unroot(GCHandle h) { return (Object *)h; }
static void Free(GCHandle h) { (void)h; }
static Object *TypeObjectStub(const Type *t) { return &rm; }
static const Type *ClassType(ClassInfo *k) { return (const Type *)k; }
static void *Unbox(Object *o) { assert(o==&token); return &token; }
UnityApi unity={.type_get_object=TypeObjectStub,.class_get_type=ClassType,.object_get_class=ObjectClass,.gchandle_get_target=Unroot,.gchandle_free=Free,.object_unbox=Unbox};
ClassInfo *FindClass(const char *ns,const char *name) { return (ClassInfo *)name; }
BOOL UnityIsClass(Object *o,const char *name) { return o && !strcmp(o->kind,name); }
BOOL UnityIsKind(Object *o,ClassInfo *k) { return k && UnityIsClass(o,(const char *)k); }
BOOL UnityUnboxBool(Object *value) { return value==&done; }
Object *BPPCombatBoard(NSTimeInterval now) { return &board; }
Object *BPPCombatGameService(NSTimeInterval now) { return &service; }
Object *UnityStaticGetter(ClassInfo *k,const char *method) { return !strcmp(method,"get_CurrentState") ? &state : !strcmp(method,"get_Instance") ? &instance : NULL; }
Object *UnityStaticFieldObject(ClassInfo *k,const char *field) { return !strcmp(field,"_serviceMap") ? &rm : !strcmp(field,"_gameSimHandler") && handlerReady ? &handler : !strcmp(field,"_messageProcessor") && handlerReady ? &proc : NULL; }
Object *UnityFieldObject(Object *o,const char *field) {
    if (o==&instance && !strcmp(field,"_sharedVariablesSo")) return &shared;
    if (o==&board && !strcmp(field,"boardRecapReplayButtonsController")) return &controller;
    if (o==&controller && (!strcmp(field,"ContinueClicked") || !strcmp(field,"ExitClicked"))) return exposed ? &handler : NULL;
    if (o==&controller && !strcmp(field,"ContinueButton")) return &continueButton;
    if (o==&buttons && !strcmp(field,"exitButton")) return &exitButton;
    return NULL;
}
BOOL UnitySetObjectField(Object *o,const char *name,Object *value) {
    assert(o==&controller && !value);
    if (!blocked) exposed=NO;
    return !blocked;
}
Object *Get(Object *o,const char *method) {
    if (!o) return NULL;
    if (o==&task && !strcmp(method,"get_IsCompleted")) return completed ? &done : &off;
    if (o==&task && !strcmp(method,"get_IsFaulted")) return faulted ? &done : &off;
    if (o==&state && !strcmp(method,"get_IsReplaying")) return playing ? &done : &off;
    if (o==&board && !strcmp(method,"get_ActiveBoardButtons")) return &buttons;
    if (o==&controller && !strcmp(method,"get_ShownContinue")) return &continueButton;
    if (o==&exitButton && !strcmp(method,"get_IsEnabled")) return &done;
    if (o==&exitButton && !strcmp(method,"get_gameObject")) return &exitButton;
    if (o==&exitButton && !strcmp(method,"get_activeSelf")) return &done;
    return NULL;
}
void UnitySetArg(Object *o,const char *method,void *arg) {
    if (o==&exitButton || o==&continueButton) { assert(!*(bool *)arg); hidden++; }
}
const MethodInfo *Method(ClassInfo *k,const char *name,int arity) { return k ? (const MethodInfo *)name : NULL; }
Object *Call(const MethodInfo *m,void *o,void **args,BOOL *ok) {
    if (ok) *ok=m!=NULL;
    if (!m) return NULL;
    const char *name=(const char *)m;
    if (!strcmp(name,"Initialize")) {
        assert(!o && args[0]==&shared && args[1]==&proc);
        initializations++; handlerReady=YES;
    }
    if (!strcmp(name,"get_Item")) return &rm;
    if (!strcmp(name,"Replay")) { assert(!exposed); calls++; exposed=YES; }
    if (!strcmp(name,"DisableButton")) disabled++;
    if (!strcmp(name,"ResetRunData")) reset=YES;
    if (!strcmp(name,"ReturnToMainMenu")) returnedToMenu=YES;
    if (!strcmp(name,"get_None")) return &token;
    if (!strcmp(name,"LoadScene")) { assert(*(int *)args[0]==NRLobbyScene && NRLobbyScene==2); loadedMenu=YES; return &task; }
    return NULL;
}
const MethodInfo *Overload(ClassInfo *c,const char *n,int count,unsigned i,ClassInfo *k) { return NULL; }
Object *UnityNamedEnum(ClassInfo *k,const char *s) { return NULL; }
NSString *UnityEnumName(Object *v) { return nil; }
BOOL UnityUnboxInt32(Object *v,int32_t *out) { return NO; }
BOOL UnityIsActiveInHierarchy(Object *c) { return NO; }
NSArray *UnityObjectsInList(Object *o,ClassInfo *k) { return nil; }
BOOL UnityHasGCWriteBarrier(void) { return NO; }
void UnityGCWriteBarrierSet(Object *o,void **slot,void *v) { abort(); }

int main(void) {
    @autoreleasepool {
        NSString *failure=nil;
        assert(!NREngineLobby());
        liveLobby=YES;
        assert(NREngineLobby());
        processor=(GCHandle)&proc;
        assert(EnsureHandler() && initializations==1 && handlerReady);
        assert(EnsureHandler() && initializations==1);
        processor=0;
        assert(!EnsureHandler());
        exposed=YES;
        assert(NREngineReplay() && !exposed && disabled && hidden && calls==1);
        playing=YES;
        assert(!NREngineReplay() && calls==1);
        assert(NREngineTick(NRStarting,0.1,&failure)==NRPlaying && !failure);
        exposed=YES;
        assert(NREngineTick(NRPlaying,1,&failure)==NRPlaying && !exposed);
        playing=NO;
        assert(NREngineTick(NRPlaying,2,&failure)==NRFinished && !failure);
        exposed=blocked=YES;
        NREngineTick(NRFinished,3,&failure);
        assert(failure);
        exposed=blocked=NO; failure=nil;
        pending=(GCHandle)&task;
        assert(NREngineTick(NRInit,1,&failure)==NRInit && !failure);
        completed=faulted=YES;
        NREngineTick(NRInit,2,&failure);
        assert(failure && !returnedToMenu);
        NREngineExit(YES);
        assert(!reset && !returnedToMenu && !loadedMenu);
        dirty=YES; manager=(GCHandle)&rm;
        NREngineExit(NO);
        assert(returnedToMenu && !reset && !loadedMenu);
        manager=0;
        NREngineExit(YES);
        assert(reset && loadedMenu);
        NREngineRelease();
        assert(!dirty && !pending);
        puts("Replay isolation, completion, task failure, native exit and fallback passed");
    }
}
