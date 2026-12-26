#import "AudioBankSupervisor.h"
#import "AudioBankPolicy.h"
#import "UnityRuntime.h"
#import <mach/mach.h>
#include <string.h>

static double nextAudioTick;
static GCHandle audioManager;
static BPPAudioIdleState audioIdle;

void BPPAudioBankReset(void) {
    BPPAudioConfirmIdle(&audioIdle, false);
}

static double AudioFootprintMB(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t size = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &size) != KERN_SUCCESS ||
        size < TASK_VM_INFO_REV1_COUNT) return -1;
    return info.phys_footprint / (1024.0 * 1024.0);
}

static BOOL AudioCollectionEmpty(Object *collection) {
    int32_t count;
    return UnityUnboxInt32(Get(collection, "get_Count"), &count) && count == 0;
}

static void TuneVoiceCache(Object *manager) {
    Object *lru = UnityFieldObject(manager, "_voBankLru");
    if (UnityIsKind(lru, FindClass("", "VOBankLru")) &&
        AudioCollectionEmpty(UnityFieldObject(lru, "_order")) &&
        AudioCollectionEmpty(UnityFieldObject(lru, "_nodes")) &&
        UnityReplaceInt32Field(lru, "_capacity", 8, 4)) {
        BPPDebugLog(@"audio", @"vo_lru=4");
    } else {
        BPPDebugLog(@"audio", @"vo_lru=skipped");
    }
}

// Keep the NSString storage alive until the last native comparison/unload.
static const char *AudioBankNameUTF8(Object *key, NSMutableArray<NSString *> *storage) {
    NSString *name = UnityManagedString(key);
    const char *bytes = name.UTF8String;
    // Never pass a truncated key back through il2cpp_string_new.
    if (!bytes || strlen(bytes) != [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return NULL;
    [storage addObject:name];
    return bytes;
}

static const char *const protectedFields[] = {
    "MasterBank", "MasterAssetBank", "MasterStringsBank", "CommonBank", "CommonAssetBank", "_boardAudioBank"
};
enum { AudioCoreCount = sizeof protectedFields / sizeof *protectedFields };

typedef struct {
    NSMutableArray<NSString *> *__unsafe_unretained storage;
    const char *core[AudioCoreCount];
} AudioSweep;

static BOOL ReadAudioCore(Object *manager, AudioSweep *sweep) {
    for (size_t i = 0; i < AudioCoreCount; i++) {
        Object *key = NULL;
        if (!UnityReadReferenceField(manager, protectedFields[i], &key)) return NO;
        sweep->core[i] = key ? AudioBankNameUTF8(key, sweep->storage) : NULL;
        if (key && !sweep->core[i]) return NO;
    }
    return YES;
}

static const MethodInfo *AudioPairMethod(Object *manager, const char *name, ClassInfo *second) {
    const MethodInfo *method = Overload(unity.object_get_class(manager), name, 2, 1, second);
    if (!method || (unity.method_get_flags(method, NULL) & 0x10) ||
        unity.class_from_type(unity.method_get_param(method, 0)) != FindClass("System", "String")) return NULL;
    return method;
}

static BOOL AudioBankLoaded(Object *manager, Object *key) {
    const MethodInfo *method = AudioPairMethod(manager, "IsBankLoaded", FindClass("System", "Boolean"));
    bool includePending = false;
    return key && UnityUnboxBool(Call(method, manager, (void *[]){key, &includePending}, NULL));
}

static unsigned SweepAudioMusic(Object *manager, const AudioSweep *sweep) {
    Object *banks = UnityFieldObject(manager, "Banks");
    if (!banks) return 0;
    ClassInfo *dictionary = unity.object_get_class(banks);
    ClassInfo *bankType = FindClass("Assets.Scripts.Audio", "FModBank");
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(dictionary, "TryGetValue", 2, 0, stringType);
    const MethodInfo *unload = AudioPairMethod(manager, "UnloadRegisteredBank", dictionary);
    if (!bankType || !lookup || !unload) return 0;

    // KeyCollection.CopyTo finishes before lookup. Snapshot values by key,
    // without assuming that two separate collection views have the same order.
    NSArray<NSValue *> *keys = UnityObjectsInList(Get(banks, "get_Keys"), stringType);
    Object *values[128] = {0}; // UnityObjectsInList bounds its snapshots to 128.
    const char *music[128];
    if (!keys.count || keys.count > sizeof values / sizeof *values) return 0;
    for (NSUInteger i = 0; i < keys.count; i++) {
        void *args[] = {keys[i].pointerValue, &values[i]};
        if (!UnityUnboxBool(Call(lookup, banks, args, NULL))) return 0;
    }
    size_t count = 0;
    for (NSUInteger i = 0; i < keys.count; i++) {
        if (UnityIsKind(values[i], bankType) &&
            [UnityEnumName(Get(values[i], "get_Type")) isEqualToString:@"Music"])
            music[count++] = AudioBankNameUTF8(keys[i].pointerValue, sweep->storage);
    }
    count = BPPAudioSelectMusicBanks(music, count, sweep->core, AudioCoreCount, NULL, 0);
    unsigned removed = 0;
    for (size_t i = 0; i < count; i++) {
        Object *key = unity.string_new(music[i]);
        if (!AudioBankLoaded(manager, key)) continue;
        BOOL ok = NO;
        Call(unload, manager, (void *[]){key, banks}, &ok);
        if (!ok) {
            BPPAudioBankReset();
            break;
        }
        removed++;
    }
    return removed;
}

static unsigned SweepAudioTutorial(Object *manager, const AudioSweep *sweep) {
    Object *metadata = UnityFieldObject(manager, "TutorialBank");
    Object *asset = UnityFieldObject(manager, "TutorialAssetBank");
    if (BPPAudioIsProtectedBank(AudioBankNameUTF8(metadata, sweep->storage), sweep->core, AudioCoreCount) ||
        BPPAudioIsProtectedBank(AudioBankNameUTF8(asset, sweep->storage), sweep->core, AudioCoreCount) ||
        !AudioBankLoaded(manager, metadata) || !AudioBankLoaded(manager, asset)) return 0;
    Object *player = UnityFieldObject(manager, "VOPlayer");
    if (!UnityIsKind(player, FindClass("", "VOPlayer"))) return 0;
    Object *playing = Get(player, "IsTutorialVOPlaying");
    if (!UnityIsClass(playing, "Boolean") || UnityUnboxBool(playing)) return 0;
    const MethodInfo *unload = AudioPairMethod(manager, "UnloadBank", FindClass("System", "String"));
    BOOL ok = NO;
    Call(unload, manager, (void *[]){metadata, asset}, &ok);
    if (!ok) BPPAudioBankReset();
    return ok ? 2 : 0;
}

void BPPAudioBankTick(double now, BOOL lobby) {
    if (now < nextAudioTick) return;
    nextAudioTick = now + 1.5;
    Object *manager = UnityService("", "SoundManager");
    BOOL quitting = YES;
    if (!manager || !UnityReadStaticBool(FindClass("", "SoundManager"), "_quitting", &quitting) || quitting) {
        BPPAudioBankReset();
        if (audioManager) unity.gchandle_free(audioManager);
        audioManager = 0;
        return;
    }
    if (!audioManager || unity.gchandle_get_target(audioManager) != manager) {
        BPPAudioBankReset();
        if (audioManager) unity.gchandle_free(audioManager);
        audioManager = unity.gchandle_new(manager, false);
        if (!audioManager) return;
        TuneVoiceCache(manager);
    }

    BOOL quiet = lobby && AudioCollectionEmpty(UnityFieldObject(manager, "_inFlightBankLoads")) &&
        AudioCollectionEmpty(UnityFieldObject(manager, "_inFlightVOBankLoads"));
    Object *track = NULL;
    BOOL sweepMusic = BPPAudioConfirmIdle(&audioIdle, quiet &&
        UnityReadReferenceField(manager, "PlayingSoundTrackSO", &track) && !track);
    if (!quiet) return;
    __attribute__((objc_precise_lifetime)) NSMutableArray *storage = [NSMutableArray array];
    AudioSweep sweep = {.storage = storage};
    if (!ReadAudioCore(manager, &sweep)) {
        BPPAudioBankReset();
        return;
    }
    double before = AudioFootprintMB();
    unsigned music = sweepMusic ? SweepAudioMusic(manager, &sweep) : 0;
    unsigned tutorial = SweepAudioTutorial(manager, &sweep);
    if (music || tutorial) {
        BPPDebugLog(@"audio", [NSString stringWithFormat:
            @"music=%u tutorial=%u footprint_mb=%.1f->%.1f", music, tutorial, before, AudioFootprintMB()]);
    }
}
