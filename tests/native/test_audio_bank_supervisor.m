// Exercise the real cached field readers and frame poller with no Unity process.
#define BPP_AUDIO_TEST 1
#define Method BPPTestMethod
#import "UnityRuntime.m"
#include <assert.h>
#include <stddef.h>

struct Il2CppClass { int unused; };
struct Il2CppObject { ClassInfo *type; void *monitor; int32_t value; bool quitting; };
static ClassInfo owner, lruType, intType;
static Object manager = {&owner}, lru = {&lruType, NULL, 8}, countBox = {&intType};
static Object *service, *scene, *bound;
static bool initialized, enabled, missingLoads, noHandle;
static int sceneSearches, staticReads, staticValue, bindings;
static NSMutableArray *events;

BOOL BPPDebugLogIsEnabled(void) { return enabled; }
void BPPDebugLog(NSString *tag, NSString *message) {
    assert(enabled && [tag isEqual:@"audio"]);
    [events addObject:message];
}
static ClassInfo *ObjectType(Object *object) { return object->type; }
static bool SameType(ClassInfo *a, ClassInfo *b) { return a == b; }
static bool Initialized(const ClassInfo *type) { assert(type == &owner); return initialized; }
static void ReadStatic(FieldInfo *field, void *out) {
    assert(initialized);
    staticReads++;
    if (staticValue >= 0) *(uint8_t *)out = staticValue;
}
static GCHandle BindManager(Object *object, bool pinned) {
    if (noHandle) return 0;
    bindings++;
    bound = object;
    return UINT64_C(0x100000001);
}
static Object *BoundManager(GCHandle handle) {
    assert(handle == UINT64_C(0x100000001));
    return bound;
}
static void ReleaseManager(GCHandle handle) { assert(BoundManager(handle)); bound = NULL; }
static void *Unbox(Object *object) { return &object->value; }
static Object *FixtureField(Object *object, const char *name) {
    if (!strcmp(name, "_voBankLru")) return &lru;
    if (!strcmp(name, "_order") || !strcmp(name, "_nodes") || !strcmp(name, "_inFlightBankLoads"))
        return &countBox;
    if (!strcmp(name, "_inFlightVOBankLoads") && !missingLoads) return &countBox;
    return NULL;
}
static BOOL NullReference(Object **out) { *out = NULL; return YES; }
#define UnityService(space, name) service
#define UnityActiveInstance(type) (sceneSearches++, scene)
#define UnityFieldObject FixtureField
#define UnityReadReferenceField(object, name, out) NullReference(out)
#define Get(object, getter) (object)
#import "AudioBankSupervisor.m"

static void Expect(NSString *part) {
    assert(events.count && [[events lastObject] rangeOfString:part].location != NSNotFound);
}

int main(void) {
    @autoreleasepool {
        events = [NSMutableArray array];
        unity = (UnityApi){.object_get_class = ObjectType, .class_is_assignable_from = SameType,
            .class_is_inited = Initialized, .field_static_get_value = ReadStatic, .object_unbox = Unbox,
            .gchandle_new = BindManager, .gchandle_get_target = BoundManager, .gchandle_free = ReleaseManager};
        UnityRuntimeCacheInit(&runtimeCache);
        UnityCachePutClass(&runtimeCache, "", "SoundManager", &owner, true);
        UnityCachePutClass(&runtimeCache, "", "VOBankLru", &lruType, true);
        UnityCachePutClass(&runtimeCache, "System", "Int32", &intType, true);
        UnityCachedField flag = {.kind = UNITY_FIELD_KIND_BOOL, .isStatic = 1, .fieldIsValue = 1};
        UnityCachedField number = {.kind = UNITY_FIELD_KIND_INT32, .fieldIsValue = 1,
                                    .offset = offsetof(Object, value)};
        UnityCachePutField(&runtimeCache, &owner, "_quitting", &flag, true);
        UnityCachePutField(&runtimeCache, &lruType, "_capacity", &number, true);
        UnityCachePutField(&runtimeCache, &owner, "wrong", &number, true);
        UnityCachePutField(&runtimeCache, &owner, "missing", NULL, false);
        flag.isStatic = 0;
        flag.offset = offsetof(Object, quitting);
        UnityCachePutField(&runtimeCache, &owner, "instanceFlag", &flag, true);
        BOOL value = YES;
        assert(!UnityReadBoolWithColdDefault(&owner, NULL, "_quitting", &value));
        assert(!UnityReadBoolWithColdDefault(&owner, &manager, "missing", &value));
        assert(!UnityReadBoolWithColdDefault(&owner, &manager, "wrong", &value));
        assert(UnityReadBoolWithColdDefault(&owner, &manager, "instanceFlag", &value) == UnityBoolInstance && !value);
        manager.quitting = true;
        assert(UnityReadBoolWithColdDefault(&owner, &manager, "instanceFlag", &value) == UnityBoolInstance && value);

        enabled = true;
        BPPAudioBankTick(0, YES);
        BPPAudioBankTick(1, YES);
        assert(sceneSearches == 1);
        BPPAudioBankTick(32, YES);
        assert(events.count == 1);
        Expect(@"wait mgr=0 quit_ok=0");
        scene = &manager;
        BPPAudioBankTick(34, NO);
        Expect(@"ready src=scene quit=0 vo_lru=4 via=cold");
        assert(!staticReads && lru.value == 4 && bindings == 1);
        service = &manager;
        initialized = true;
        BPPAudioBankTick(36, NO);
        Expect(@"ready src=service quit=0 vo_lru=4 via=static");
        assert(sceneSearches == 3 && bindings == 1 && staticReads == 1);
        BPPAudioBankTick(38, YES);
        Expect(@"lobby quiet=1 track=0 banks=-1 music=0 tut=0");
        BPPAudioBankTick(70, YES);
        assert(events.count == 4 && audioIdle.idle);
        missingLoads = true;
        BPPAudioBankTick(72, YES);
        Expect(@"loads=0 vo=-1 core=-1");
        assert(!audioIdle.idle);
        staticValue = 1;
        BPPAudioBankTick(74, YES);
        Expect(@"quit_ok=1 quit=1");
        assert(!bound);
        staticValue = -1;
        BPPAudioBankTick(76, YES);
        Expect(@"quit_ok=0 quit=-1");
        staticValue = 0;
        noHandle = true;
        BPPAudioBankTick(78, YES);
        Expect(@"handle=0");
        noHandle = enabled = false;
        BPPAudioBankTick(80, NO);
        assert(bindings == 2 && events.count == 8);
        enabled = true;
        BPPAudioBankTick(82, NO);
        Expect(@"vo_lru=skipped(cap=4,ord=0,nod=0)");
        assert(bindings == 2 && events.count == 9);
        UnityRuntimeCacheDestroy(&runtimeCache);
    }
    return 0;
}
