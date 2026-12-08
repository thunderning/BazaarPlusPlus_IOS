#include "UnityRuntimeCache.h"

#include <stdlib.h>
#include <string.h>

#define ARENA_CHUNK_SIZE 4096u
#define INITIAL_TABLE_CAP 64u

struct UnityRuntimeCacheArenaChunk {
    struct UnityRuntimeCacheArenaChunk *next;
    size_t used;
    size_t capacity;
    char data[];
};

struct UnityClassSlot {
    uint64_t hash;
    uint8_t state;
    const char *space;
    const char *name;
    void *klass;
};

struct UnityMethodSlot {
    uint64_t hash;
    uint8_t state;
    const void *klass;
    const char *name;
    int paramCount;
    const void *method;
};

struct UnityOverloadSlot {
    uint64_t hash;
    uint8_t state;
    const void *owner;
    const char *name;
    int paramCount;
    unsigned paramIndex;
    const void *paramClass;
    const void *method;
};

struct UnityFieldSlot {
    uint64_t hash;
    uint8_t state;
    const void *klass;
    const char *name;
    UnityCachedField value;
};

struct UnityStaticPropSlot {
    uint64_t hash;
    uint8_t state;
    const void *klass;
    const char *name;
    UnityCachedStaticProp value;
};

struct UnityEnumNameSlot {
    uint64_t hash;
    uint8_t state;
    const void *enumClass;
    int64_t rawValue;
    void *nameToken;
};

struct UnityEnumValueSlot {
    uint64_t hash;
    uint8_t state;
    const void *enumClass;
    const char *name;
    UnityCachedEnumValue value;
};

static inline uint64_t Mix64(uint64_t x) {
    x ^= x >> 33;
    x *= 0xff51afd7ed558ccdULL;
    x ^= x >> 33;
    x *= 0xc4ceb9fe1a85ec53ULL;
    x ^= x >> 33;
    return x;
}

static uint64_t HashStr(const char *s, uint64_t seed) {
    uint64_t h = 14695981039346656037ULL ^ seed;
    if (!s) return h;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        h ^= *p;
        h *= 1099511628211ULL;
    }
    return h;
}

static uint64_t HashPtr(const void *p) {
    return Mix64((uint64_t)(uintptr_t)p);
}

static const char *ArenaStrdup(UnityRuntimeCache *cache, const char *s) {
    if (!s) s = "";
    size_t len = strlen(s) + 1;
    UnityRuntimeCacheArenaChunk *chunk = cache->arenaHead;
    if (!chunk || chunk->used + len > chunk->capacity) {
        size_t cap = len > ARENA_CHUNK_SIZE ? len : ARENA_CHUNK_SIZE;
        chunk = (UnityRuntimeCacheArenaChunk *)malloc(sizeof(UnityRuntimeCacheArenaChunk) + cap);
        if (!chunk) return NULL;
        chunk->used = 0;
        chunk->capacity = cap;
        chunk->next = cache->arenaHead;
        cache->arenaHead = chunk;
    }
    char *dst = chunk->data + chunk->used;
    memcpy(dst, s, len);
    chunk->used += len;
    return dst;
}

static bool StrEq(const char *a, const char *b) {
    if (a == b) return true;
    if (!a || !b) return false;
    return strcmp(a, b) == 0;
}

static bool NeedsGrow(size_t count, size_t cap) {
    return !cap || ((count + 1) * 100 >= cap * 65);
}

void UnityRuntimeCacheInit(UnityRuntimeCache *cache) {
    if (!cache) return;
    memset(cache, 0, sizeof(*cache));
}

void UnityRuntimeCacheDestroy(UnityRuntimeCache *cache) {
    if (!cache) return;
    free(cache->classes);
    free(cache->methods);
    free(cache->overloads);
    free(cache->fields);
    free(cache->staticProps);
    free(cache->enumNames);
    free(cache->enumValues);
    UnityRuntimeCacheArenaChunk *chunk = cache->arenaHead;
    while (chunk) {
        UnityRuntimeCacheArenaChunk *next = chunk->next;
        free(chunk);
        chunk = next;
    }
    memset(cache, 0, sizeof(*cache));
}

// --- Class Table ---

static uint64_t HashClassKey(const char *space, const char *name) {
    uint64_t h = HashStr(space ? space : "", 0x1111ULL);
    return Mix64(h ^ HashStr(name ? name : "", 0x2222ULL));
}

static bool GrowClasses(UnityRuntimeCache *cache) {
    size_t newCap = cache->classCap ? cache->classCap * 2 : INITIAL_TABLE_CAP;
    UnityClassSlot *slots = (UnityClassSlot *)calloc(newCap, sizeof(UnityClassSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->classCap; i++) {
        UnityClassSlot src = cache->classes[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->classes);
    cache->classes = slots;
    cache->classCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindClass(const UnityRuntimeCache *cache, const char *space, const char *name, void **outClass) {
    if (!cache || !cache->classCap || !name) return UNITY_CACHE_ABSENT;
    const char *sp = space ? space : "";
    uint64_t h = HashClassKey(sp, name);
    size_t mask = cache->classCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityClassSlot *s = &cache->classes[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && StrEq(s->name, name) && StrEq(s->space, sp)) {
            if (outClass) *outClass = (s->state == UNITY_CACHE_HIT) ? s->klass : NULL;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutClass(UnityRuntimeCache *cache, const char *space, const char *name, void *klass, bool found) {
    if (!cache || !name) return;
    if (NeedsGrow(cache->classCount, cache->classCap) && !GrowClasses(cache)) return;
    const char *sp = space ? space : "";
    uint64_t h = HashClassKey(sp, name);
    size_t mask = cache->classCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityClassSlot *s = &cache->classes[idx];
        if (s->state == 0) {
            const char *spCopy = ArenaStrdup(cache, sp);
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!spCopy || !nmCopy) return;
            s->hash = h;
            s->space = spCopy;
            s->name = nmCopy;
            s->klass = found ? klass : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->classCount++;
            return;
        }
        if (s->hash == h && StrEq(s->name, name) && StrEq(s->space, sp)) {
            s->klass = found ? klass : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- Method Table ---

static uint64_t HashMethodKey(const void *klass, const char *name, int paramCount) {
    uint64_t h = HashPtr(klass) ^ HashStr(name, (uint64_t)(uint32_t)paramCount * 0x9e3779b97f4a7c15ULL);
    return Mix64(h);
}

static bool GrowMethods(UnityRuntimeCache *cache) {
    size_t newCap = cache->methodCap ? cache->methodCap * 2 : INITIAL_TABLE_CAP;
    UnityMethodSlot *slots = (UnityMethodSlot *)calloc(newCap, sizeof(UnityMethodSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->methodCap; i++) {
        UnityMethodSlot src = cache->methods[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->methods);
    cache->methods = slots;
    cache->methodCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindMethod(const UnityRuntimeCache *cache, const void *klass, const char *name, int paramCount, const void **outMethod) {
    if (!cache || !cache->methodCap || !klass || !name) return UNITY_CACHE_ABSENT;
    uint64_t h = HashMethodKey(klass, name, paramCount);
    size_t mask = cache->methodCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityMethodSlot *s = &cache->methods[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->klass == klass && s->paramCount == paramCount && StrEq(s->name, name)) {
            if (outMethod) *outMethod = (s->state == UNITY_CACHE_HIT) ? s->method : NULL;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutMethod(UnityRuntimeCache *cache, const void *klass, const char *name, int paramCount, const void *method, bool found) {
    if (!cache || !klass || !name) return;
    if (NeedsGrow(cache->methodCount, cache->methodCap) && !GrowMethods(cache)) return;
    uint64_t h = HashMethodKey(klass, name, paramCount);
    size_t mask = cache->methodCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityMethodSlot *s = &cache->methods[idx];
        if (s->state == 0) {
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!nmCopy) return;
            s->hash = h;
            s->klass = klass;
            s->name = nmCopy;
            s->paramCount = paramCount;
            s->method = found ? method : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->methodCount++;
            return;
        }
        if (s->hash == h && s->klass == klass && s->paramCount == paramCount && StrEq(s->name, name)) {
            s->method = found ? method : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- Overload Table ---

static uint64_t HashOverloadKey(const void *owner, const char *name, int paramCount, unsigned paramIndex, const void *paramClass) {
    uint64_t h = HashPtr(owner) ^ (HashPtr(paramClass) * 0x517cc1b727220a95ULL);
    h ^= HashStr(name, ((uint64_t)(uint32_t)paramCount << 32) | (uint64_t)paramIndex);
    return Mix64(h);
}

static bool GrowOverloads(UnityRuntimeCache *cache) {
    size_t newCap = cache->overloadCap ? cache->overloadCap * 2 : INITIAL_TABLE_CAP;
    UnityOverloadSlot *slots = (UnityOverloadSlot *)calloc(newCap, sizeof(UnityOverloadSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->overloadCap; i++) {
        UnityOverloadSlot src = cache->overloads[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->overloads);
    cache->overloads = slots;
    cache->overloadCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindOverload(const UnityRuntimeCache *cache, const void *owner, const char *name, int paramCount, unsigned paramIndex, const void *paramClass, const void **outMethod) {
    if (!cache || !cache->overloadCap || !owner || !name || !paramClass) return UNITY_CACHE_ABSENT;
    uint64_t h = HashOverloadKey(owner, name, paramCount, paramIndex, paramClass);
    size_t mask = cache->overloadCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityOverloadSlot *s = &cache->overloads[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->owner == owner && s->paramCount == paramCount &&
            s->paramIndex == paramIndex && s->paramClass == paramClass && StrEq(s->name, name)) {
            if (outMethod) *outMethod = (s->state == UNITY_CACHE_HIT) ? s->method : NULL;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutOverload(UnityRuntimeCache *cache, const void *owner, const char *name, int paramCount, unsigned paramIndex, const void *paramClass, const void *method, bool found) {
    if (!cache || !owner || !name || !paramClass) return;
    if (NeedsGrow(cache->overloadCount, cache->overloadCap) && !GrowOverloads(cache)) return;
    uint64_t h = HashOverloadKey(owner, name, paramCount, paramIndex, paramClass);
    size_t mask = cache->overloadCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityOverloadSlot *s = &cache->overloads[idx];
        if (s->state == 0) {
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!nmCopy) return;
            s->hash = h;
            s->owner = owner;
            s->name = nmCopy;
            s->paramCount = paramCount;
            s->paramIndex = paramIndex;
            s->paramClass = paramClass;
            s->method = found ? method : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->overloadCount++;
            return;
        }
        if (s->hash == h && s->owner == owner && s->paramCount == paramCount &&
            s->paramIndex == paramIndex && s->paramClass == paramClass && StrEq(s->name, name)) {
            s->method = found ? method : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- Field Table ---

static uint64_t HashPtrStrKey(const void *klass, const char *name, uint64_t seed) {
    return Mix64(HashPtr(klass) ^ HashStr(name, seed));
}

static bool GrowFields(UnityRuntimeCache *cache) {
    size_t newCap = cache->fieldCap ? cache->fieldCap * 2 : INITIAL_TABLE_CAP;
    UnityFieldSlot *slots = (UnityFieldSlot *)calloc(newCap, sizeof(UnityFieldSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->fieldCap; i++) {
        UnityFieldSlot src = cache->fields[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->fields);
    cache->fields = slots;
    cache->fieldCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindField(const UnityRuntimeCache *cache, const void *klass, const char *name, UnityCachedField *outField) {
    if (!cache || !cache->fieldCap || !klass || !name) return UNITY_CACHE_ABSENT;
    uint64_t h = HashPtrStrKey(klass, name, 0x3333ULL);
    size_t mask = cache->fieldCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityFieldSlot *s = &cache->fields[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->klass == klass && StrEq(s->name, name)) {
            if (outField && s->state == UNITY_CACHE_HIT) *outField = s->value;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutField(UnityRuntimeCache *cache, const void *klass, const char *name, const UnityCachedField *field, bool found) {
    if (!cache || !klass || !name) return;
    if (NeedsGrow(cache->fieldCount, cache->fieldCap) && !GrowFields(cache)) return;
    uint64_t h = HashPtrStrKey(klass, name, 0x3333ULL);
    size_t mask = cache->fieldCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityFieldSlot *s = &cache->fields[idx];
        if (s->state == 0) {
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!nmCopy) return;
            s->hash = h;
            s->klass = klass;
            s->name = nmCopy;
            if (found && field) s->value = *field;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->fieldCount++;
            return;
        }
        if (s->hash == h && s->klass == klass && StrEq(s->name, name)) {
            if (found && field) s->value = *field;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- StaticProperty Table ---

static bool GrowStaticProps(UnityRuntimeCache *cache) {
    size_t newCap = cache->staticPropCap ? cache->staticPropCap * 2 : INITIAL_TABLE_CAP;
    UnityStaticPropSlot *slots = (UnityStaticPropSlot *)calloc(newCap, sizeof(UnityStaticPropSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->staticPropCap; i++) {
        UnityStaticPropSlot src = cache->staticProps[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->staticProps);
    cache->staticProps = slots;
    cache->staticPropCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindStaticProp(const UnityRuntimeCache *cache, const void *klass, const char *name, UnityCachedStaticProp *outProp) {
    if (!cache || !cache->staticPropCap || !klass || !name) return UNITY_CACHE_ABSENT;
    uint64_t h = HashPtrStrKey(klass, name, 0x4444ULL);
    size_t mask = cache->staticPropCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityStaticPropSlot *s = &cache->staticProps[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->klass == klass && StrEq(s->name, name)) {
            if (outProp && s->state == UNITY_CACHE_HIT) *outProp = s->value;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutStaticProp(UnityRuntimeCache *cache, const void *klass, const char *name, const UnityCachedStaticProp *prop, bool found) {
    if (!cache || !klass || !name) return;
    if (NeedsGrow(cache->staticPropCount, cache->staticPropCap) && !GrowStaticProps(cache)) return;
    uint64_t h = HashPtrStrKey(klass, name, 0x4444ULL);
    size_t mask = cache->staticPropCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityStaticPropSlot *s = &cache->staticProps[idx];
        if (s->state == 0) {
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!nmCopy) return;
            s->hash = h;
            s->klass = klass;
            s->name = nmCopy;
            if (found && prop) s->value = *prop;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->staticPropCount++;
            return;
        }
        if (s->hash == h && s->klass == klass && StrEq(s->name, name)) {
            if (found && prop) s->value = *prop;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- Enum Value -> Name Table ---

static uint64_t HashEnumNameKey(const void *enumClass, int64_t rawValue) {
    return Mix64(HashPtr(enumClass) ^ Mix64((uint64_t)rawValue));
}

static bool GrowEnumNames(UnityRuntimeCache *cache) {
    size_t newCap = cache->enumNameCap ? cache->enumNameCap * 2 : INITIAL_TABLE_CAP;
    UnityEnumNameSlot *slots = (UnityEnumNameSlot *)calloc(newCap, sizeof(UnityEnumNameSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->enumNameCap; i++) {
        UnityEnumNameSlot src = cache->enumNames[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->enumNames);
    cache->enumNames = slots;
    cache->enumNameCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindEnumName(const UnityRuntimeCache *cache, const void *enumClass, int64_t rawValue, void **outNameToken) {
    if (!cache || !cache->enumNameCap || !enumClass) return UNITY_CACHE_ABSENT;
    uint64_t h = HashEnumNameKey(enumClass, rawValue);
    size_t mask = cache->enumNameCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityEnumNameSlot *s = &cache->enumNames[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->enumClass == enumClass && s->rawValue == rawValue) {
            if (outNameToken) *outNameToken = (s->state == UNITY_CACHE_HIT) ? s->nameToken : NULL;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutEnumName(UnityRuntimeCache *cache, const void *enumClass, int64_t rawValue, void *nameToken, bool found) {
    if (!cache || !enumClass) return;
    if (NeedsGrow(cache->enumNameCount, cache->enumNameCap) && !GrowEnumNames(cache)) return;
    uint64_t h = HashEnumNameKey(enumClass, rawValue);
    size_t mask = cache->enumNameCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityEnumNameSlot *s = &cache->enumNames[idx];
        if (s->state == 0) {
            s->hash = h;
            s->enumClass = enumClass;
            s->rawValue = rawValue;
            s->nameToken = found ? nameToken : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->enumNameCount++;
            return;
        }
        if (s->hash == h && s->enumClass == enumClass && s->rawValue == rawValue) {
            s->nameToken = found ? nameToken : NULL;
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}

// --- Enum Name -> Value Table ---

static bool GrowEnumValues(UnityRuntimeCache *cache) {
    size_t newCap = cache->enumValueCap ? cache->enumValueCap * 2 : INITIAL_TABLE_CAP;
    UnityEnumValueSlot *slots = (UnityEnumValueSlot *)calloc(newCap, sizeof(UnityEnumValueSlot));
    if (!slots) return false;
    size_t mask = newCap - 1;
    for (size_t i = 0; i < cache->enumValueCap; i++) {
        UnityEnumValueSlot src = cache->enumValues[i];
        if (!src.state) continue;
        size_t idx = (size_t)(src.hash & mask);
        while (slots[idx].state) idx = (idx + 1) & mask;
        slots[idx] = src;
    }
    free(cache->enumValues);
    cache->enumValues = slots;
    cache->enumValueCap = newCap;
    return true;
}

UnityCacheLookupResult UnityCacheFindEnumValue(const UnityRuntimeCache *cache, const void *enumClass, const char *name, UnityCachedEnumValue *outValue) {
    if (!cache || !cache->enumValueCap || !enumClass || !name) return UNITY_CACHE_ABSENT;
    uint64_t h = HashPtrStrKey(enumClass, name, 0x5555ULL);
    size_t mask = cache->enumValueCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const UnityEnumValueSlot *s = &cache->enumValues[idx];
        if (s->state == 0) return UNITY_CACHE_ABSENT;
        if (s->hash == h && s->enumClass == enumClass && StrEq(s->name, name)) {
            if (outValue && s->state == UNITY_CACHE_HIT) *outValue = s->value;
            return (UnityCacheLookupResult)s->state;
        }
        idx = (idx + 1) & mask;
    }
}

void UnityCachePutEnumValue(UnityRuntimeCache *cache, const void *enumClass, const char *name, const UnityCachedEnumValue *value, bool found) {
    if (!cache || !enumClass || !name) return;
    if (NeedsGrow(cache->enumValueCount, cache->enumValueCap) && !GrowEnumValues(cache)) return;
    uint64_t h = HashPtrStrKey(enumClass, name, 0x5555ULL);
    size_t mask = cache->enumValueCap - 1;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        UnityEnumValueSlot *s = &cache->enumValues[idx];
        if (s->state == 0) {
            const char *nmCopy = ArenaStrdup(cache, name);
            if (!nmCopy) return;
            s->hash = h;
            s->enumClass = enumClass;
            s->name = nmCopy;
            if (found && value) s->value = *value;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            cache->enumValueCount++;
            return;
        }
        if (s->hash == h && s->enumClass == enumClass && StrEq(s->name, name)) {
            if (found && value) s->value = *value;
            else memset(&s->value, 0, sizeof(s->value));
            s->state = found ? UNITY_CACHE_HIT : UNITY_CACHE_MISS;
            return;
        }
        idx = (idx + 1) & mask;
    }
}
