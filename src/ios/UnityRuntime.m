#import "UnityRuntime.h"
#import "UnityRuntimeCache.h"
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#include <stdatomic.h>

#ifndef BPP_AUDIO_TEST
#import "DebugLog.h"
#import "DiagnosticExport.h"
#import "QoL.h"

static NSString *const DebugPreference = @"BPPDiagnosticDebugLog";
// -1 before preferences are loaded, 0 when disabled, positive IDs isolate queued sessions.
static atomic_int debugSession = -1;
static dispatch_queue_t DebugQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("bpp.diagnostics", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSString *DebugCache(void) {
    return [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject.path;
}

void BPPDiagnosticSnapshotAsync(BOOL contents, void (^completion)(NSString *, NSDictionary *)) {
    // Initialize preferences first so startup session/settings writes precede the snapshot.
    BOOL enabled = BPPDebugLogIsEnabled();
    dispatch_async(DebugQueue(), ^{
        NSString *cache = DebugCache();
        completion(cache, BPPDiagnosticSnapshot(cache, enabled, contents));
    });
}

static void EnqueueDebug(int session, NSString *tag, NSString *message) {
    dispatch_async(DebugQueue(), ^{
        static int active;
        static NSMutableDictionary *recent;
        static NSString *directory;
        if (session != atomic_load(&debugSession)) return;
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        if (active != session) {
            directory = DebugCache();
            recent = [NSMutableDictionary dictionary];
            if (!BPPDebugWrite(YES, directory, @BPP_BUILD_MARKER, recent, now, nil,
                               session == 1 ? @"start" : @"toggle")) return;
            active = session;
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            NSString *settings = [NSString stringWithFormat:@"fpsMode=%d preview=%d scale=%d rank=%d",
                BPPFramePreference(defaults), BPPPreviewPercent(defaults),
                ScalePercent([defaults integerForKey:BPPScale]), BPPRankPreference(defaults)];
            BPPDebugWrite(session == atomic_load(&debugSession), directory, @BPP_BUILD_MARKER,
                          recent, now, @"settings", settings);
        }
        if (tag) BPPDebugWrite(session == atomic_load(&debugSession), directory, @BPP_BUILD_MARKER,
                               recent, now, tag, message);
    });
}

static void BeginDebugSession(int session) {
    atomic_store(&debugSession, session);
    EnqueueDebug(session, nil, nil);
}

static int CurrentDebugSession(void) {
    int session = atomic_load(&debugSession);
    if (session >= 0) return session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if ([NSUserDefaults.standardUserDefaults boolForKey:DebugPreference]) BeginDebugSession(1);
        else atomic_store(&debugSession, 0);
    });
    return atomic_load(&debugSession);
}

BOOL BPPDebugLogIsEnabled(void) {
    return CurrentDebugSession() > 0;
}

void BPPDebugLogSetEnabled(BOOL enabled) {
    @synchronized (DebugPreference) {
        static int nextSession = 2;
        if (BPPDebugLogIsEnabled() == enabled) return;
        [NSUserDefaults.standardUserDefaults setBool:enabled forKey:DebugPreference];
        if (enabled) BeginDebugSession(nextSession++);
        else atomic_store(&debugSession, 0);
    }
}

void BPPDebugLog(NSString *tag, NSString *message) {
    int session = CurrentDebugSession();
    if (session > 0) EnqueueDebug(session, tag, message);
}

#endif

UnityApi unity;

static BOOL unityBound;
static UnityRuntimeCache runtimeCache;
static void (*fnFieldSetValueObject)(Object *, FieldInfo *, Object *);
static void (*fnGCWriteBarrierSetField)(Object *, void **, void *);

BOOL BindUnity(void) {
    if (unityBound) return unity.domain_get() && unity.thread_current();
#define BIND(name, result, args) \
    if (!unity.name) unity.name = (__typeof__(unity.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!unity.name) return NO;
    UNITY_API(BIND)
#undef BIND
    if (!fnFieldSetValueObject) {
        fnFieldSetValueObject = (__typeof__(fnFieldSetValueObject))dlsym(RTLD_DEFAULT, "il2cpp_field_set_value_object");
    }
    if (!fnGCWriteBarrierSetField) {
        fnGCWriteBarrierSetField = (__typeof__(fnGCWriteBarrierSetField))dlsym(RTLD_DEFAULT, "il2cpp_gc_wbarrier_set_field");
    }
    UnityRuntimeCacheInit(&runtimeCache);
    unityBound = YES;
    return unity.domain_get() && unity.thread_current();
}

ClassInfo *FindClass(const char *space, const char *name) {
    if (!name) return NULL;
    const char *sp = space ?: "";
    void *cached = NULL;
    UnityCacheLookupResult hit = UnityCacheFindClass(&runtimeCache, sp, name, &cached);
    if (hit == UNITY_CACHE_HIT) return (ClassInfo *)cached;
    if (hit == UNITY_CACHE_MISS) return NULL;

    size_t count = 0;
    const Assembly **assemblies = unity.domain_get_assemblies(unity.domain_get(), &count);
    for (size_t i = 0; assemblies && i < count; i++) {
        ClassInfo *klass = unity.class_from_name(unity.assembly_get_image(assemblies[i]), sp, name);
        if (klass) {
            UnityCachePutClass(&runtimeCache, sp, name, klass, true);
            return klass;
        }
    }
    UnityCachePutClass(&runtimeCache, sp, name, NULL, false);
    return NULL;
}

ClassInfo *FindClassIn2(const char *ns1, const char *ns2, const char *name) {
    return FindClass(ns1, name) ?: FindClass(ns2, name);
}

ClassInfo *FindClassIn3(const char *ns1, const char *ns2, const char *ns3, const char *name) {
    return FindClass(ns1, name) ?: FindClass(ns2, name) ?: FindClass(ns3, name);
}

const MethodInfo *Method(ClassInfo *klass, const char *name, int count) {
    if (!klass || !name) return NULL;
    const void *cached = NULL;
    UnityCacheLookupResult hit = UnityCacheFindMethod(&runtimeCache, klass, name, count, &cached);
    if (hit == UNITY_CACHE_HIT) return (const MethodInfo *)cached;
    if (hit == UNITY_CACHE_MISS) return NULL;

    const MethodInfo *method = unity.class_get_method_from_name(klass, name, count);
    UnityCachePutMethod(&runtimeCache, klass, name, count, method, method != NULL);
    return method;
}

const MethodInfo *Overload(ClassInfo *owner, const char *name, int count, unsigned index, ClassInfo *parameter) {
    if (!owner || !name || !parameter) return NULL;
    const void *cached = NULL;
    UnityCacheLookupResult hit = UnityCacheFindOverload(&runtimeCache, owner, name, count, index, parameter, &cached);
    if (hit == UNITY_CACHE_HIT) return (const MethodInfo *)cached;
    if (hit == UNITY_CACHE_MISS) return NULL;

    void *iter = NULL;
    const MethodInfo *method;
    while ((method = unity.class_get_methods(owner, &iter))) {
        if (unity.method_get_param_count(method) == (uint32_t)count &&
            strcmp(unity.method_get_name(method), name) == 0 &&
            unity.class_from_type(unity.method_get_param(method, index)) == parameter) {
            UnityCachePutOverload(&runtimeCache, owner, name, count, index, parameter, method, true);
            return method;
        }
    }
    UnityCachePutOverload(&runtimeCache, owner, name, count, index, parameter, NULL, false);
    return NULL;
}

Object *Call(const MethodInfo *method, void *object, void **args, BOOL *succeeded) {
    Exception *exception = NULL;
    Object *value = method ? unity.runtime_invoke(method, object, args, &exception) : NULL;
    if (succeeded) *succeeded = method && !exception;
    return exception ? NULL : value;
}

Object *Get(Object *object, const char *getter) {
    return (object && getter) ? Call(Method(unity.object_get_class(object), getter, 0), object, NULL, NULL) : NULL;
}

void UnitySetArg(Object *target, const char *name, void *arg) {
    if (!target || !name) return;
    void *args[] = {arg};
    Call(Method(unity.object_get_class(target), name, 1), target, args, NULL);
}

void UnitySetProperty(Object *target, const char *name, void *value) {
    if (!target || !name || !value) return;
    void *args[] = {value};
    Call(Method(unity.object_get_class(target), name, 1), target, args, NULL);
}

static BOOL ResolveCachedField(ClassInfo *klass, const char *name, UnityCachedField *outField) {
    if (!klass || !name) return NO;
    UnityCacheLookupResult hit = UnityCacheFindField(&runtimeCache, klass, name, outField);
    if (hit == UNITY_CACHE_HIT) return YES;
    if (hit == UNITY_CACHE_MISS) return NO;

    FieldInfo *field = unity.class_get_field_from_name(klass, name);
    if (!field) {
        UnityCachePutField(&runtimeCache, klass, name, NULL, false);
        return NO;
    }

    UnityCachedField info;
    memset(&info, 0, sizeof(info));
    info.field = field;
    info.offset = unity.field_get_offset(field);
    int flags = unity.field_get_flags(field);
    info.isStatic = (flags & 0x50) ? 1 : 0; // FIELD_ATTRIBUTE_STATIC (0x10) | FIELD_ATTRIBUTE_LITERAL (0x40)
    info.ownerIsValue = unity.class_is_valuetype(klass) ? 1 : 0;
    const Type *type = unity.field_get_type(field);
    ClassInfo *fieldClass = type ? unity.class_from_type(type) : NULL;
    info.fieldIsValue = (fieldClass && unity.class_is_valuetype(fieldClass)) ? 1 : 0;
    if (!info.fieldIsValue) {
        info.kind = UNITY_FIELD_KIND_REF;
    } else if (fieldClass == FindClass("System", "Boolean")) {
        info.kind = UNITY_FIELD_KIND_BOOL;
        info.valueSize = 1;
    } else if (fieldClass == FindClass("System", "Int32")) {
        info.kind = UNITY_FIELD_KIND_INT32;
        info.valueSize = 4;
    } else if (fieldClass == FindClass("System", "Single")) {
        info.kind = UNITY_FIELD_KIND_FLOAT;
        info.valueSize = 4;
    } else {
        info.kind = UNITY_FIELD_KIND_OTHER;
    }

    UnityCachePutField(&runtimeCache, klass, name, &info, true);
    if (outField) *outField = info;
    return YES;
}

Object *UnityFieldObject(Object *object, const char *name) {
    if (!object || !name) return NULL;
    UnityCachedField info;
    if (!ResolveCachedField(unity.object_get_class(object), name, &info)) return NULL;
    if (!info.ownerIsValue && !info.isStatic && !info.fieldIsValue && info.offset >= sizeof(void *) * 2) {
        Object *value = NULL;
        memcpy(&value, (const uint8_t *)object + info.offset, sizeof(value));
        return value;
    }
    return unity.field_get_value_object((FieldInfo *)info.field, object);
}

// Unlike UnityFieldObject, report missing metadata separately from a null reference.
BOOL UnityReadReferenceField(Object *object, const char *name, Object **outValue) {
    UnityCachedField info;
    if (!object || !outValue || !ResolveCachedField(unity.object_get_class(object), name, &info) ||
        info.ownerIsValue || info.isStatic || info.fieldIsValue || info.offset < 2 * sizeof(void *)) return NO;
    const Type *type = unity.field_get_type((FieldInfo *)info.field);
    if (!type || !unity.class_from_type(type)) return NO;
    memcpy(outValue, (const uint8_t *)object + info.offset, sizeof(*outValue));
    return YES;
}

UnityBoolRead UnityReadBoolWithColdDefault(ClassInfo *owner, Object *instance,
                                         const char *name, BOOL *outValue) {
    UnityCachedField info;
    if (!outValue || !UnityIsKind(instance, owner) || !ResolveCachedField(owner, name, &info) ||
        info.kind != UNITY_FIELD_KIND_BOOL) return UnityBoolUnavailable;
    if (!info.isStatic)
        return UnityFieldBool(instance, name, outValue) ? UnityBoolInstance : UnityBoolUnavailable;
    // A live instance can precede static initialization. Do not trigger .cctor.
    if (!unity.class_is_inited(owner)) {
        *outValue = NO;
        return UnityBoolColdDefault;
    }
    uint8_t value = 0xff;
    unity.field_static_get_value((FieldInfo *)info.field, &value);
    if (value > 1) return UnityBoolUnavailable;
    *outValue = value != 0;
    return UnityBoolStatic;
}

BOOL UnityReplaceInt32Field(Object *object, const char *name, int32_t expected, int32_t replacement) {
    UnityCachedField info;
    if (!object || !ResolveCachedField(unity.object_get_class(object), name, &info) ||
        info.ownerIsValue || info.isStatic || info.kind != UNITY_FIELD_KIND_INT32 ||
        info.offset < 2 * sizeof(void *) || info.offset % sizeof(int32_t)) return NO;
    uint8_t *address = (uint8_t *)object + info.offset;
    int32_t current;
    memcpy(&current, address, sizeof current);
    if (current != expected) return NO;
    memcpy(address, &replacement, sizeof replacement);
    return YES;
}

BOOL UnityFieldBool(Object *object, const char *name, BOOL *outValue) {
    if (!object || !name) return NO;
    UnityCachedField info;
    if (!ResolveCachedField(unity.object_get_class(object), name, &info)) return NO;
    if (!info.ownerIsValue && !info.isStatic && info.kind == UNITY_FIELD_KIND_BOOL &&
        info.offset >= sizeof(void *) * 2) {
        bool v = false;
        memcpy(&v, (const uint8_t *)object + info.offset, sizeof(v));
        if (outValue) *outValue = v ? YES : NO;
        return YES;
    }
    Object *boxed = unity.field_get_value_object((FieldInfo *)info.field, object);
    if (!UnityIsClass(boxed, "Boolean")) return NO;
    if (outValue) *outValue = *(const bool *)unity.object_unbox(boxed) ? YES : NO;
    return YES;
}

BOOL UnityFieldInt32(Object *object, const char *name, int32_t *outValue) {
    if (!object || !name) return NO;
    UnityCachedField info;
    if (!ResolveCachedField(unity.object_get_class(object), name, &info)) return NO;
    if (!info.ownerIsValue && !info.isStatic && info.kind == UNITY_FIELD_KIND_INT32 &&
        info.offset >= sizeof(void *) * 2) {
        int32_t v = 0;
        memcpy(&v, (const uint8_t *)object + info.offset, sizeof(v));
        if (outValue) *outValue = v;
        return YES;
    }
    Object *boxed = unity.field_get_value_object((FieldInfo *)info.field, object);
    return UnityUnboxInt32(boxed, outValue);
}

BOOL UnityFieldFloat(Object *object, const char *name, float *outValue) {
    if (!object || !name) return NO;
    UnityCachedField info;
    if (!ResolveCachedField(unity.object_get_class(object), name, &info)) return NO;
    if (!info.ownerIsValue && !info.isStatic && info.kind == UNITY_FIELD_KIND_FLOAT &&
        info.offset >= sizeof(void *) * 2) {
        float v = 0.0f;
        memcpy(&v, (const uint8_t *)object + info.offset, sizeof(v));
        if (outValue) *outValue = v;
        return YES;
    }
    Object *boxed = unity.field_get_value_object((FieldInfo *)info.field, object);
    if (!UnityIsClass(boxed, "Single")) return NO;
    if (outValue) *outValue = *(const float *)unity.object_unbox(boxed);
    return YES;
}

Object *UnityStaticProperty(ClassInfo *klass, const char *name) {
    if (!klass || !name) return NULL;
    UnityCachedStaticProp prop;
    UnityCacheLookupResult hit = UnityCacheFindStaticProp(&runtimeCache, klass, name, &prop);
    if (hit == UNITY_CACHE_MISS) return NULL;
    if (hit == UNITY_CACHE_ABSENT) {
        memset(&prop, 0, sizeof(prop));
        prop.hasCctor = Method(klass, ".cctor", 0) != NULL ? 1 : 0;

        char backingBuf[256];
        char getterBuf[256];
        const char *backingName = NULL;
        const char *getterName = NULL;
        int backingLen = snprintf(backingBuf, sizeof(backingBuf), "<%s>k__BackingField", name);
        if (backingLen >= 0 && (size_t)backingLen < sizeof(backingBuf)) {
            backingName = backingBuf;
        }
        int getterLen = snprintf(getterBuf, sizeof(getterBuf), "get_%s", name);
        if (getterLen >= 0 && (size_t)getterLen < sizeof(getterBuf)) {
            getterName = getterBuf;
        }
        FieldInfo *field = backingName
            ? unity.class_get_field_from_name(klass, backingName)
            : unity.class_get_field_from_name(klass, [NSString stringWithFormat:@"<%s>k__BackingField", name].UTF8String);
        if (field && (unity.field_get_flags(field) & 0x10)) {
            const Type *fieldType = unity.field_get_type(field);
            ClassInfo *type = fieldType ? unity.class_from_type(fieldType) : NULL;
            if (!type || unity.class_is_valuetype(type)) {
                UnityCachePutStaticProp(&runtimeCache, klass, name, NULL, false);
                return NULL;
            }
            prop.kind = UNITY_STATIC_PROP_BACKING_REF;
            prop.backingField = field;
        } else {
            const MethodInfo *getter = getterName
                ? Method(klass, getterName, 0)
                : Method(klass, [NSString stringWithFormat:@"get_%s", name].UTF8String, 0);
            if (getter && (unity.method_get_flags(getter, NULL) & 0x10)) {
                prop.kind = UNITY_STATIC_PROP_GETTER;
                prop.getter = getter;
            }
        }
        UnityCachePutStaticProp(&runtimeCache, klass, name, &prop, prop.kind != UNITY_STATIC_PROP_NONE);
        if (prop.kind == UNITY_STATIC_PROP_NONE) return NULL;
    }

    if (!unity.class_is_inited(klass) && prop.hasCctor) return NULL;
    if (prop.kind == UNITY_STATIC_PROP_BACKING_REF) {
        Object *result = NULL;
        unity.field_static_get_value((FieldInfo *)prop.backingField, &result);
        return result;
    }
    if (prop.kind == UNITY_STATIC_PROP_GETTER) {
        return Call((const MethodInfo *)prop.getter, NULL, NULL, NULL);
    }
    return NULL;
}

Object *UnityStaticFieldObject(ClassInfo *klass, const char *name) {
    if (!klass || !name) return NULL;
    for (ClassInfo *cur = klass; cur; cur = unity.class_get_parent(cur)) {
        if (!unity.class_is_inited(cur) && Method(cur, ".cctor", 0)) continue;
        UnityCachedField info;
        if (!ResolveCachedField(cur, name, &info) || !info.isStatic || info.fieldIsValue) continue;
        Object *val = NULL;
        unity.field_static_get_value((FieldInfo *)info.field, &val);
        if (val) return val;
    }
    return NULL;
}

Object *UnityStaticGetter(ClassInfo *klass, const char *name) {
    if (!klass || !name) return NULL;
    for (ClassInfo *cur = klass; cur; cur = unity.class_get_parent(cur)) {
        if (!unity.class_is_inited(cur) && Method(cur, ".cctor", 0)) continue;
        const MethodInfo *m = Method(cur, name, 0);
        if (m && (unity.method_get_flags(m, NULL) & 0x10)) return Call(m, NULL, NULL, NULL);
    }
    return NULL;
}

BOOL UnityStaticSetter1(ClassInfo *klass, const char *name, void *arg) {
    if (!klass || !name) return NO;
    if (!unity.class_is_inited(klass) && Method(klass, ".cctor", 0)) return NO;
    const MethodInfo *m = Method(klass, name, 1);
    if (!m || !(unity.method_get_flags(m, NULL) & 0x10)) return NO;
    BOOL ok = NO;
    void *args[] = {arg};
    Call(m, NULL, args, &ok);
    return ok;
}

BOOL UnityIsClass(Object *object, const char *systemName) {
    return object && systemName && unity.object_get_class(object) == FindClass("System", systemName);
}

BOOL UnityIsKind(Object *object, ClassInfo *klass) {
    return object && klass && unity.class_is_assignable_from(klass, unity.object_get_class(object));
}

BOOL UnityUnboxBool(Object *value) {
    return UnityIsClass(value, "Boolean") && *(const bool *)unity.object_unbox(value);
}

BOOL UnityUnboxInt32(Object *value, int32_t *outValue) {
    if (!UnityIsClass(value, "Int32")) return NO;
    if (outValue) *outValue = *(const int32_t *)unity.object_unbox(value);
    return YES;
}

BOOL UnityReadInt32(Object *value, int32_t *outValue) {
    if (!value) return NO;
    ClassInfo *cls = unity.object_get_class(value);
    if (cls == FindClass("System", "Int32")) {
        if (outValue) *outValue = *(const int32_t *)unity.object_unbox(value);
        return YES;
    }
    if (cls && unity.class_get_parent(cls) == FindClass("System", "Enum")) {
        uint32_t align = 0;
        if (unity.class_value_size(cls, &align) == 4) {
            if (outValue) *outValue = *(const int32_t *)unity.object_unbox(value);
            return YES;
        }
    }
    return NO;
}

NSNumber *UnityBoxedInt(Object *value) {
    if (!UnityIsClass(value, "Int32") && !UnityIsClass(value, "UInt32")) return nil;
    return @(*(const int32_t *)unity.object_unbox(value));
}

NSNumber *UnityBoxedUInt(Object *value) {
    if (!UnityIsClass(value, "Int32") && !UnityIsClass(value, "UInt32")) return nil;
    return @(*(const uint32_t *)unity.object_unbox(value));
}

BOOL UnityUnboxFloat(Object *value, float *outFloat) {
    if (!UnityIsClass(value, "Single")) return NO;
    float v = *(const float *)unity.object_unbox(value);
    if (!isfinite(v)) return NO;
    if (outFloat) *outFloat = v;
    return YES;
}

NSString *UnityManagedString(Object *object) {
    if (!UnityIsClass(object, "String")) return nil;
    int32_t length = unity.string_length(object);
    const uint16_t *chars = unity.string_chars(object);
    return chars && length >= 0 && length <= 16384
        ? [[NSString alloc] initWithCharacters:chars length:(NSUInteger)length] : nil;
}

BOOL UnityIsActiveInHierarchy(Object *component) {
    if (!component) return NO;
    Object *go = Get(component, "get_gameObject");
    return go && UnityUnboxBool(Get(go, "get_activeInHierarchy"));
}

NSString *UnityEnumName(Object *value) {
    if (!value) return nil;
    ClassInfo *cls = unity.object_get_class(value);
    if (!cls || unity.class_get_parent(cls) != FindClass("System", "Enum")) return nil;

    uint32_t align = 0;
    int32_t size = unity.class_value_size(cls, &align);
    int64_t raw = 0;
    BOOL canCache = (size == 1 || size == 2 || size == 4 || size == 8);
    if (canCache) {
        const void *ptr = unity.object_unbox(value);
        if (ptr) {
            if (size == 1) raw = *(const int8_t *)ptr;
            else if (size == 2) raw = *(const int16_t *)ptr;
            else if (size == 4) raw = *(const int32_t *)ptr;
            else raw = *(const int64_t *)ptr;

            void *token = NULL;
            UnityCacheLookupResult hit = UnityCacheFindEnumName(&runtimeCache, cls, raw, &token);
            if (hit == UNITY_CACHE_HIT) return (__bridge NSString *)token;
            if (hit == UNITY_CACHE_MISS) return nil;
        } else {
            canCache = NO;
        }
    }

    const MethodInfo *toString = Method(FindClass("System", "Object"), "ToString", 0);
    NSString *name = toString
        ? UnityManagedString(Call(unity.object_get_virtual_method(value, toString), value, NULL, NULL))
        : nil;
    if (canCache) {
        if (name) {
            UnityCachePutEnumName(&runtimeCache, cls, raw, (__bridge_retained void *)[name copy], true);
        } else {
            UnityCachePutEnumName(&runtimeCache, cls, raw, NULL, false);
        }
    }
    return name;
}

Object *UnityNamedEnum(ClassInfo *enumType, const char *name) {
    if (!enumType || !name) return NULL;
    UnityCachedEnumValue cached;
    UnityCacheLookupResult hit = UnityCacheFindEnumValue(&runtimeCache, enumType, name, &cached);
    if (hit == UNITY_CACHE_HIT) return unity.gchandle_get_target(cached.gcHandle);
    if (hit == UNITY_CACHE_MISS) return NULL;

    ClassInfo *enumClass = FindClass("System", "Enum");
    const MethodInfo *parse = Overload(enumClass, "Parse", 2, 0, FindClass("System", "Type"));
    void *parseArgs[] = {unity.type_get_object(unity.class_get_type(enumType)), unity.string_new(name)};
    Object *level = parseArgs[0] && parseArgs[1] ? Call(parse, NULL, parseArgs, NULL) : NULL;
    if (level && unity.object_get_class(level) == enumType) {
        GCHandle handle = unity.gchandle_new(level, false);
        if (handle) {
            UnityCachedEnumValue entry = {.gcHandle = handle, .rawValue = 0, .valueSize = 0};
            UnityCachePutEnumValue(&runtimeCache, enumType, name, &entry, true);
        }
        return level;
    }
    UnityCachePutEnumValue(&runtimeCache, enumType, name, NULL, false);
    return NULL;
}

NSArray<NSValue *> *UnityObjectsInList(Object *list, ClassInfo *elementType) {
    if (!list || !elementType) return nil;
    ClassInfo *type = unity.object_get_class(list);
    Object *array = list;
    NSUInteger count = 0;
    if (unity.class_get_rank(type) == 1) {
        count = unity.array_length(array);
    } else if (!strcmp(unity.class_get_name(type) ?: "", "List`1")) {
        int32_t size = 0;
        if (!UnityFieldInt32(list, "_size", &size) || size < 0) return nil;
        array = UnityFieldObject(list, "_items");
        count = (NSUInteger)size;
    } else {
        NSNumber *size = UnityBoxedUInt(Get(list, "get_Count"));
        if (!size || size.unsignedIntValue > 128) return nil;
        count = size.unsignedIntValue;
        array = unity.array_new(elementType, count);
        BOOL copied = NO;
        if (array) {
            ClassInfo *arrayType = unity.object_get_class(array);
            const MethodInfo *copy = Overload(type, "CopyTo", 1, 0, arrayType);
            // Dictionary key/value views expose CopyTo(T[], Int32).
            const char *view = unity.class_get_name(type) ?: "";
            if (!copy && (!strcmp(view, "ValueCollection") || !strcmp(view, "KeyCollection"))) {
                copy = Overload(type, "CopyTo", 2, 0, arrayType);
                const Type *indexType = copy ? unity.method_get_param(copy, 1) : NULL;
                ClassInfo *integer = FindClass("System", "Int32");
                if (!indexType || !integer || unity.class_from_type(indexType) != integer) return nil;
            }
            int32_t index = 0;
            void *args[] = {array, &index};
            Call(copy, list, args, &copied);
        }
        if (!copied) return nil;
    }
    if (!array || count > 128 || unity.class_get_rank(unity.object_get_class(array)) != 1 ||
        count > unity.array_length(array)) return nil;
    ClassInfo *element = unity.class_get_element_class(unity.object_get_class(array));
    if (!element || unity.class_is_valuetype(element)) return nil;
    Object *const *entries = (void *)((uint8_t *)array + unity.array_object_header_size());
    NSMutableArray *objects = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        Object *entry = entries[i];
        if (!entry) continue;
        if (!unity.class_is_assignable_from(elementType, unity.object_get_class(entry))) return nil;
        [objects addObject:[NSValue valueWithPointer:entry]];
    }
    return objects;
}

NSArray<NSValue *> *UnityComponentsInChildren(Object *component, ClassInfo *type) {
    if (!component || !type) return @[];
    Object *root = Get(component, "get_gameObject");
    if (!root) return @[];
    bool includeInactive = true;
    void *args[] = {unity.type_get_object(unity.class_get_type(type)), &includeInactive};
    return UnityObjectsInList(Call(Overload(unity.object_get_class(root), "GetComponentsInChildren", 2, 0,
        FindClass("System", "Type")), root, args, NULL), FindClass("UnityEngine", "Component")) ?: @[];
}

Object *UnityCloneInactiveTransform(Object *transform, Object *parent) {
    Object *source = Get(transform, "get_gameObject");
    if (!source || !parent) return NULL;
    bool keepWorld = false;
    void *args[] = {source, parent, &keepWorld};
    ClassInfo *objectType = FindClass("UnityEngine", "Object");
    ClassInfo *transformType = FindClass("UnityEngine", "Transform");
    if (!objectType || !transformType) return NULL;
    const MethodInfo *instantiate;
    void *iterator = NULL;
    while ((instantiate = unity.class_get_methods(objectType, &iterator))) {
        if (unity.method_get_param_count(instantiate) == 3 &&
            !strcmp(unity.method_get_name(instantiate), "Instantiate") &&
            unity.class_from_type(unity.method_get_param(instantiate, 0)) == objectType &&
            unity.class_from_type(unity.method_get_param(instantiate, 1)) == transformType) break;
    }
    Object *clone = Call(instantiate, NULL, args, NULL);
    bool active = false;
    UnitySetProperty(clone, "SetActive", &active);
    return Get(clone, "get_transform");
}

void UnityDestroyImmediate(Object *object) {
    if (!object) return;
    void *args[] = {object};
    Call(Overload(FindClass("UnityEngine", "Object"), "DestroyImmediate", 1, 0,
        FindClass("UnityEngine", "Object")), NULL, args, NULL);
}

BOOL UnitySetObjectField(Object *target, const char *name, Object *value) {
    if (!fnFieldSetValueObject || !target || !name) return NO;
    UnityCachedField info;
    if (!ResolveCachedField(unity.object_get_class(target), name, &info)) return NO;
    fnFieldSetValueObject(target, (FieldInfo *)info.field, value);
    return unity.field_get_value_object((FieldInfo *)info.field, target) == value;
}

BOOL UnityHasGCWriteBarrier(void) {
    return fnGCWriteBarrierSetField != NULL;
}

void UnityGCWriteBarrierSet(Object *object, void **slot, void *value) {
    if (fnGCWriteBarrierSetField) fnGCWriteBarrierSetField(object, slot, value);
}

static BOOL VerifyDelegateLayout(void) {
    ClassInfo *base = FindClass("System", "Delegate");
    FieldInfo *methodPtr = base ? unity.class_get_field_from_name(base, "method_ptr") : NULL;
    FieldInfo *invokeImpl = base ? unity.class_get_field_from_name(base, "invoke_impl") : NULL;
    return methodPtr && invokeImpl &&
        unity.field_get_offset(methodPtr) == 0x10 &&
        unity.field_get_offset(invokeImpl) == 0x18;
}

static Object *BuildPatchedDelegate(ClassInfo *delegateType, const MethodInfo *init,
                                     const MethodInfo *placeholder, void *callback) {
    Object *delegate = unity.object_new(delegateType);
    if (!delegate) return NULL;
    void *args[] = {NULL, &placeholder};
    BOOL constructed = NO;
    Call(init, delegate, args, &constructed);
    if (!constructed) return NULL;
    memcpy((uint8_t *)delegate + 0x10, &callback, sizeof(callback));
    memcpy((uint8_t *)delegate + 0x18, &callback, sizeof(callback));
    return delegate;
}

Object *UnityCreateInvokeDelegate(ClassInfo *delegateType, int invokeArity,
                                    const uint32_t expected[5], void *callback) {
    if (!delegateType || !expected || !callback) return NULL;
    const MethodInfo *placeholder = Method(FindClass("System.Threading", "Thread"), "MemoryBarrier", 0);
    const MethodInfo *invoke = Method(delegateType, "Invoke", invokeArity);
    const MethodInfo *init = Method(delegateType, ".ctor", 2);
    if (!placeholder || !(unity.method_get_flags(placeholder, NULL) & 0x10) || !invoke || !init) return NULL;

    // The pinned arm64 IL2CPP delegate passes method_code and method to invoke_impl.
    // Verify that ABI before changing the dispatch slots of our own delegate.
    const uint32_t *instructions = NULL;
    memcpy(&instructions, invoke, sizeof(instructions));
    Dl_info image;
    if (!instructions || !dladdr(instructions, &image) || !strstr(image.dli_fname ?: "", "UnityFramework") ||
        memcmp(instructions, expected, 5 * sizeof(uint32_t))) return NULL;

    if (!VerifyDelegateLayout()) return NULL;
    return BuildPatchedDelegate(delegateType, init, placeholder, callback);
}

Object *UnityCreateSessionAction(uintptr_t key,void (*callback)(uintptr_t,const MethodInfo *)) {
    // 13334 Action.Invoke, Continue and Exit pass Delegate.method_code in x0.
    // This IntPtr belongs to our new Action, never a game-owned listener.
    static const uint32_t expected[5]={0xf9400c02,0xf9402008,0xf9401401,0xaa0803e0,0xd61f0040};
    ClassInfo *base=FindClass("System","Delegate");
    FieldInfo *code=base ? unity.class_get_field_from_name(base,"method_code") : NULL;
    const Type *type=code ? unity.field_get_type(code) : NULL;
    ClassInfo *intptr=FindClass("System","IntPtr");
    if (!key || !type || !intptr || unity.field_get_offset(code)!=0x40 ||
        unity.class_from_type(type)!=intptr) return NULL;
    Object *action=UnityCreateInvokeDelegate(FindClass("System","Action"),0,expected,(void *)callback);
    if (action) memcpy((uint8_t *)action+0x40,&key,sizeof(key));
    return action;
}

Object *UnityCreateTriggerDelegate(ClassInfo *delegateType, const MethodInfo *trigger,
                                     size_t offsetInsns, const uint32_t *expected,
                                     size_t expectedCount, void *callback, NSString **outError) {
    if (!delegateType || !trigger || !expected || !expectedCount || !callback) {
        if (outError) *outError = @"missing_meta";
        return NULL;
    }
    const MethodInfo *placeholder = Method(FindClass("System.Threading", "Thread"), "MemoryBarrier", 0);
    const MethodInfo *init = Method(delegateType, ".ctor", 2);
    if (!placeholder || !(unity.method_get_flags(placeholder, NULL) & 0x10) || !init) {
        if (outError) *outError = @"ctor_missing";
        return NULL;
    }
    const uint32_t *triggerInsns = NULL;
    memcpy(&triggerInsns, trigger, sizeof(triggerInsns));
    Dl_info image;
    if (!triggerInsns || !dladdr(triggerInsns, &image) || !strstr(image.dli_fname ?: "", "UnityFramework")) {
        if (outError) *outError = @"trigger_outside_uf";
        return NULL;
    }
    if (memcmp(triggerInsns + offsetInsns, expected, expectedCount * sizeof(uint32_t)) != 0) {
        if (outError) {
            if (expectedCount >= 6) {
                *outError = [NSString stringWithFormat:@"trig%zu=%08x_%08x_%08x_%08x_%08x_%08x",
                    offsetInsns, triggerInsns[offsetInsns], triggerInsns[offsetInsns + 1],
                    triggerInsns[offsetInsns + 2], triggerInsns[offsetInsns + 3],
                    triggerInsns[offsetInsns + 4], triggerInsns[offsetInsns + 5]];
            } else {
                *outError = @"trig_mismatch";
            }
        }
        return NULL;
    }
    if (!VerifyDelegateLayout()) {
        if (outError) *outError = @"delegate_layout";
        return NULL;
    }
    Object *delegate = unity.object_new(delegateType);
    if (!delegate) {
        if (outError) *outError = @"alloc_failed";
        return NULL;
    }
    void *args[] = {NULL, &placeholder};
    BOOL constructed = NO;
    Call(init, delegate, args, &constructed);
    if (!constructed) {
        if (outError) *outError = @"ctor_failed";
        return NULL;
    }
    memcpy((uint8_t *)delegate + 0x10, &callback, sizeof(callback));
    memcpy((uint8_t *)delegate + 0x18, &callback, sizeof(callback));
    return delegate;
}

Object *UnityService(const char *space, const char *name) {
    ClassInfo *type = FindClass(space, name);
    if (!type) return NULL;
    Object *map = UnityStaticFieldObject(FindClass("TheBazaar.AppFramework", "Services"), "_serviceMap");
    Object *key = map ? unity.type_get_object(unity.class_get_type(type)) : NULL;
    Object *value = NULL;
    if (key) Call(Method(unity.object_get_class(map), "TryGetValue", 2), map,
                  (void *[]){key, &value}, NULL);
    return UnityIsKind(value, type) ? value : NULL;
}

Object *UnityActiveInstance(ClassInfo *type) {
    if (!type) return NULL;
    ClassInfo *obj = FindClass("UnityEngine", "Object"), *sys = FindClass("System", "Type");
    const MethodInfo *find = Overload(obj, "FindFirstObjectByType", 1, 0, sys) ?:
                             Overload(obj, "FindObjectOfType", 1, 0, sys);
    Object *result = Call(find, NULL, (void *[]){unity.type_get_object(unity.class_get_type(type))}, NULL);
    return UnityIsKind(result, type) && UnityUnboxBool(Get(result, "get_isActiveAndEnabled")) ? result : NULL;
}

BOOL UnityDropdownOptions(Object *choice, NSArray<NSString *> *labels) {
    Object *old = Get(choice, "get_onValueChanged");
    if (!old) return NO;
    ClassInfo *type = unity.object_get_class(choice), *eventType = unity.object_get_class(old);
    Object *event = unity.object_new(eventType);
    BOOL ok = NO;
    if (event) Call(Method(eventType, ".ctor", 0), event, NULL, &ok);
    if (!ok) return NO;
    UnitySetProperty(choice, "set_onValueChanged", event);
    if (Get(choice, "get_onValueChanged") != event) return NO;

    Call(Method(type, "ClearOptions", 0), choice, NULL, &ok);
    if (!ok) return NO;
    // Resolve the nested OptionData from the concrete List<OptionData> backing array.
    Object *options = Get(choice, "get_options"), *items = UnityFieldObject(options, "_items");
    ClassInfo *optionType = items ? unity.class_get_element_class(unity.object_get_class(items)) : NULL;
    if (!optionType || strcmp(unity.class_get_name(optionType), "OptionData")) return NO;
    const MethodInfo *add = Method(unity.object_get_class(options), "Add", 1);
    const MethodInfo *ctor = Method(optionType, ".ctor", 0);
    const MethodInfo *setText = Method(optionType, "set_text", 1);
    for (NSString *text in labels) {
        Object *option = unity.object_new(optionType);
        if (!option) return NO;
        Call(ctor, option, NULL, &ok);
        if (ok) Call(setText, option, (void *[]){unity.string_new(text.UTF8String)}, &ok);
        if (ok) Call(add, options, (void *[]){option}, &ok);
        if (!ok) return NO;
    }
    return YES;
}

// Let the managed binder marshal Nullable<T> from a boxed enum or null.
// This also keeps the boxed BazaarSaleItem out of native generic value argument slots.
Object *UnityReflectedPair(ClassInfo *type, const char *name, bool isStatic) {
    if (!type || !Method(type, name, 2)) return NULL;
    Object *runtimeType = unity.type_get_object(unity.class_get_type(type));
    int flags = 16 | 32 | (isStatic ? 8 : 4);
    const MethodInfo *lookup = Overload(FindClass("System", "Type"), "GetMethod", 2, 1,
                                        FindClass("System.Reflection", "BindingFlags"));
    return runtimeType ? Call(lookup, runtimeType, (void *[]){unity.string_new(name), &flags}, NULL) : NULL;
}

Object *UnityInvokePair(Object *method, Object *target, Object *first, Object *second) {
    ClassInfo *type = FindClass("System", "Object");
    if (!method || !type) return NULL;
    Object *args = unity.array_new(type, 2);
    if (!args) return NULL;
    const MethodInfo *set = Overload(FindClass("System", "Array"), "SetValue", 2, 1, FindClass("System", "Int32"));
    BOOL ok = NO;
    for (int i = 0; i < 2; i++) {
        Call(set, args, (void *[]){i ? second : first, &i}, &ok);
        if (!ok) return NULL;
    }
    return Call(Method(unity.object_get_class(method), "Invoke", 2), method, (void *[]){target, args}, NULL);
}
