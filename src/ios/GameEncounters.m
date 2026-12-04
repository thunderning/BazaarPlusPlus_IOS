#import "GameEncounters.h"
#import "UnityRuntime.h"
#include <dlfcn.h>

#define ENCOUNTER_API(X) \
    X(class_is_inited, bool, (const ClassInfo *)) \
    X(class_get_name, const char *, (ClassInfo *)) \
    X(class_get_parent, ClassInfo *, (ClassInfo *)) \
    X(class_is_valuetype, bool, (ClassInfo *)) \
    X(class_get_rank, uint32_t, (ClassInfo *)) \
    X(class_get_element_class, ClassInfo *, (ClassInfo *)) \
    X(field_get_flags, int, (FieldInfo *)) \
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
    X(object_get_virtual_method, const MethodInfo *, (Object *, const MethodInfo *)) \
    X(string_length, int32_t, (Object *)) \
    X(string_chars, const uint16_t *, (Object *))

#define MEMBER(name, result, args) result (*name) args;
static struct { ENCOUNTER_API(MEMBER) } game;
#undef MEMBER

static BOOL BindEncounterAPI(void) {
    if (!BindUnity()) return NO;
#define BIND(name, result, args) \
    if (!game.name) game.name = (__typeof__(game.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!game.name) return NO;
    ENCOUNTER_API(BIND)
#undef BIND
    return YES;
}

static Object *StaticProperty(ClassInfo *klass, const char *name) {
    if (!klass || (!game.class_is_inited(klass) && Method(klass, ".cctor", 0))) return NULL;
    NSString *backing = [NSString stringWithFormat:@"<%s>k__BackingField", name];
    FieldInfo *field = unity.class_get_field_from_name(klass, backing.UTF8String);
    if (field && (game.field_get_flags(field) & 0x10)) {
        const Type *fieldType = game.field_get_type(field);
        ClassInfo *type = fieldType ? unity.class_from_type(fieldType) : NULL;
        if (!type || game.class_is_valuetype(type)) return NULL;
        Object *result = NULL;
        game.field_static_get_value(field, &result);
        return result;
    }
    const MethodInfo *getter = Method(klass, [NSString stringWithFormat:@"get_%s", name].UTF8String, 0);
    return getter && (game.method_get_flags(getter, NULL) & 0x10) ? Call(getter, NULL, NULL, NULL) : NULL;
}

static BOOL IsClass(Object *object, const char *name) {
    return object && unity.object_get_class(object) == FindClass("System", name);
}

static NSString *ManagedString(Object *object) {
    if (!IsClass(object, "String")) return nil;
    int32_t length = game.string_length(object);
    const uint16_t *characters = game.string_chars(object);
    return characters && length >= 0 && length <= 128
        ? [[NSString alloc] initWithCharacters:characters length:(NSUInteger)length] : nil;
}

static NSString *TemplateID(Object *object) {
    NSUUID *uuid = nil;
    if (IsClass(object, "Guid")) {
        const uint8_t *bytes = unity.object_unbox(object);
        if (!bytes) return nil;
        uint8_t network[16] = {bytes[3], bytes[2], bytes[1], bytes[0], bytes[5], bytes[4], bytes[7], bytes[6]};
        memcpy(network + 8, bytes + 8, 8);
        uuid = [[NSUUID alloc] initWithUUIDBytes:network];
    } else {
        NSString *text = ManagedString(object);
        if (text) uuid = [[NSUUID alloc] initWithUUIDString:text];
    }
    NSString *idText = uuid.UUIDString.lowercaseString;
    return [idText isEqual:@"00000000-0000-0000-0000-000000000000"] ? nil : idText;
}

static NSNumber *BoxedInteger(Object *object) {
    if (!IsClass(object, "Int32") && !IsClass(object, "UInt32")) return nil;
    return @(*(const uint32_t *)unity.object_unbox(object));
}

static NSString *HeroName(Object *player) {
    Object *value = Get(player, "get_Hero");
    if (!value || game.class_get_parent(unity.object_get_class(value)) != FindClass("System", "Enum"))
        return nil;
    const MethodInfo *toString = Method(FindClass("System", "Object"), "ToString", 0);
    return toString ? ManagedString(Call(game.object_get_virtual_method(value, toString), value, NULL, NULL)) : nil;
}

NSString *GameEncounterRole(void) {
    if (!BindEncounterAPI()) return nil;
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *current = StaticProperty(app, "CurrentState");
    for (ClassInfo *type = current ? unity.object_get_class(current) : NULL; type; type = game.class_get_parent(type)) {
        const char *name = game.class_get_name(type);
        if (!name) continue;
        if (!strcmp(name, "ChoiceState")) return @"choice";
        if (!strcmp(name, "EncounterState") || !strcmp(name, "PedestalState")) return @"current";
        if (!strcmp(name, "LevelUpState") || !strcmp(name, "ReplayState") ||
            !strcmp(name, "PVPCombatState") || !strcmp(name, "PVECombatState"))
            break;
    }
    return nil;
}

static NSString *CandidateID(Object *entry, ClassInfo *data) {
    if (!entry) return nil;
    Object *template = Get(entry, "get_TemplateId");
    if (template) return TemplateID(template);
    Object *identifier = entry;
    ClassInfo *entryType = unity.object_get_class(entry);
    if (entryType == FindClass("BazaarGameShared.Domain.Core", "InstanceId")) {
        FieldInfo *field = unity.class_get_field_from_name(entryType, "<Value>k__BackingField");
        identifier = field ? unity.field_get_value_object(field, entry) : NULL;
    }
    // UUID-shaped selection entries can be instance IDs too. Resolve the instance first.
    if (IsClass(identifier, "String")) {
        void *args[] = {identifier};
        ClassInfo *stringClass = FindClass("System", "String");
        const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringClass);
        Object *card = lookup && (game.method_get_flags(lookup, NULL) & 0x10)
            ? Call(lookup, NULL, args, NULL) : NULL;
        if (!card) {
            Object *entities = StaticProperty(data, "Entities");
            if (entities)
                card = Call(Overload(unity.object_get_class(entities), "get_Item", 1, 0, stringClass),
                    entities, args, NULL);
        }
        NSString *resolved = TemplateID(Get(card, "get_TemplateId"));
        if (resolved) return resolved;
    }
    return TemplateID(identifier);
}

static NSArray *CandidateIDs(Object *selection, ClassInfo *data) {
    if (!selection) return @[];
    ClassInfo *type = unity.object_get_class(selection);
    BOOL array = game.class_get_rank(type) == 1;
    ClassInfo *element = array ? game.class_get_element_class(type) : NULL;
    if (array && (!element || game.class_is_valuetype(element))) return @[];
    NSNumber *count = array ? @(unity.array_length(selection)) : BoxedInteger(Get(selection, "get_Count"));
    if (!array && !count && !strcmp(game.class_get_name(type) ?: "", "List`1")) {
        FieldInfo *size = unity.class_get_field_from_name(type, "_size");
        FieldInfo *items = unity.class_get_field_from_name(type, "_items");
        Object *storage = items ? unity.field_get_value_object(items, selection) : NULL;
        count = size ? BoxedInteger(unity.field_get_value_object(size, selection)) : nil;
        ClassInfo *storageType = storage ? unity.object_get_class(storage) : NULL;
        element = storageType && game.class_get_rank(storageType) == 1 ? game.class_get_element_class(storageType) : NULL;
        if (!count || !element || game.class_is_valuetype(element) ||
            count.unsignedIntValue > unity.array_length(storage)) return @[];
        selection = storage;
        array = YES;
    }
    if (!count || count.unsignedIntValue > 64) return @[];
    const MethodInfo *item = array ? NULL : Overload(type, "get_Item", 1, 0, FindClass("System", "Int32"));
    if (!array && !item) return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:count.unsignedIntValue];
    Object *const *items = array ? (void *)((uint8_t *)selection + unity.array_object_header_size()) : NULL;
    for (int32_t index = 0; index < count.intValue; index++) {
        void *args[] = {&index};
        Object *entry = array ? items[index] : Call(item, selection, args, NULL);
        [result addObject:CandidateID(entry, data) ?: NSNull.null];
    }
    return result;
}

NSDictionary *GameEncounterSnapshot(NSString *role) {
    if (!role) return @{@"role": @"none", @"entries": @[]};
    ClassInfo *data = FindClass("TheBazaar", "Data");
    Object *state = StaticProperty(data, "CurrentState");
    Object *run = StaticProperty(data, "Run");
    NSArray *entries = [role isEqual:@"choice"]
        ? CandidateIDs(Get(state, "get_SelectionSet"), data)
        : @[TemplateID(Get(state, "get_CurrentEncounterId")) ?: NSNull.null];
    NSNumber *day = BoxedInteger(Get(run, "get_Day"));
    return @{@"role": role, @"entries": entries,
        @"day": day.intValue > 0 ? day : NSNull.null,
        @"hero": HeroName(Get(run, "get_Player")) ?: NSNull.null,
        @"mode": TemplateID(Get(run, "get_GameModeId")) ?: NSNull.null};
}
