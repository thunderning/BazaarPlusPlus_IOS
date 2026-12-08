#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    UNITY_CACHE_ABSENT = 0,
    UNITY_CACHE_HIT = 1,
    UNITY_CACHE_MISS = 2,
} UnityCacheLookupResult;

typedef enum {
    UNITY_FIELD_KIND_OTHER = 0,
    UNITY_FIELD_KIND_REF = 1,
    UNITY_FIELD_KIND_BOOL = 2,
    UNITY_FIELD_KIND_INT32 = 3,
    UNITY_FIELD_KIND_FLOAT = 4,
} UnityFieldKind;

typedef struct {
    void *field;
    size_t offset;
    uint8_t kind;          // UnityFieldKind
    uint8_t isStatic;
    uint8_t ownerIsValue;
    uint8_t fieldIsValue;
    uint8_t valueSize;
} UnityCachedField;

typedef enum {
    UNITY_STATIC_PROP_NONE = 0,
    UNITY_STATIC_PROP_BACKING_REF = 1,
    UNITY_STATIC_PROP_GETTER = 2,
} UnityStaticPropKind;

typedef struct {
    void *backingField;    // FieldInfo * for <name>k__BackingField (non-valuetype static)
    const void *getter;    // MethodInfo * for get_<name> (static, 0 params)
    uint8_t kind;          // UnityStaticPropKind
    uint8_t hasCctor;      // 1 if klass has .cctor
} UnityCachedStaticProp;

typedef struct {
    uintptr_t gcHandle;
    int64_t rawValue;
    uint8_t valueSize;
} UnityCachedEnumValue;

typedef struct UnityRuntimeCacheArenaChunk UnityRuntimeCacheArenaChunk;
typedef struct UnityClassSlot UnityClassSlot;
typedef struct UnityMethodSlot UnityMethodSlot;
typedef struct UnityOverloadSlot UnityOverloadSlot;
typedef struct UnityFieldSlot UnityFieldSlot;
typedef struct UnityStaticPropSlot UnityStaticPropSlot;
typedef struct UnityEnumNameSlot UnityEnumNameSlot;
typedef struct UnityEnumValueSlot UnityEnumValueSlot;

typedef struct {
    UnityClassSlot *classes;
    size_t classCap;
    size_t classCount;

    UnityMethodSlot *methods;
    size_t methodCap;
    size_t methodCount;

    UnityOverloadSlot *overloads;
    size_t overloadCap;
    size_t overloadCount;

    UnityFieldSlot *fields;
    size_t fieldCap;
    size_t fieldCount;

    UnityStaticPropSlot *staticProps;
    size_t staticPropCap;
    size_t staticPropCount;

    UnityEnumNameSlot *enumNames;
    size_t enumNameCap;
    size_t enumNameCount;

    UnityEnumValueSlot *enumValues;
    size_t enumValueCap;
    size_t enumValueCount;

    UnityRuntimeCacheArenaChunk *arenaHead;
} UnityRuntimeCache;

void UnityRuntimeCacheInit(UnityRuntimeCache *cache);
void UnityRuntimeCacheDestroy(UnityRuntimeCache *cache);

UnityCacheLookupResult UnityCacheFindClass(const UnityRuntimeCache *cache, const char *space, const char *name, void **outClass);
void UnityCachePutClass(UnityRuntimeCache *cache, const char *space, const char *name, void *klass, bool found);

UnityCacheLookupResult UnityCacheFindMethod(const UnityRuntimeCache *cache, const void *klass, const char *name, int paramCount, const void **outMethod);
void UnityCachePutMethod(UnityRuntimeCache *cache, const void *klass, const char *name, int paramCount, const void *method, bool found);

UnityCacheLookupResult UnityCacheFindOverload(const UnityRuntimeCache *cache, const void *owner, const char *name, int paramCount, unsigned paramIndex, const void *paramClass, const void **outMethod);
void UnityCachePutOverload(UnityRuntimeCache *cache, const void *owner, const char *name, int paramCount, unsigned paramIndex, const void *paramClass, const void *method, bool found);

UnityCacheLookupResult UnityCacheFindField(const UnityRuntimeCache *cache, const void *klass, const char *name, UnityCachedField *outField);
void UnityCachePutField(UnityRuntimeCache *cache, const void *klass, const char *name, const UnityCachedField *field, bool found);

UnityCacheLookupResult UnityCacheFindStaticProp(const UnityRuntimeCache *cache, const void *klass, const char *name, UnityCachedStaticProp *outProp);
void UnityCachePutStaticProp(UnityRuntimeCache *cache, const void *klass, const char *name, const UnityCachedStaticProp *prop, bool found);

UnityCacheLookupResult UnityCacheFindEnumName(const UnityRuntimeCache *cache, const void *enumClass, int64_t rawValue, void **outNameToken);
void UnityCachePutEnumName(UnityRuntimeCache *cache, const void *enumClass, int64_t rawValue, void *nameToken, bool found);

UnityCacheLookupResult UnityCacheFindEnumValue(const UnityRuntimeCache *cache, const void *enumClass, const char *name, UnityCachedEnumValue *outValue);
void UnityCachePutEnumValue(UnityRuntimeCache *cache, const void *enumClass, const char *name, const UnityCachedEnumValue *value, bool found);

#ifdef __cplusplus
}
#endif
