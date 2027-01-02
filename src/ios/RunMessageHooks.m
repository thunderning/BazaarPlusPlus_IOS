#import "RunMessageHooks.h"
#import "NativeReplay.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <stdatomic.h>

typedef Object *(*Handler)(Object *, Object *, const MethodInfo *);
static Handler original[4];
static BPPRunObserver observers[8];
static atomic_uint subscriberCount;

BOOL BPPSubscribeRunMessages(BPPRunObserver observer) {
    if (!observer || !NSThread.isMainThread) return NO;
    unsigned count = atomic_load(&subscriberCount);
    for (unsigned i = 0; i < count; i++) if (observers[i] == observer) return YES;
    if (count >= sizeof(observers)/sizeof(*observers)) return NO;
    observers[count] = observer;
    atomic_store(&subscriberCount, count+1);
    return YES;
}

static Object *Dispatch(BPPRunMessage kind, Object *self, Object *message, const MethodInfo *method) {
    if (message && !NativeReplayPlaybackActive()) {
        unsigned count = atomic_load(&subscriberCount);
        for (unsigned i = 0; i < count; i++) {
            @try { observers[i](kind, message); }
            @catch (NSException *error) { BPPDebugLog(@"run", @"projection=failed"); }
        }
    }
    return original[kind](self, message, method);
}

#define TAP(name, kind) static Object *name(Object *self, Object *msg, const MethodInfo *m) { \
    return Dispatch(kind, self, msg, m); }
TAP(Initialized, BPPInitialized)
TAP(StateSync, BPPStateSync)
TAP(GameSim, BPPGameSim)
TAP(CombatSim, BPPCombatSim)

static bool Region(const void *pointer, size_t length, vm_prot_t required) {
    typedef kern_return_t (*Query)(vm_map_t, mach_vm_address_t *, mach_vm_size_t *, vm_region_flavor_t,
                                   vm_region_info_t, mach_msg_type_number_t *, mach_port_t *);
    Query query = (Query)dlsym(RTLD_DEFAULT, "mach_vm_region");
    if (!query || !pointer) return false;
    mach_vm_address_t start = (uintptr_t)pointer, address = start;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t region;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = query(mach_task_self(), &address, &size, VM_REGION_BASIC_INFO_64,
                                 (vm_region_info_t)&region, &count, &object);
    if (object) mach_port_deallocate(mach_task_self(), object);
    return result == KERN_SUCCESS && (region.protection & required) == required &&
        address <= start && size >= length && start - address <= size - length;
}

static bool Framework(const void *pointer) {
    Dl_info image;
    return dladdr(pointer, &image) && strstr(image.dli_fname ?: "", "UnityFramework");
}

static _Atomic(const char *) health = "pending";

const char *BPPRunMessageHooksHealthStatus(void) {
    return health;
}

static bool Compatible(void) {
    NSBundle *app = NSBundle.mainBundle;
    NSString *version = [app objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *build = [app objectForInfoDictionaryKey:@"CFBundleVersion"];
    if (!(([version isEqual:@"1.0.14"] && [build isEqual:@"13629"]) ||
          ([version isEqual:@"1.0.15"] && [build isEqual:@"13671"]))) {
        health = "degraded-unsupported";
        return false;
    }
    health = "degraded-guard";
    const uint8_t *lookup = (const uint8_t *)unity.object_get_virtual_method;
    if (!Framework(lookup) || !Region(lookup, 4, VM_PROT_READ)) return false;
    uint32_t branch;
    memcpy(&branch, lookup, 4);
    if ((branch & 0xfc000000) != 0x14000000) return false;
    const uint32_t expected[] = {0xf9400008, 0x7940a269, 0x8b091108, 0x91050108, 0xf9400114};
    const uint8_t *code = lookup + ((int32_t)(branch << 6) >> 4) + 0xc0;
    return Framework(code) && Region(code, sizeof(expected), VM_PROT_READ) &&
        !memcmp(code, expected, sizeof(expected));
}

static BOOL InstallEntry(const MethodInfo *method, void *replacement, void **originalSlot, BOOL privateVoid) {
    if (!NSThread.isMainThread || !method || !replacement || !originalSlot || *originalSlot ||
        !BindUnity() || strcmp(health, "ok") ||
        !Region(method, 2 * sizeof(void *), VM_PROT_READ | VM_PROT_WRITE)) return NO;
    if (privateVoid) {
        const Type *result = unity.method_get_return_type(method);
        if (!result || unity.class_from_type(result) != FindClass("System", "Void") ||
            unity.method_get_flags(method, NULL) != 0x81) return NO;
    }
    void **entry = (void **)method;
    void *fn = __atomic_load_n(entry, __ATOMIC_ACQUIRE);
    if (!fn || !Framework(fn) || !Region(fn, 4, VM_PROT_READ | VM_PROT_EXECUTE) ||
        entry[1] != fn) return NO;
    __atomic_store_n(originalSlot, fn, __ATOMIC_RELEASE);
    if (__atomic_compare_exchange_n(entry, &fn, replacement, false, __ATOMIC_RELEASE, __ATOMIC_RELAXED))
        return YES;
    __atomic_store_n(originalSlot, NULL, __ATOMIC_RELEASE);
    return NO;
}

BOOL BPPInstallPrivateVoidHook(const MethodInfo *method, void *replacement, void **originalSlot) {
    return InstallEntry(method, replacement, originalSlot, YES);
}

BOOL BPPInstallAnimationHook(const MethodInfo *method, void *replacement, void **originalSlot) {
    return InstallEntry(method, replacement, originalSlot, NO);
}

void BPPInstallRunMessageHooks(void) {
    static unsigned mask;
    static int supported = -1;
    if (mask == 15 || !NSThread.isMainThread || !BindUnity()) return;
    if (supported < 0) supported = Compatible();
    if (!supported) return;
    static const char *names[] = {"RunInitializedHandler","GameStateHandler","GameSimHandler","CombatSimHandler"};
    static const Handler taps[] = {Initialized,StateSync,GameSim,CombatSim};
    unsigned before = mask;
    for (unsigned i = 0; i < 4; i++) {
        if (original[i]) continue;
        ClassInfo *type = FindClass("TheBazaar", names[i]);
        if (!type) continue;
        // Method discovery prepares the vtable before the first dispatch.
        const MethodInfo *m = Method(type, "HandleMessage", 1);
        if (!m || !unity.class_is_inited(type) || unity.method_get_class(m) != type ||
            !(unity.method_get_flags(m, NULL) & 0x40) || !Region(m, 0x52, VM_PROT_READ) ||
            unity.class_from_type(unity.method_get_return_type(m)) != FindClass("System.Threading.Tasks","Task")) continue;
        uint16_t slot;
        memcpy(&slot, (const uint8_t *)m + 0x50, sizeof(slot));
        if (slot != 5) continue;
        struct Entry { Handler fn; const MethodInfo *method; };
        struct Entry *entry = (void *)((uint8_t *)type + 0x138 + slot * sizeof(*entry));
        if (!Region(entry, sizeof(*entry), VM_PROT_READ | VM_PROT_WRITE) ||
            entry->method != m || !entry->fn || !Framework(entry->fn)) continue;
        original[i] = entry->fn;
        __atomic_store_n(&entry->fn, taps[i], __ATOMIC_RELEASE);
        mask |= 1u << i;
    }
    if (mask == 15) health = "ok";
    if (mask != before) BPPDebugLog(@"run", [NSString stringWithFormat:@"handlers=%u", mask]);
}
