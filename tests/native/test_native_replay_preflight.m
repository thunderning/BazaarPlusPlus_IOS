#import "NativeReplayGate.h"
#import "UnityRuntime.h"
#include <assert.h>
#include <string.h>

// Stub only the read-only Unity boundary. A missing boxed bool must not mean false.
struct Il2CppObject { const char *name; bool value; };
static Object yes={"Boolean",true},no={"Boolean",false},handler={"GameSimHandler",false},
    config={"RunConfigurationCache",false},empty={"EmptyState",false},replay={"ReplayState",false},run={"StartRunAppState",false};
static Object *current,*resume,*sync;
static bool hasConfig,hasHandler,handling,transition,wrongScene;
static unsigned bound;
static void *thread(void) { return &bound; }
static void *unbox(Object *value) { return &value->value; }
UnityApi unity={.thread_current=thread,.object_unbox=unbox};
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
    return YES;
}
NSString *UnityEnumName(Object *o) { (void)o; return wrongScene ? @"GameScene" : @"MainMenuScene"; }
Object *UnityStaticGetter(ClassInfo *type,const char *method) {
    (void)type;
    if (!strcmp(method,"get_IsTransitioning")) return transition ? &yes : &no;
    if (!strcmp(method,"get_ActiveScene")) return &empty;
    if (!strcmp(method,"get_IsInCombat") || !strcmp(method,"get_IsWaitingForServerResponse")) return &no;
    if (!strcmp(method,"get_HasActiveRun")) { assert(hasConfig); return resume; }
    if (!strcmp(method,"get_IsSyncingRun")) { assert(hasHandler); return sync; }
    assert(!strcmp(method,"get_CurrentState"));
    return current;
}
int main(void) {
    @autoreleasepool {
        NRPlayFacts f={.supported=true,.validRow=true,.menu=true,.fresh=true,.stable=true,.busy=true};
        assert(NRCheckLobby(f)==NRBusy && !bound);
        f.busy=false;
        assert(NRCheckLobby(f)==NRUnknownResume);
        hasConfig=true;
        assert(NRCheckLobby(f)==NRUnknownResume);
        resume=&empty;
        assert(NRCheckLobby(f)==NRUnknownResume);
        resume=&yes;
        assert(NRCheckLobby(f)==NRResume);
        resume=&no;
        assert(NRCheckLobby(f)==NRUnknownSync);
        hasHandler=true;
        assert(NRCheckLobby(f)==NRUnknownSync);
        sync=&no;
        handling=true;
        assert(NRCheckLobby(f)==NRSync);
        handling=false;
        assert(NRCheckLobby(f)==NRState);
        current=&replay;
        assert(NRCheckLobby(f)==NRReplay);
        current=&run;
        assert(NRCheckLobby(f)==NRInRun);
        current=&empty;
        assert(NRCheckLobby(f)==NRUnsafeExit);
        transition=true;
        assert(NRCheckLobby(f)==NRUnstable);
        transition=false;
        wrongScene=true;
        assert(NRCheckLobby(f)==NRNotMenu);
    }
}
