#import "NativeReplayGate.h"
#import "UnityRuntime.h"
// GNU runtime defines YES/NO as casts, which cannot follow the @ literal prefix.
#ifdef GNUSTEP
#undef YES
#undef NO
#define YES __objc_yes
#define NO __objc_no
#endif
#import "NativeReplayResponses.h"
#include <assert.h>
#include <string.h>

// Stub only the read-only Unity boundary. A missing boxed bool must not mean false.
struct Il2CppObject { const char *name; bool value; };
static Object yes={"Boolean",true},no={"Boolean",false},handler={"GameSimHandler",false},
    config={"RunConfigurationCache",false},empty={"EmptyState",false},replay={"ReplayState",false},run={"StartRunAppState",false};
static Object *current,*resume,*sync;
static bool failedResume,combat,waiting,hasConfig,hasHandler,handling,transition,wrongScene,initialized,missingField,failedState,failedSyncField;
static Object scene={"SceneID",false};
static bool loaded=true,gameLoaded,failedLoad,skippedRead,skippedInit;
static NSString *alias=@"HeroSelectScene";
static const char *ClassName(ClassInfo *k) { return (const char *)k; }
static ClassInfo *ObjectClass(Object *o) { return (ClassInfo *)o->name; }
static bool inited(const ClassInfo *k) { return !!k; }
static FieldInfo *field(ClassInfo *k,const char *n) {
    assert(!strcmp(ClassName(k),"AppState"));
    return missingField ? NULL : (FieldInfo *)n;
}
static int flags(FieldInfo *f) { (void)f; return 16; }
static const Type *fieldType(FieldInfo *f) {
    return (const Type *)(!strcmp((const char *)f,"_gameSimHandler") ? "GameSimHandler" : "Boolean");
}
static ClassInfo *fromType(const Type *t) { return (ClassInfo *)t; }
static void readField(FieldInfo *f,void *dest) {
    if (!strcmp((const char *)f,"_gameSimHandler")) {
        if (!skippedRead) *(Object **)dest=hasHandler ? &handler : NULL;
    }
    else { assert(!strcmp((const char *)f,"_isInitialized")); if (!skippedInit) *(bool *)dest=initialized; }
}
static const MethodInfo *lookup(ClassInfo *k,const char *n,int count) { (void)k;(void)count;return (const MethodInfo *)n; }
Object *Call(const MethodInfo *m,void *target,void **args,BOOL *ok) {
    assert(!target);
    if (!strcmp((const char *)m,"get_CurrentState")) { *ok=!failedState;return current; }
    assert(!strcmp((const char *)m,"IsSceneLoaded"));
    if (failedLoad) return NULL;
    int sceneID=*(int *)args[0];
    if (sceneID==2) return loaded ? &yes : &no;
    if (sceneID==0) return gameLoaded ? &yes : &no;
    assert(sceneID==10);
    return &no;
}
static unsigned bound;
static void *thread(void) { return &bound; }
static void *unbox(Object *value) { return &value->value; }
UnityApi unity={.thread_current=thread,.object_unbox=unbox,.class_is_inited=inited,
    .object_get_class=ObjectClass,.class_get_name=ClassName,.class_get_method_from_name=lookup,.class_get_field_from_name=field,
    .field_get_flags=flags,.field_get_type=fieldType,.class_from_type=fromType,.field_static_get_value=readField};
BOOL BindUnity(void) { bound++; return YES; }
ClassInfo *FindClass(const char *ns,const char *name) { (void)ns; return (ClassInfo *)name; }
ClassInfo *FindClassIn2(const char *a,const char *b,const char *name) { (void)b; return FindClass(a,name); }
BOOL UnityIsClass(Object *o,const char *name) { return o && name && !strcmp(o->name,name); }
BOOL UnityIsKind(Object *o,ClassInfo *k) { return UnityIsClass(o,(const char *)k); }
Object *UnityStaticFieldObject(ClassInfo *type,const char *field) {
    (void)type;
    if (!strcmp(field,"RunConfig")) return hasConfig ? &config : NULL;
    assert(!strcmp(field,"_gameSimHandler"));
    return hasHandler ? &handler : NULL;
}
BOOL UnityFieldBool(Object *o,const char *field,BOOL *out) {
    assert(o==&handler && !strcmp(field,"<IsHandlingRunSync>k__BackingField"));
    *out=handling;
    return !failedSyncField;
}
NSString *UnityEnumName(Object *o) { (void)o; return wrongScene ? @"GameScene" : alias; }
Object *UnityStaticGetter(ClassInfo *type,const char *method) {
    (void)type;
    if (!strcmp(method,"get_IsTransitioning")) return transition ? &yes : &no;
    if (!strcmp(method,"get_ActiveScene")) return &scene;
    if (!strcmp(method,"get_IsInCombat")) return combat ? &yes : &no;
    if (!strcmp(method,"get_IsWaitingForServerResponse")) return waiting ? &yes : &no;
    if (!strcmp(method,"get_HasActiveRun")) {
        assert(hasConfig);
        if (failedResume) [NSException raise:@"Read" format:@"failed"];
        return resume;
    }
    if (!strcmp(method,"get_IsSyncingRun")) { return sync; }
    assert(!strcmp(method,"get_CurrentState"));
    return current;
}
static NSString *JSONText(NSDictionary *response) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
    assert(data);
    NSString *text=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    fprintf(stderr,"%s\n",text.UTF8String);
    return [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            componentsJoinedByString:@""];
}

static void CheckResponses(NRDenial result,BOOL allowed) {
    NSString *reason=allowed ? @"" : @"正在等待服务器响应";
    NSString *check=JSONText(NRCheckResponse(result,reason));
    NSString *status=JSONText(NRStatusResponse(allowed,allowed ? 2 : 1,1,@[@{@"packed":@1}],reason,nil));
    assert([check containsString:(allowed ? @"\"allowed\":true" : @"\"allowed\":false")]);
    assert([status containsString:(allowed ? @"\"playAllowed\":true" : @"\"playAllowed\":false")]);
    assert([status containsString:(allowed ? @"\"active\":true" : @"\"active\":false")]);
    assert([status containsString:(allowed ? @"\"supported\":true" : @"\"supported\":false")]);
    assert([status containsString:@"\"packed\":1"]);
}

int main(void) {
    @autoreleasepool {
        NSString *snapshot=nil;
        NRPlayFacts f={.supported=true,.validRow=true,.menu=true,.fresh=true,.stable=true,.busy=true};
        assert(NRCheckLobby(f,&snapshot)==NRBusy && !bound);
        f.busy=false;
        sync=&no;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby() && [snapshot containsString:@"run=?"]);
        hasConfig=true;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby() && [snapshot containsString:@"run=?"]);
        resume=&empty;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby() && [snapshot containsString:@"run=?"]);
#ifdef __EXCEPTIONS
        failedResume=true;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby() && [snapshot containsString:@"run=?"]);
        failedResume=false;
#endif
        resume=&yes;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby());
        assert([snapshot isEqual:@"scene=HeroSelectScene state=null trans=false run=true hdl=false sync=false wait=false"]);
        CheckResponses(NRCheckLobby(f,&snapshot),YES);
        assert([JSONText(NRStatusResponse(YES,0,1,@[],nil,nil)) containsString:@"\"playAllowed\":false"]);
        combat=true;
        assert(NRCheckLobby(f,&snapshot)==NRInRun && !NRLiveLobby());
        combat=false; waiting=true;
        NRDenial denied=NRCheckLobby(f,&snapshot);
        CheckResponses(denied,NO);
        assert(denied==NRWaiting && !NRLiveLobby());
        assert([[NSString stringWithUTF8String:NRDenialMessage(denied)] isEqual:@"正在等待服务器响应"]);
        waiting=false; sync=NULL;
        resume=&no;
        assert(NRCheckLobby(f,&snapshot)==NRUnknownSync);
        sync=&no;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed && NRLiveLobby());
        assert([snapshot isEqual:@"scene=HeroSelectScene state=null trans=false run=false hdl=false sync=false wait=false"]);
        alias=@"MainMenuScene";
        assert(NRCheckLobby(f,&snapshot)==NRAllowed);
        alias=@"HeroSelectScene";
        gameLoaded=true;
        assert(!NRLiveLobby());
        gameLoaded=false;
        loaded=false;
        assert(NRCheckLobby(f,&snapshot)==NRNotMenu && !NRLiveLobby());
        loaded=true; failedLoad=true;
        assert(NRCheckLobby(f,&snapshot)==NRNotMenu && !NRLiveLobby());
        failedLoad=false; failedState=true;
        assert(NRCheckLobby(f,&snapshot)==NRState && [snapshot containsString:@"state=?"]);
        failedState=false; missingField=true;
        assert(NRCheckLobby(f,&snapshot)==NRUnknownSync && [snapshot containsString:@"hdl=?"]);
        missingField=false; skippedRead=true;
        assert(NRCheckLobby(f,&snapshot)==NRUnknownSync && !NRLiveLobby());
        skippedRead=false; skippedInit=true;
        assert(NRCheckLobby(f,&snapshot)==NRState && !NRLiveLobby());
        skippedInit=false; initialized=true;
        assert(NRCheckLobby(f,&snapshot)==NRState);
        hasHandler=true; sync=NULL;
        assert(NRCheckLobby(f,&snapshot)==NRUnknownSync);
        sync=&no;
        failedSyncField=true;
        assert(NRCheckLobby(f,&snapshot)==NRUnknownSync);
        failedSyncField=false;
        handling=true;
        assert(NRCheckLobby(f,&snapshot)==NRSync);
        handling=false;
        assert(NRCheckLobby(f,&snapshot)==NRState);
        current=&replay;
        assert(NRCheckLobby(f,&snapshot)==NRReplay);
        current=&run;
        assert(NRCheckLobby(f,&snapshot)==NRInRun);
        Object active={"RunAppState",false};
        current=&active;
        assert(NRCheckLobby(f,&snapshot)==NRInRun && !NRLiveLobby());
        current=&empty;
        assert(NRCheckLobby(f,&snapshot)==NRAllowed);
        assert([snapshot containsString:@"state=EmptyState"]);
        assert(NRLiveLobby());
        transition=true;
        assert(NRCheckLobby(f,&snapshot)==NRUnstable);
        transition=false;
        wrongScene=true;
        assert(NRCheckLobby(f,&snapshot)==NRNotMenu);
    }
}
