#import "AudioBankSupervisor.h"
#import "AudioBankPolicy.h"
#import "UnityRuntime.h"
#ifdef __APPLE__
#import <mach/mach.h>
#endif
#include <string.h>

static double nextAudioTick;
static GCHandle audioManager;
static BPPAudioIdleState audioIdle;
static NSString *voiceCacheStatus;
static NSString *lastBindingStatus;
static NSString *lastLobbyStatus;

// Binding and lobby observations can occur on the same tick. A shared last
// message would alternate between them and defeat transition-only logging.
static void AudioTransition(NSString *__strong *last, NSString *status) {
    if ([*last isEqualToString:status]) return;
    *last = status;
    BPPDebugLog(@"audio", status);
}

void BPPAudioBankReset(void) {
    BPPAudioConfirmIdle(&audioIdle, false);
    lastLobbyStatus = nil;
}

static double AudioFootprintMB(void) {
#ifdef __APPLE__
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t size = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &size) != KERN_SUCCESS ||
        size < TASK_VM_INFO_REV1_COUNT) return -1;
    return info.phys_footprint / (1024.0 * 1024.0);
#else
    return -1;
#endif
}

static int32_t AudioCollectionCount(Object *collection) {
    int32_t count;
    return UnityUnboxInt32(Get(collection, "get_Count"), &count) && count >= 0 ? count : -1;
}

static NSString *TuneVoiceCache(Object *manager) {
    Object *lru = UnityFieldObject(manager, "_voBankLru");
    int32_t capacity = -1, order = -1, nodes = -1;
    if (UnityIsKind(lru, FindClass("", "VOBankLru"))) {
        UnityFieldInt32(lru, "_capacity", &capacity);
        order = AudioCollectionCount(UnityFieldObject(lru, "_order"));
        nodes = AudioCollectionCount(UnityFieldObject(lru, "_nodes"));
        if (order == 0 && nodes == 0 && capacity == 8 &&
            UnityReplaceInt32Field(lru, "_capacity", 8, 4)) return @"vo_lru=4";
    }
    return [NSString stringWithFormat:@"vo_lru=skipped(cap=%d,ord=%d,nod=%d)", capacity, order, nodes];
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
        void *args[] = {[keys objectAtIndex:i].pointerValue, &values[i]};
        if (!UnityUnboxBool(Call(lookup, banks, args, NULL))) return 0;
    }
    size_t count = 0;
    for (NSUInteger i = 0; i < keys.count; i++) {
        if (UnityIsKind(values[i], bankType) &&
            [UnityEnumName(Get(values[i], "get_Type")) isEqualToString:@"Music"])
            music[count++] = AudioBankNameUTF8([keys objectAtIndex:i].pointerValue, sweep->storage);
    }
    count = BPPAudioSelectMusicBanks(music, count, sweep->core, AudioCoreCount, NULL, 0);
    unsigned removed = 0;
    for (size_t i = 0; i < count; i++) {
        Object *key = unity.string_new(music[i]);
        if (!AudioBankLoaded(manager, key)) continue;
        BOOL ok = NO;
        Call(unload, manager, (void *[]){key, banks}, &ok);
        if (!ok) {
            BPPAudioConfirmIdle(&audioIdle, false);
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
    if (!ok) BPPAudioConfirmIdle(&audioIdle, false);
    return ok ? 2 : 0;
}

static Object *ResolveAudioManager(BOOL debug) {
    Object *manager = UnityService("", "SoundManager");
    ClassInfo *owner = FindClass("", "SoundManager");
    NSString *source = manager ? @"service" : @"scene";
    if (!manager) manager = UnityActiveInstance(owner);
    BOOL quitting = YES;
    UnityBoolRead read = UnityReadBoolWithColdDefault(owner, manager, "_quitting", &quitting);
    if (read == UnityBoolUnavailable || quitting) {
        BPPAudioBankReset();
        if (audioManager) unity.gchandle_free(audioManager);
        audioManager = 0;
        if (debug) {
            NSString *status = !manager ? @"wait mgr=0 quit_ok=0" :
                [NSString stringWithFormat:@"wait mgr=1 quit_ok=%d quit=%d src=%@",
                    read != UnityBoolUnavailable, read == UnityBoolUnavailable ? -1 : quitting, source];
            AudioTransition(&lastBindingStatus, status);
        }
        return NULL;
    }
    if (!audioManager || unity.gchandle_get_target(audioManager) != manager) {
        BPPAudioBankReset();
        if (audioManager) unity.gchandle_free(audioManager);
        audioManager = unity.gchandle_new(manager, false);
        if (!audioManager) {
            if (debug) AudioTransition(&lastBindingStatus, @"wait mgr=1 quit_ok=1 quit=0 handle=0");
            return NULL;
        }
        voiceCacheStatus = TuneVoiceCache(manager);
    }
    if (debug) {
        NSString *via = read == UnityBoolColdDefault ? @"cold" : read == UnityBoolStatic ? @"static" : @"instance";
        AudioTransition(&lastBindingStatus, [NSString stringWithFormat:
            @"ready src=%@ quit=0 %@ via=%@", source, voiceCacheStatus, via]);
    }
    return manager;
}

void BPPAudioBankTick(double now, BOOL lobby) {
    if (now < nextAudioTick) return;
    nextAudioTick = now + 1.5;
    BOOL debug = BPPDebugLogIsEnabled();
    if (!debug) {
        lastBindingStatus = nil;
        lastLobbyStatus = nil;
    }
    Object *manager = ResolveAudioManager(debug);
    if (!manager) return;
    if (!lobby) {
        BPPAudioBankReset();
        return;
    }

    int32_t loads = AudioCollectionCount(UnityFieldObject(manager, "_inFlightBankLoads"));
    int32_t voLoads = AudioCollectionCount(UnityFieldObject(manager, "_inFlightVOBankLoads"));
    BOOL quiet = loads == 0 && voLoads == 0;
    Object *track = NULL;
    BOOL trackKnown = (quiet || debug) && UnityReadReferenceField(manager, "PlayingSoundTrackSO", &track);
    BOOL sweepMusic = BPPAudioConfirmIdle(&audioIdle, quiet && trackKnown && !track);
    int32_t banks = debug ? AudioCollectionCount(UnityFieldObject(manager, "Banks")) : -1;
    unsigned music = 0, tutorial = 0;
    int coreOK = -1;
    double before = -1;
    if (quiet) {
        __attribute__((objc_precise_lifetime)) NSMutableArray *storage = [NSMutableArray array];
        AudioSweep sweep = {.storage = storage};
        coreOK = ReadAudioCore(manager, &sweep);
        if (coreOK) {
            if (debug) before = AudioFootprintMB();
            if (sweepMusic) music = SweepAudioMusic(manager, &sweep);
            tutorial = SweepAudioTutorial(manager, &sweep);
        } else {
            BPPAudioConfirmIdle(&audioIdle, false);
        }
    }
    if (!debug) return;
    AudioTransition(&lastLobbyStatus, [NSString stringWithFormat:
        @"lobby quiet=%d track=%d banks=%d music=%u tut=%u loads=%d vo=%d core=%d",
        quiet, trackKnown ? track != NULL : -1, banks, music, tutorial, loads, voLoads, coreOK]);
    if (music || tutorial) {
        BPPDebugLog(@"audio", [NSString stringWithFormat:
            @"music=%u tutorial=%u footprint_mb=%.1f->%.1f", music, tutorial, before, AudioFootprintMB()]);
    }
}
