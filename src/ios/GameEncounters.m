#import "GameEncounters.h"
#import "CatalogServer.h"
#import "CombatStatus.h"
#import "ItemPreviewView.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/CADisplayLink.h>
#import "UnityRuntime.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <math.h>

NSNotificationName const BPPItemTooltipVisibilityChanged = @"BPPItemTooltipVisibilityChanged";
NSNotificationName const BPPShortcutHudChanged = @"BPPShortcutHudChanged";

static NSUInteger itemTouchNumber;
void ItemTooltipTouchBegan(void) {
    itemTouchNumber++;
}

#define ENCOUNTER_API(X) \
    X(class_is_inited, bool, (const ClassInfo *)) \
    X(class_get_name, const char *, (ClassInfo *)) \
    X(class_get_parent, ClassInfo *, (ClassInfo *)) \
    X(class_is_valuetype, bool, (ClassInfo *)) \
    X(class_get_rank, uint32_t, (ClassInfo *)) \
    X(class_get_element_class, ClassInfo *, (ClassInfo *)) \
    X(class_value_size, int32_t, (ClassInfo *, uint32_t *)) \
    X(array_new, Object *, (ClassInfo *, uintptr_t)) \
    X(value_box, Object *, (ClassInfo *, void *)) \
    X(field_get_flags, int, (FieldInfo *)) \
    X(field_get_offset, size_t, (FieldInfo *)) \
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
    X(method_get_class, ClassInfo *, (const MethodInfo *)) \
    X(method_get_return_type, const Type *, (const MethodInfo *)) \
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
    return characters && length >= 0 && length <= 16384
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

static NSString *EnumName(Object *value) {
    if (!value || game.class_get_parent(unity.object_get_class(value)) != FindClass("System", "Enum"))
        return nil;
    const MethodInfo *toString = Method(FindClass("System", "Object"), "ToString", 0);
    return toString ? ManagedString(Call(game.object_get_virtual_method(value, toString), value, NULL, NULL)) : nil;
}

static Object *Field(Object *object, const char *name) {
    if (!object) return NULL;
    FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(object), name);
    return field ? unity.field_get_value_object(field, object) : NULL;
}

static BOOL BoxedTrue(Object *value) {
    return IsClass(value, "Boolean") && *(const bool *)unity.object_unbox(value);
}

static NSArray<NSValue *> *CardsIn(Object *list, ClassInfo *elementType) {
    if (!list || !elementType) return nil;
    ClassInfo *type = unity.object_get_class(list);
    Object *array = list;
    NSUInteger count = 0;
    if (game.class_get_rank(type) == 1) {
        count = unity.array_length(array);
    } else if (!strcmp(game.class_get_name(type) ?: "", "List`1")) {
        NSNumber *size = BoxedInteger(Field(list, "_size"));
        if (!size) return nil;
        array = Field(list, "_items");
        count = size.unsignedIntValue;
    } else {
        NSNumber *size = BoxedInteger(Get(list, "get_Count"));
        if (!size || size.unsignedIntValue > 128) return nil;
        count = size.unsignedIntValue;
        array = game.array_new(elementType, count);
        BOOL copied = NO;
        if (array) {
            void *args[] = {array};
            Call(Overload(type, "CopyTo", 1, 0, unity.object_get_class(array)), list, args, &copied);
        }
        if (!copied) return nil;
    }
    if (!array || count > 128 || game.class_get_rank(unity.object_get_class(array)) != 1 ||
        count > unity.array_length(array)) return nil;
    ClassInfo *element = game.class_get_element_class(unity.object_get_class(array));
    if (!element || game.class_is_valuetype(element)) return nil;
    Object *const *entries = (void *)((uint8_t *)array + unity.array_object_header_size());
    NSMutableArray *cards = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        Object *entry = entries[i];
        if (!entry) continue;
        if (!unity.class_is_assignable_from(elementType, unity.object_get_class(entry))) return nil;
        [cards addObject:[NSValue valueWithPointer:entry]];
    }
    return cards;
}

static Object *EnumArray(Object *collection, ClassInfo *enumType) {
    if (!collection || !enumType) return NULL;
    NSNumber *size = BoxedInteger(Get(collection, "get_Count"));
    if (!size || size.unsignedIntValue > 256) return NULL;
    NSUInteger count = size.unsignedIntValue;
    Object *array = game.array_new(enumType, count);
    if (!array || count == 0) return array;
    ClassInfo *collectionType = unity.object_get_class(collection), *arrayType = unity.object_get_class(array);
    const MethodInfo *copy = Overload(collectionType, "CopyTo", 1, 0, arrayType)
        ?: Overload(collectionType, "CopyTo", 2, 0, arrayType);
    if (!copy) return NULL;
    int32_t index = 0;
    void *args[] = {array, &index};
    BOOL copied = NO;
    Call(copy, collection, args, &copied);
    return copied ? array : NULL;
}

static Object *ArrayEnumAt(Object *array, ClassInfo *enumType, uint32_t index) {
    uint32_t alignment = 0;
    int32_t stride = game.class_value_size(enumType, &alignment);
    if (stride < 1 || stride > 8) return NULL;
    uint8_t *start = (uint8_t *)array + unity.array_object_header_size();
    return game.value_box(enumType, start + (size_t)index * stride);
}

static NSArray<NSString *> *TagNames(Object *set, ClassInfo *enumType) {
    if (!set) return @[];
    Object *array = EnumArray(set, enumType);
    if (!array) return nil;
    uint32_t count = unity.array_length(array);
    NSMutableArray *tags = [NSMutableArray arrayWithCapacity:count];
    for (uint32_t i = 0; i < count; i++) {
        NSString *name = EnumName(ArrayEnumAt(array, enumType, i));
        if (!name) return nil;
        [tags addObject:name];
    }
    return tags;
}

static NSArray<NSDictionary *> *EncounterInventory(Object *player) {
    if (!player) return nil;
    const char *cardsNS = "BazaarGameClient.Domain.Models.Cards";
    const char *typesNS = "BazaarGameShared.Domain.Core.Types";
    ClassInfo *item = FindClass(cardsNS, "ItemCard");
    ClassInfo *skill = FindClass(cardsNS, "SkillCard");
    ClassInfo *cardTag = FindClass(typesNS, "ECardTag");
    ClassInfo *hiddenTag = FindClass(typesNS, "EHiddenTag");
    NSArray *hand = CardsIn(Get(Get(player, "get_Hand"), "GetItems"), item);
    NSArray *stash = CardsIn(Get(Get(player, "get_Stash"), "GetItems"), item);
    BOOL gotSkills = NO;
    Object *skills = Call(Method(unity.object_get_class(player), "get_Skills", 0), player, NULL, &gotSkills);
    NSArray *abilities = skills ? CardsIn(skills, skill) : gotSkills ? @[] : nil;
    if (!hand || !stash || !abilities) return nil;
    NSMutableSet<NSValue *> *seen = [NSMutableSet set];
    NSMutableArray *result = [NSMutableArray array];
    NSArray *sections = @[hand, stash, abilities];
    for (NSUInteger i = 0; i < sections.count; i++) {
        for (NSValue *entry in sections[i]) {
            Object *card = entry.pointerValue;
            if ([seen containsObject:entry]) continue;
            if (i < 2 && (Get(card, "get_Owner") != player ||
                ![EnumName(Get(card, "get_Section")) isEqual:(i == 0 ? @"Hand" : @"Stash")])) return nil;
            NSString *idString = TemplateID(Get(card, "get_TemplateId"));
            NSArray *tags = TagNames(Get(card, "get_Tags"), cardTag);
            NSArray *hidden = TagNames(Get(card, "get_HiddenTags"), hiddenTag);
            if (!idString || !tags || !hidden) return nil;
            NSString *enchantment = i < 2 ? EnumName(Get(card, "get_Enchantment")) : nil;
            [result addObject:@{@"id": idString, @"tags": [tags arrayByAddingObjectsFromArray:hidden],
                @"enchantment": enchantment ?: NSNull.null}];
            [seen addObject:entry];
        }
    }
    return result;
}

static Object *NamedEnum(ClassInfo *type, const char *name) {
    if (!type) return NULL;
    ClassInfo *enumClass = FindClass("System", "Enum");
    const MethodInfo *parse = Overload(enumClass, "Parse", 2, 0, FindClass("System", "Type"));
    void *parseArgs[] = {unity.type_get_object(unity.class_get_type(type)), unity.string_new(name)};
    Object *level = parseArgs[0] && parseArgs[1] ? Call(parse, NULL, parseArgs, NULL) : NULL;
    return level && unity.object_get_class(level) == type ? level : NULL;
}

static Object *EnumDictionaryValue(Object *dictionary, Object *key) {
    if (!dictionary || !key) return NULL;
    void *args[] = {unity.object_unbox(key)};
    return Call(Overload(unity.object_get_class(dictionary), "get_Item", 1, 0, unity.object_get_class(key)),
        dictionary, args, NULL);
}

static NSNumber *PlayerLevel(Object *player) {
    ClassInfo *type = FindClass("BazaarGameShared.Domain.Core.Types", "EPlayerAttributeType");
    return BoxedInteger(EnumDictionaryValue(Get(player, "get_Attributes"), NamedEnum(type, "Level")));
}

static NSString *EncounterRole(void) {
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *current = StaticProperty(app, "CurrentState");
    for (ClassInfo *type = current ? unity.object_get_class(current) : NULL; type; type = game.class_get_parent(type)) {
        const char *name = game.class_get_name(type);
        if (!name) continue;
        if (!strcmp(name, "ChoiceState")) return @"choice";
        if (!strcmp(name, "EncounterState") || !strcmp(name, "PedestalState")) return @"current";
        if (!strcmp(name, "LevelUpState")) return @"level-up";
        if (!strcmp(name, "ReplayState") ||
            !strcmp(name, "PVPCombatState") || !strcmp(name, "PVECombatState")) return @"combat";
    }
    return nil;
}

static NSDictionary *TenWinCard(Object *card, NSUInteger order) {
    NSString *identifier = TemplateID(Get(card, "get_TemplateId"));
    if (!identifier) return nil;
    NSString *size = EnumName(Get(card, "get_Size"));
    NSString *tier = EnumName(Get(card, "get_Tier"));
    NSString *enchantment = EnumName(Get(card, "get_Enchantment"));
    NSString *socketName = EnumName(Get(card, "get_LeftSocketId"));
    NSNumber *socket = [socketName hasPrefix:@"Socket_"] ? @([[socketName substringFromIndex:7] intValue]) : nil;
    NSMutableDictionary *row = [@{@"id": identifier, @"order": @(order)} mutableCopy];
    if (size) row[@"size"] = size;
    if (tier) row[@"tier"] = tier;
    if (enchantment.length && ![enchantment isEqual:@"None"]) row[@"enchantment"] = enchantment;
    if (socket) row[@"slot"] = socket;
    return row;
}

static NSArray *TenWinContainer(Object *player, Object *container, NSString *section, ClassInfo *item) {
    NSArray<NSValue *> *entries = CardsIn(Get(container, "GetItems"), item);
    if (!entries) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSValue *entry in entries) {
        Object *card = entry.pointerValue;
        if (Get(card, "get_Owner") != player || ![EnumName(Get(card, "get_Section")) isEqual:section]) continue;
        NSDictionary *row = TenWinCard(card, rows.count);
        if (row) [rows addObject:row];
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        NSNumber *fallback = @(NSIntegerMax);
        NSComparisonResult bySocket = [(left[@"slot"] ?: fallback) compare:(right[@"slot"] ?: fallback)];
        return bySocket == NSOrderedSame ? [left[@"order"] compare:right[@"order"]] : bySocket;
    }];
    return rows;
}

static NSArray *TenWinShop(ClassInfo *data, ClassInfo *item) {
    Object *state = StaticProperty(data, "CurrentState");
    Object *selection = Get(state, "get_SelectionSet");
    if (!selection) return @[];
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (!lookup || !(game.method_get_flags(lookup, NULL) & 0x10)) return nil;
    NSArray<NSValue *> *entries = CardsIn(selection, stringType);
    if (!entries) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSValue *entry in entries) {
        void *args[] = {entry.pointerValue};
        Object *card = Call(lookup, NULL, args, NULL);
        if (!card || !unity.class_is_assignable_from(item, unity.object_get_class(card))) continue;
        NSDictionary *row = TenWinCard(card, rows.count);
        if (row) [rows addObject:row];
    }
    return rows;
}

NSDictionary *ReadTenWinRun(void) {
    NSDictionary *empty = @{@"hero": NSNull.null, @"board": @[], @"stash": @[], @"shop": @[]};
    if (!BindEncounterAPI()) return empty;
    NSString *role = EncounterRole();
    if (!role || [role isEqual:@"combat"]) return empty;
    ClassInfo *data = FindClass("TheBazaar", "Data");
    Object *run = StaticProperty(data, "Run");
    Object *player = Get(run, "get_Player");
    NSString *hero = EnumName(Get(player, "get_Hero"));
    NSNumber *day = BoxedInteger(Get(run, "get_Day"));
    if (!hero || day.intValue <= 0) return empty;
    ClassInfo *item = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    NSArray *board = TenWinContainer(player, Get(player, "get_Hand"), @"Hand", item);
    NSArray *stash = TenWinContainer(player, Get(player, "get_Stash"), @"Stash", item);
    NSArray *shop = [role isEqual:@"current"] && item ? TenWinShop(data, item) : @[];
    return @{@"hero": hero, @"role": role, @"day": day,
        @"board": board ?: @[], @"stash": stash ?: @[], @"shop": shop ?: @[],
        @"unavailable": [@{@"board": @(!board), @"stash": @(!stash), @"shop": @(!shop)}
            keysOfEntriesPassingTest:^BOOL(NSString *key, NSNumber *failed, BOOL *stop) {
                return failed.boolValue;
            }].allObjects};
}

static Object *StaticCard(ClassInfo *data, NSString *idString) {
    if (!idString.length) return NULL;
    NSUUID *idValue = [[NSUUID alloc] initWithUUIDString:idString];
    if (!idValue) return NULL;
    const MethodInfo *getStatic = Method(data, "GetStatic", 0);
    Object *manager = getStatic && (game.method_get_flags(getStatic, NULL) & 0x10)
        ? Call(getStatic, NULL, NULL, NULL) : NULL;
    if (!manager) return NULL;
    const MethodInfo *lookup = Overload(unity.object_get_class(manager), "GetCardById", 1, 0, FindClass("System", "Guid"));
    uint8_t bytes[16];
    [idValue getUUIDBytes:bytes];
    uint8_t guid[16] = {bytes[3], bytes[2], bytes[1], bytes[0], bytes[5], bytes[4], bytes[7], bytes[6]};
    memcpy(guid + 8, bytes + 8, 8);
    void *args[] = {guid};
    Object *card = Call(lookup, manager, args, NULL);
    return [TemplateID(Get(card, "get_Id")) isEqual:idString.lowercaseString] ? card : NULL;
}

static void SetProperty(Object *target, const char *name, void *value) {
    if (!target || !value) return;
    void *args[] = {value};
    Call(Method(unity.object_get_class(target), name, 1), target, args, NULL);
}

static void SeedStartingAttributes(Object *attributes, Object *template, Object *tier) {
    if (!attributes || !template || !tier) return;
    ClassInfo *hasTier = FindClass("BazaarGameShared.Domain.Cards.Interfaces", "IHasTierData");
    if (!hasTier || !unity.class_is_assignable_from(hasTier, unity.object_get_class(template))) return;
    const MethodInfo *getTiers = Method(hasTier, "get_Tiers", 0);
    Object *tiers = getTiers ? Call(game.object_get_virtual_method(template, getTiers), template, NULL, NULL) : NULL;
    NSString *startingTier = EnumName(tier);
    if (!tiers || !startingTier) return;
    ClassInfo *attribute = FindClass("BazaarGameShared.Domain.Core.Types", "ECardAttributeType");
    const MethodInfo *assign = Overload(unity.object_get_class(attributes), "set_Item", 2, 0, attribute);
    if (!assign) return;
    ClassInfo *valueClass = unity.class_from_type(unity.method_get_param(assign, 1));
    if (!valueClass || !game.class_is_valuetype(valueClass)) return;

    for (NSString *name in @[@"Bronze", @"Silver", @"Gold", @"Diamond", @"Legendary"]) {
        Object *tierKey = NamedEnum(unity.object_get_class(tier), name.UTF8String);
        Object *base = Get(EnumDictionaryValue(tiers, tierKey), "get_Attributes");
        Object *keys = EnumArray(Get(base, "get_Keys"), attribute);
        uint32_t count = keys ? unity.array_length(keys) : 0;
        for (uint32_t i = 0; i < count; i++) {
            Object *key = ArrayEnumAt(keys, attribute, i);
            Object *value = EnumDictionaryValue(base, key);
            if (!value || unity.object_get_class(value) != valueClass) continue;
            void *args[] = {unity.object_unbox(key), unity.object_unbox(value)};
            Call(assign, attributes, args, NULL);
        }
        if ([name isEqual:startingTier]) break;
    }
}

static Object *NewCardTooltip(Object *card, Object *template) {
    ClassInfo *type = FindClass("TheBazaar.Tooltips", "CardTooltipData");
    const MethodInfo *init = Method(type, ".ctor", 3);
    ClassInfo *monsterType = init ? unity.class_from_type(unity.method_get_param(init, 2)) : NULL;
    if (!card || !template || !monsterType || game.class_is_valuetype(monsterType)) return NULL;
    Object *tooltip = unity.object_new(type);
    if (!tooltip) return NULL;
    void *args[] = {card, template, NULL};
    BOOL created = NO;
    Call(init, tooltip, args, &created);
    return created ? tooltip : NULL;
}

static NSString *CardTooltipText(Object *tooltip) {
    Object *description = Get(tooltip, "GetCardDescription");
    NSString *native = ManagedString(Field(description, "Item1"));
    NSString *effects = ManagedString(Get(tooltip, "BuildCombinedEffectDescription"));
    if (!native.length) return effects;
    if (!effects.length || [native isEqual:effects]) return native;
    return [NSString stringWithFormat:@"%@\n%@", native, effects];
}

static NSString *NativeDescription(ClassInfo *data, NSString *idString) {
    Object *template = StaticCard(data, idString);
    Object *kind = Get(template, "get_Type");
    Object *tier = Get(template, "get_StartingTier");
    if (!kind || !tier) return nil;
    ClassInfo *dto = FindClass("TheBazaar", "DTOUtils");
    const MethodInfo *create = Overload(dto, "CreateCard", 2, 0, FindClass("System", "String"));
    if (!create || unity.class_from_type(unity.method_get_param(create, 1)) != unity.object_get_class(kind))
        return nil;
    void *createArgs[] = {unity.string_new(idString.UTF8String), unity.object_unbox(kind)};
    Object *card = createArgs[0] ? Call(create, NULL, createArgs, NULL) : NULL;
    if (!card) return nil;
    SetProperty(card, "set_Template", template);
    SetProperty(card, "set_Tier", unity.object_unbox(tier));
    Object *size = Get(template, "get_Size");
    if (size) SetProperty(card, "set_Size", unity.object_unbox(size));
    SetProperty(card, "set_Tags", Get(template, "get_Tags"));

    const MethodInfo *attributes = Method(unity.object_get_class(card), "get_Attributes", 0);
    Object *dictionary = Call(attributes, card, NULL, NULL);
    if (!dictionary && attributes) {
        const Type *returnType = game.method_get_return_type(attributes);
        ClassInfo *attributeType = returnType ? unity.class_from_type(returnType) : NULL;
        const MethodInfo *init = Method(attributeType, ".ctor", 0);
        dictionary = init ? unity.object_new(attributeType) : NULL;
        BOOL constructed = NO;
        if (dictionary) Call(init, dictionary, NULL, &constructed);
        if (constructed) SetProperty(card, "set_Attributes", dictionary);
        else dictionary = NULL;
    }
    SeedStartingAttributes(dictionary, template, tier);
    ClassInfo *extensions = FindClass("TheBazaar", "CardExtensions");
    const MethodInfo *build = Method(extensions, "BuildAttributeDictionaryForTier", 3);
    if (build && unity.class_from_type(unity.method_get_param(build, 2)) == unity.object_get_class(tier)) {
        void *attributeArgs[] = {card, template, unity.object_unbox(tier)};
        SetProperty(card, "set_Attributes", Call(build, NULL, attributeArgs, NULL));
    }

    return CardTooltipText(NewCardTooltip(card, template));
}

static NSDictionary *NativeDescriptions(NSArray *ids) {
    if (!BindEncounterAPI()) return @{};
    ClassInfo *data = FindClass("TheBazaar", "Data");
    NSMutableDictionary *descriptions = [NSMutableDictionary dictionary];
    for (id entry in ids) {
        if (![entry isKindOfClass:NSString.class]) continue;
        NSString *text = NativeDescription(data, entry);
        if (text.length) descriptions[entry] = text;
    }
    return descriptions;
}

static Object *PassiveEffect(Object *controller) {
    if (!controller) return NULL;
    ClassInfo *controllerType = FindClass("TheBazaar.UI.Tooltips", "CardTooltipController");
    FieldInfo *passive = controllerType ? unity.class_get_field_from_name(controllerType, "passiveEffectText") : NULL;
    return passive ? unity.field_get_value_object(passive, controller) : NULL;
}

static Object *PassiveText(Object *effect) {
    if (!effect) return NULL;
    FieldInfo *text = unity.class_get_field_from_name(unity.object_get_class(effect), "textObject");
    return text ? unity.field_get_value_object(text, effect) : NULL;
}

static Object *LevelRewardStrip(Object *controller) {
    return Field(Field(controller, "_heroLevelTooltipViewComponent"), "_parent");
}

static void SetLevelVisibility(Object *controller, BOOL visible, BOOL dividerVisible) {
    bool show = visible, divider = dividerVisible;
    SetProperty(Field(controller, "passiveEffectParentVisibilityControl"), "SetVisible", &show);
    SetProperty(Field(controller, "dividerParent"), "SetActive", &divider);
}

static NSInteger PlaceLevelRewardStrip(Object *controller) {
    Object *strip = Get(LevelRewardStrip(controller), "get_transform");
    Object *block = Get(Field(controller, "passiveEffectParent"), "get_transform");
    Object *parent = Get(strip, "get_parent");
    if (!parent || parent != Get(block, "get_parent")) return -1;
    NSNumber *stripIndex = BoxedInteger(Get(strip, "GetSiblingIndex"));
    NSNumber *blockIndex = BoxedInteger(Get(block, "GetSiblingIndex"));
    if (stripIndex && blockIndex && stripIndex.intValue > blockIndex.intValue) {
        int32_t index = blockIndex.intValue;
        SetProperty(strip, "SetSiblingIndex", &index);
        return stripIndex.intValue;
    }
    return -1;
}

static void ClearLevelQuestRows(Object *controller) {
    Object *service = Field(controller, "_questDisplayService");
    if (!service) return;
    const MethodInfo *build = Method(unity.object_get_class(service), "BuildDisplay", 2);
    if (!build) return;
    for (uint32_t i = 0; i < 2; i++) {
        ClassInfo *type = unity.class_from_type(unity.method_get_param(build, i));
        if (!type || game.class_is_valuetype(type)) return;
    }
    void *args[] = {NULL, NULL};
    Call(build, service, args, NULL);
}

static void RestoreLevelRewardStrip(Object *controller, NSInteger previousIndex) {
    if (previousIndex < 0) return;
    Object *strip = Get(LevelRewardStrip(controller), "get_transform");
    int32_t index = (int32_t)previousIndex;
    SetProperty(strip, "SetSiblingIndex", &index);
}

static BOOL WriteText(Object *controller, NSString *text) {
    Object *effect = PassiveEffect(controller);
    if (!effect) return NO;
    ClassInfo *type = unity.object_get_class(effect);
    void *args[] = {unity.string_new(text.UTF8String)};
    BOOL success = NO;
    if (args[0]) Call(Method(type, "SetText", 1), effect, args, &success);
    if (!success) return NO;
    Call(Method(type, "ForceRebuildLayout", 0), effect, NULL, NULL);
    Object *rect = Get(controller, "get_PositioningRectTransform") ?: Get(controller, "get_TooltipRectTransform");
    if (rect) {
        void *rectArgs[] = {rect};
        Call(Method(FindClass("TheBazaar.Utilities", "TempoUIUtility"), "ForceRebuildRecursive", 1), NULL, rectArgs, NULL);
        Call(Method(unity.object_get_class(controller), "KeepTooltipWithinBounds", 0), controller, NULL, NULL);
    }
    return success;
}

static ClassInfo *ItemAttributeType(void) {
    return FindClass("BazaarGameShared.Domain.Core.Types", "ECardAttributeType");
}

static Object *EmptyAttributes(Object *card) {
    Object *source = Get(card, "get_Attributes");
    ClassInfo *type = source ? unity.object_get_class(source) : NULL;
    const MethodInfo *init = Method(type, ".ctor", 0);
    Object *attributes = init ? unity.object_new(type) : NULL;
    BOOL initialized = NO;
    if (attributes) Call(init, attributes, NULL, &initialized);
    return initialized ? attributes : NULL;
}

static NSDictionary<NSString *, NSNumber *> *ReadItemAttributes(Object *dictionary) {
    ClassInfo *type = ItemAttributeType();
    Object *keys = EnumArray(Get(dictionary, "get_Keys"), type);
    if (!keys) return nil;
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (uint32_t i = 0; i < unity.array_length(keys); i++) {
        Object *key = ArrayEnumAt(keys, type, i);
        NSString *name = EnumName(key);
        NSNumber *value = BoxedInteger(EnumDictionaryValue(dictionary, key));
        if (name && value) values[name] = @(value.intValue);
    }
    return values;
}

static NSDictionary *ItemUpgradeQuery(Object *card, Object *template, Object *current, Object *next) {
    Object *currentBase = EmptyAttributes(card), *nextBase = EmptyAttributes(card);
    SeedStartingAttributes(currentBase, template, current);
    SeedStartingAttributes(nextBase, template, next);
    NSDictionary *live = ReadItemAttributes(Get(card, "get_Attributes"));
    NSDictionary *base = ReadItemAttributes(currentBase), *upgraded = ReadItemAttributes(nextBase);
    if (!live || !base || !upgraded.count) return nil;
    NSMutableSet *names = [NSMutableSet setWithArray:live.allKeys];
    [names addObjectsFromArray:upgraded.allKeys];
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        query[name] = @{@"current": live[name] ?: NSNull.null, @"base": base[name] ?: NSNull.null,
            @"next": upgraded[name] ?: NSNull.null};
    }
    return query;
}

static Object *ItemTemplate(ClassInfo *data, Object *card) {
    return Get(card, "get_Template") ?: StaticCard(data, TemplateID(Get(card, "get_TemplateId")));
}

static BOOL UpgradeSnapshotMatches(NSDictionary *snapshot, NSString *nextName, Object *card,
                                   Object *template, Object *next) {
    return next && template && [nextName isEqual:EnumName(next)] &&
        [snapshot isEqual:ItemUpgradeQuery(card, template, Get(card, "get_Tier"), next)];
}

static Object *CopyPreviewItem(Object *card) {
    void *args[] = {card};
    Object *copy = Call(Method(FindClass("TheBazaar", "CardExtensions"), "CreateCopy", 1), NULL, args, NULL);
    return copy && copy != card && unity.object_get_class(copy) == unity.object_get_class(card) ? copy : NULL;
}

static Object *ProjectedItem(Object *card, Object *next, NSDictionary *values) {
    Object *copy = CopyPreviewItem(card);
    Object *attributes = EmptyAttributes(card);
    if (!copy || !attributes || !values.count) return NULL;
    ClassInfo *type = ItemAttributeType();
    const MethodInfo *assign = Overload(unity.object_get_class(attributes), "set_Item", 2, 0, type);
    if (!assign || unity.class_from_type(unity.method_get_param(assign, 1)) != FindClass("System", "Int32")) return NULL;
    for (NSString *name in values) {
        Object *key = NamedEnum(type, name.UTF8String);
        if (!key || ![values[name] isKindOfClass:NSNumber.class]) return NULL;
        int32_t value = [values[name] intValue];
        void *args[] = {unity.object_unbox(key), &value};
        BOOL written = NO;
        Call(assign, attributes, args, &written);
        if (!written) return NULL;
    }
    SetProperty(copy, "set_Tier", unity.object_unbox(next));
    SetProperty(copy, "set_Attributes", attributes);
    return copy;
}

static NSDictionary *UpgradeComparison(Object *card, Object *template, Object *next, NSDictionary *values) {
    Object *copy = ProjectedItem(card, next, values);
    if (!copy) return nil;
    NSString *current = CardTooltipText(NewCardTooltip(card, template));
    NSString *future = CardTooltipText(NewCardTooltip(copy, template));
    if (!future.length) return nil;
    NSString *from = EnumName(Get(card, "get_Tier")), *to = EnumName(next);
    if (!from || !to) return nil;
    Object *cooldown = NamedEnum(ItemAttributeType(), "CooldownMax");
    int before = BoxedInteger(EnumDictionaryValue(Get(card, "get_Attributes"), cooldown)).intValue;
    int after = [values[@"CooldownMax"] intValue];
    return @{@"from": from, @"to": to, @"current": current ?: @"", @"next": future,
        @"currentCooldown": @(before), @"nextCooldown": @(after)};
}

static Object *NewPreviewContext(ClassInfo *type, int count, void **args) {
    const MethodInfo *init = Method(type, ".ctor", count);
    Object *object = init ? unity.object_new(type) : NULL;
    BOOL initialized = NO;
    if (object) Call(init, game.class_is_valuetype(type) ? unity.object_unbox(object) : object, args, &initialized);
    return initialized ? object : NULL;
}

static void *ContextArgument(Object *context) {
    return game.class_is_valuetype(unity.object_get_class(context)) ? unity.object_unbox(context) : context;
}

static Object *RunCardContext(ClassInfo *type, Object *run, Object *card) {
    const MethodInfo *init = Method(type, ".ctor", 3);
    if (!init) return NULL;
    ClassInfo *eventType = unity.class_from_type(unity.method_get_param(init, 2));
    if (!eventType) return NULL;
    // These out-of-combat reads have no triggering event.
    uint64_t emptyEvent[8] = {0};
    BOOL valueEvent = game.class_is_valuetype(eventType);
    uint32_t alignment = 0;
    if (valueEvent && (size_t)game.class_value_size(eventType, &alignment) > sizeof(emptyEvent)) return NULL;
    void *args[] = {run, card, valueEvent ? emptyEvent : NULL};
    return NewPreviewContext(type, 3, args);
}

static Object *CallInterface(Object *target, ClassInfo *type, const char *name, int count, void **args) {
    if (!target || !type || !unity.class_is_assignable_from(type, unity.object_get_class(target))) return NULL;
    const MethodInfo *method = Method(type, name, count);
    if (!method) return NULL;
    const MethodInfo *implementation = game.object_get_virtual_method(target, method);
    if (!implementation) return NULL;
    ClassInfo *owner = game.method_get_class(implementation);
    if (!owner) return NULL;
    // The resolved method of a boxed struct expects the value's address as its receiver.
    void *receiver = game.class_is_valuetype(owner) ? unity.object_unbox(target) : target;
    return Call(implementation, receiver, args, NULL);
}

static NSArray<NSValue *> *PreviewObjects(Object *collection, ClassInfo *type) {
    NSArray *known = CardsIn(collection, type);
    if (known || !collection || !type) return known;
    NSNumber *size = BoxedInteger(Get(collection, "get_Count"));
    if (size && size.unsignedIntValue <= 128) {
        if (!size.unsignedIntValue) return @[];
        Object *array = game.array_new(type, size.unsignedIntValue);
        const MethodInfo *copy = array ? Overload(unity.object_get_class(collection), "CopyTo", 2, 0,
            unity.object_get_class(array)) : NULL;
        if (copy) {
            int32_t index = 0;
            void *args[] = {array, &index};
            BOOL copied = NO;
            Call(copy, collection, args, &copied);
            if (copied) return CardsIn(array, type);
        }
    }
    Object *enumerator = CallInterface(collection, FindClass("System.Collections", "IEnumerable"),
        "GetEnumerator", 0, NULL);
    if (!enumerator) return nil;
    ClassInfo *base = FindClass("System.Collections", "IEnumerator");
    NSMutableArray *objects = [NSMutableArray array];
    for (NSUInteger index = 0; index < 256; index++) {
        if (!BoxedTrue(CallInterface(enumerator, base, "MoveNext", 0, NULL))) break;
        Object *entry = CallInterface(enumerator, base, "get_Current", 0, NULL);
        if (entry && unity.class_is_assignable_from(type, unity.object_get_class(entry)))
            [objects addObject:[NSValue valueWithPointer:entry]];
    }
    CallInterface(enumerator, FindClass("System", "IDisposable"), "Dispose", 0, NULL);
    return objects;
}

static NSArray<NSValue *> *AurasOnCard(Object *card, Object *template) {
    ClassInfo *auraType = FindClass("BazaarGameShared.Domain.Effect", "TCardAura");
    ClassInfo *tiers = FindClass("BazaarGameShared.Domain.Cards.Interfaces", "IHasTierData");
    NSMutableArray *auras = [NSMutableArray array];
    Object *tier = Get(card, "get_Tier");
    if (tier && tiers && unity.class_is_assignable_from(tiers, unity.object_get_class(template))) {
        void *args[] = {unity.object_unbox(tier)};
        Object *atTier = CallInterface(template, tiers, "GetAuraTemplatesByTier", 1, args);
        [auras addObjectsFromArray:PreviewObjects(atTier, auraType) ?: @[]];
    } else {
        [auras addObjectsFromArray:PreviewObjects(Get(Get(template, "get_Auras"), "get_Values"), auraType) ?: @[]];
    }
    Object *enchantment = EnumDictionaryValue(Get(template, "get_Enchantments"), Get(card, "get_Enchantment"));
    [auras addObjectsFromArray:PreviewObjects(Get(Get(enchantment, "get_Auras"), "get_Values"), auraType) ?: @[]];
    ClassInfo *groupType = FindClass("BazaarGameShared.Domain.Cards.Quests", "TQuestGroup");
    ClassInfo *entryType = FindClass("BazaarGameShared.Domain.Cards.Quests", "TQuestEntry");
    for (NSValue *group in PreviewObjects(Get(template, "get_Quests"), groupType)) {
        for (NSValue *entry in PreviewObjects(Get(group.pointerValue, "get_Entries"), entryType)) {
            Object *quest = entry.pointerValue;
            void *args[] = {card};
            if (!BoxedTrue(Call(Method(unity.object_get_class(quest), "IsComplete", 1), quest, args, NULL))) continue;
            Object *reward = Get(quest, "get_Reward");
            [auras addObjectsFromArray:PreviewObjects(Get(Get(reward, "get_Auras"), "get_Values"), auraType) ?: @[]];
        }
    }
    return auras;
}

static BOOL AuraAppliesOutsideCombat(Object *aura, Object *source, Object *run) {
    Object *works = Get(aura, "get_WorksIn");
    if (!works) return NO;
    ClassInfo *type = unity.object_get_class(works);
    Object *outOfCombat = NamedEnum(type, "OutOfCombatOnly");
    uint32_t alignment = 0;
    int32_t size = game.class_value_size(type, &alignment);
    if (!outOfCombat || size <= 0 || size > 8) return NO;
    uint64_t flags = 0, mask = 0;
    memcpy(&flags, unity.object_unbox(works), (size_t)size);
    memcpy(&mask, unity.object_unbox(outOfCombat), (size_t)size);
    if (!(flags & mask)) return NO;

    NSString *section = EnumName(Get(source, "get_Section"));
    NSString *active = EnumName(Get(aura, "get_ActiveIn"));
    if ([EnumName(Get(source, "get_Type")) isEqual:@"Item"] &&
        (([active isEqual:@"HandOnly"] && ![section isEqual:@"Hand"]) ||
         ([active isEqual:@"StashOnly"] && ![section isEqual:@"Stash"]) ||
         ([active isEqual:@"HandAndStash"] && !section))) return NO;

    Object *requirements = Get(aura, "get_Prerequisites");
    if (!requirements) return YES;
    ClassInfo *prerequisite = FindClass("BazaarGameShared.Domain.Prerequisites", "ITPrerequisite");
    NSArray *entries = PreviewObjects(requirements, prerequisite);
    if (!entries) return NO;
    if (!entries.count) return YES;
    Object *context = RunCardContext(FindClass("BazaarGameShared.Domain.Prerequisites", "PrereqContext"), run, source);
    if (!context) return NO;
    void *args[] = {ContextArgument(context)};
    for (NSValue *entry in entries) {
        if (!BoxedTrue(CallInterface(entry.pointerValue, prerequisite, "IsSatisfiedBy", 1, args))) return NO;
    }
    return YES;
}

static NSString *ItemInstanceID(Object *card) {
    return ManagedString(Get(Get(card, "get_InstanceId") ?: Get(card, "GetInstanceId"), "get_Value"));
}

static BOOL AuraTargetsItem(Object *action, Object *source, Object *target, Object *run) {
    Object *targeting = Get(action, "get_Target");
    if (!targeting) return NO;
    ClassInfo *selfTarget = FindClass("BazaarGameShared.Domain.Targeting", "TTargetCardSelf");
    if (selfTarget && unity.class_is_assignable_from(selfTarget, unity.object_get_class(targeting)))
        return source == target;
    ClassInfo *random = FindClass("BazaarGameShared.Domain.Targeting", "TTargetCardRandom");
    if (random && unity.class_is_assignable_from(random, unity.object_get_class(targeting))) return NO;
    const MethodInfo *resolve = Method(unity.object_get_class(targeting), "GetTargets", 4);
    if (!resolve) return NO;
    Object *context = RunCardContext(FindClass("BazaarGameShared.Domain.Targeting", "TargetingContext"), run, source);
    if (!context) return NO;
    uint64_t noLimit = 0;
    void *args[] = {ContextArgument(context), &noLimit, NULL, NULL};
    ClassInfo *cardType = FindClass("BazaarGameShared.Domain.Cards", "ICard");
    NSString *targetID = ItemInstanceID(target);
    for (NSValue *entry in PreviewObjects(Call(resolve, targeting, args, NULL), cardType)) {
        if (entry.pointerValue == target || [targetID isEqual:ItemInstanceID(entry.pointerValue)]) return YES;
    }
    return NO;
}

static NSDictionary *AuraMultipliers(Object *item, Object *projected, Object *run, ClassInfo *data) {
    Object *player = Get(run, "get_Player");
    ClassInfo *runType = FindClass("BazaarGameShared.Domain.Runs", "IRun");
    Object *opponent = CallInterface(run, runType, "GetOpponent", 0, NULL);
    ClassInfo *cardType = FindClass("BazaarGameClient.Domain.Models.Cards", "Card");
    ClassInfo *actionType = FindClass("BazaarGameShared.Domain.Effect.AuraActions", "TAuraActionCardModifyAttribute");
    ClassInfo *valueType = FindClass("BazaarGameShared.Domain.Values", "ValueContext");
    NSMutableOrderedSet<NSValue *> *sources = [NSMutableOrderedSet orderedSetWithObject:[NSValue valueWithPointer:item]];
    Object *players[] = {player, opponent};
    const char *inventories[] = {"get_Hand", "get_Stash", "get_Socket"};
    for (NSUInteger index = 0; index < 2; index++) {
        for (NSUInteger section = 0; section < 3; section++) {
            Object *inventory = Get(players[index], inventories[section]);
            [sources addObjectsFromArray:PreviewObjects(Get(inventory, "GetItems"), cardType) ?: @[]];
        }
        [sources addObjectsFromArray:PreviewObjects(Get(players[index], "get_Skills"), cardType) ?: @[]];
    }
    NSMutableDictionary *multipliers = [NSMutableDictionary dictionary];
    for (NSValue *entry in sources) {
        Object *original = entry.pointerValue;
        Object *template = Get(original, "get_Template") ?: StaticCard(data, TemplateID(Get(original, "get_TemplateId")));
        if (!template || !actionType) continue;
        for (NSUInteger next = 0; next < 2; next++) {
            Object *target = next ? projected : item;
            Object *source = original == item ? target : original;
            for (NSValue *auraEntry in AurasOnCard(source, template)) {
                Object *aura = auraEntry.pointerValue;
                Object *action = Get(aura, "get_Action");
                if (!action || !unity.class_is_assignable_from(actionType, unity.object_get_class(action)) ||
                    ![EnumName(Get(action, "get_Operation")) isEqual:@"Multiply"] ||
                    !AuraAppliesOutsideCombat(aura, source, run) || !AuraTargetsItem(action, source, target, run)) continue;
                Object *value = Get(action, "get_Value");
                Object *context = RunCardContext(valueType, run, source);
                if (!context || !value) continue;
                void *args[] = {ContextArgument(context)};
                Object *boxed = Call(Method(unity.object_get_class(value), "GetValue", 1), value, args, NULL);
                if (!IsClass(boxed, "Single")) continue;
                float factor = *(const float *)unity.object_unbox(boxed);
                NSString *name = EnumName(Get(action, "get_AttributeType"));
                if (!name || !isfinite(factor) || factor < 0 || factor == 1) continue;
                NSMutableDictionary *entry = multipliers[name];
                if (!entry) multipliers[name] = entry = [NSMutableDictionary dictionary];
                NSString *key = next ? @"nextMultiplier" : @"currentMultiplier";
                entry[key] = @(factor * (entry[key] ? [entry[key] floatValue] : 1));
            }
        }
    }
    return multipliers;
}

static NSString *RenderEnchantment(Object *card, Object *template, Object *run, Object *key, Object *enchantment) {
    Object *entries = Get(Get(enchantment, "get_Localization"), "get_Tooltips");
    NSNumber *count = BoxedInteger(Get(entries, "get_Count"));
    if (!count.unsignedIntValue || count.unsignedIntValue > 32) return nil;
    const MethodInfo *at = Overload(unity.object_get_class(entries), "get_Item", 1, 0, FindClass("System", "Int32"));
    ClassInfo *extensions = FindClass("TheBazaar", "CardExtensions");
    Object *copy = CopyPreviewItem(card), *tier = Get(card, "get_Tier");
    if (!copy || !tier || !at) return nil;
    void *buildArgs[] = {card, template, unity.object_unbox(tier)};
    Object *attributes = Call(Method(extensions, "BuildAttributeDictionaryForTier", 3), NULL, buildArgs, NULL);
    if (!attributes || attributes == Get(card, "get_Attributes")) return nil;
    const MethodInfo *apply = Method(extensions, "ApplyPreviewEnchantment", 4);
    if (!apply) return nil;
    ClassInfo *nullableType = unity.class_from_type(unity.method_get_param(apply, 3));
    if (!nullableType || !game.class_is_valuetype(nullableType)) return nil;
    void *nullableArgs[] = {unity.object_unbox(key)};
    Object *nullable = NewPreviewContext(nullableType, 1, nullableArgs);
    if (!nullable) return nil;
    void *applyArgs[] = {template, copy, attributes, unity.object_unbox(nullable)};
    BOOL applied = NO;
    Call(apply, NULL, applyArgs, &applied);
    if (!applied) return nil;
    SetProperty(copy, "set_Attributes", attributes);

    ClassInfo *valueType = FindClass("BazaarGameShared.Domain.Values", "ValueContext");
    Object *value = RunCardContext(valueType, run, copy);
    if (!value) return nil;
    ClassInfo *contextType = FindClass("BazaarGameClient.Domain.Tooltips", "TooltipContext");
    void *contextArgs[] = {copy, template, ContextArgument(value)};
    Object *context = NewPreviewContext(contextType, 3, contextArgs);
    Object *tooltip = NewCardTooltip(copy, template);
    const MethodInfo *builder = Overload(FindClass("BazaarGameClient.Domain.Tooltips", "TooltipBuilder"),
        "Create", 2, 0, contextType);
    if (!context || !tooltip || !builder) return nil;
    NSMutableArray *lines = [NSMutableArray array];
    for (int32_t index = 0; index < count.intValue; index++) {
        void *indexArgs[] = {&index};
        Object *content = Get(Call(at, entries, indexArgs, NULL), "get_Content");
        if (!content) continue;
        void *textArgs[] = {content};
        const MethodInfo *localize = Overload(FindClass("TheBazaar.Tooltips", "TooltipExtensions"),
            "GetLocalizedText", 1, 0, unity.object_get_class(content));
        Object *text = Call(localize, NULL, textArgs, NULL);
        if (!text) continue;
        void *builderArgs[] = {ContextArgument(context), text};
        Object *built = Call(builder, NULL, builderArgs, NULL);
        if (!built) continue;
        void *renderArgs[] = {built};
        NSString *line = ManagedString(Call(Method(unity.object_get_class(tooltip), "RenderTooltip", 1),
            tooltip, renderArgs, NULL));
        if (line.length) [lines addObject:line];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

static NSString *EnchantmentLabel(Object *key, NSString *name) {
    ClassInfo *type = FindClass("TheBazaar.Utilities", "LocalizableText");
    const MethodInfo *init = Overload(type, ".ctor", 1, 0, FindClass("System", "String"));
    Object *text = init ? unity.object_new(type) : NULL;
    if (!text) return name;
    void *args[] = {unity.string_new(name.UTF8String)};
    BOOL initialized = NO;
    Call(init, text, args, &initialized);
    NSString *localized = initialized ? ManagedString(Get(text, "GetLocalizedText")) : nil;
    if (localized.length && ![localized isEqual:name]) return localized;
    return @{@"Deadly": @"致命", @"Fiery": @"炽焰", @"Golden": @"黄金", @"Heavy": @"沉重",
        @"Icy": @"寒冰", @"Obsidian": @"黑曜石", @"Radiant": @"辉耀", @"Restorative": @"回复",
        @"Shielded": @"护盾", @"Shiny": @"闪亮", @"Toxic": @"剧毒", @"Turbo": @"加速",
        @"Mossy": @"长青", @"Ethereal": @"空灵", @"Mystical": @"神秘", @"Tiny": @"微型"}[name]
        ?: EnumName(key) ?: name;
}

static NSArray<NSString *> *EnchantmentCandidates(Object *card, Object *template) {
    Object *enchantments = Get(template, "get_Enchantments");
    ClassInfo *type = FindClass("BazaarGameShared.Domain.Core.Types", "EEnchantmentType");
    Object *keys = EnumArray(Get(enchantments, "get_Keys"), type);
    if (!keys) return nil;
    NSString *current = EnumName(Get(card, "get_Enchantment"));
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    for (uint32_t i = 0; i < unity.array_length(keys); i++) {
        NSString *name = EnumName(ArrayEnumAt(keys, type, i));
        if (!name || [name isEqual:current]) continue;
        [list addObject:name];
    }
    return list;
}

static NSString *FormatEnchantmentRows(NSArray<NSDictionary *> *rows, NSDictionary *scene) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSDictionary *row in rows) {
        NSString *name = row[@"name"];
        NSString *hex = scene[@"colors"][name] ?: @"FFFFFF";
        [lines addObject:[NSString stringWithFormat:@"<color=#%@>%@</color>：%@", hex, row[@"label"], row[@"effect"]]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : @"此物品没有可预览的附魔";
}

static NSDictionary *ItemPedestalInput(ClassInfo *data, NSString *role) {
    if (![role isEqual:@"current"] && ![role isEqual:@"level-up"]) return @{};
    Object *state = StaticProperty(data, "CurrentState");
    NSString *current = TemplateID(Get(state, "get_CurrentEncounterId"));
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *screen = StaticProperty(app, "CurrentState");
    ClassInfo *pedestal = FindClass("TheBazaar", "PedestalState");
    if (screen && pedestal && unity.class_is_assignable_from(pedestal, unity.object_get_class(screen)))
        return current ? @{@"current": current} : @{};
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (lookup && !(game.method_get_flags(lookup, NULL) & 0x10)) lookup = NULL;
    Object *entities = StaticProperty(data, "Entities");
    const MethodInfo *entityLookup = entities
        ? Overload(unity.object_get_class(entities), "get_Item", 1, 0, stringType) : NULL;
    NSMutableOrderedSet *ids = [NSMutableOrderedSet orderedSet];
    for (NSValue *entry in CardsIn(Get(state, "get_SelectionSet"), stringType)) {
        Object *selection = entry.pointerValue;
        NSString *identifier = TemplateID(selection);
        if (!identifier) {
            void *args[] = {selection};
            Object *entryCard = Call(lookup, NULL, args, NULL) ?: Call(entityLookup, entities, args, NULL);
            identifier = TemplateID(Get(entryCard, "get_TemplateId"));
        }
        if (identifier) [ids addObject:identifier];
    }
    return @{@"current": current ?: NSNull.null, @"offers": ids.array};
}

static Object *ItemCardController(ClassInfo *data, Object *card) {
    Object *lookup = StaticProperty(data, "CardAndSkillLookup");
    const MethodInfo *find = lookup ? Method(unity.object_get_class(lookup), "GetCardController", 1) : NULL;
    void *args[] = {card};
    return Call(find, lookup, args, NULL);
}

static void RefreshItemTooltip(Object *tooltipController, Object *cardController) {
    Object *tooltip = Get(tooltipController, "get_CurrentTooltipData");
    ClassInfo *type = FindClass("TheBazaar.Tooltips", "CardTooltipData");
    if (!tooltip || !type || !unity.class_is_assignable_from(type, unity.object_get_class(tooltip))) return;
    Object *canFuse = Get(cardController, "CanFuse");
    if (canFuse) {
        bool value = BoxedTrue(canFuse);
        SetProperty(tooltip, "set_CanFuse", &value);
    }
    SetProperty(tooltipController, "ApplyPreviewTooltip", tooltip);
    if (!BoxedTrue(Get(tooltipController, "get_IsLocked"))) {
        Object *legend = Field(tooltipController, "_legendRenderer");
        Get(legend, "OnTooltipShown");
        Call(Method(FindClass("UnityEngine", "Canvas"), "ForceUpdateCanvases", 0), NULL, NULL, NULL);
    }
}

static void ReflowItemTooltip(Object *controller) {
    Object *rect = Get(controller, "get_PositioningRectTransform");
    if (rect) {
        void *args[] = {rect};
        Call(Method(FindClass("TheBazaar.Utilities", "TempoUIUtility"), "ForceRebuildRecursive", 1), NULL, args, NULL);
    }
    Get(controller, "KeepTooltipWithinBounds");
}

static void CompareItemCooldown(Object *controller, NSDictionary *comparison) {
    int current = [comparison[@"currentCooldown"] intValue], next = [comparison[@"nextCooldown"] intValue];
    if (current <= 0 || next <= 0) return;
    NSString *before = [NSString stringWithFormat:@"%.1f", current / 1000.];
    NSString *after = [NSString stringWithFormat:@"%.1f", next / 1000.];
    bool changed = ![before isEqual:after];
    void *args[] = {unity.string_new(before.UTF8String), &changed, unity.string_new(after.UTF8String)};
    Call(Method(unity.object_get_class(controller), "UpdateCardCooldownClock", 3), controller, args, NULL);
}

static void CompareItemEffectLines(Object *content, NSArray<NSDictionary *> *lines) {
    Object *root = Get(content, "get_gameObject");
    ClassInfo *tmp = FindClass("TMPro", "TMP_Text");
    if (!root || !tmp || !lines.count) return;
    const MethodInfo *find = Overload(unity.object_get_class(root), "GetComponentsInChildren", 2, 0,
        FindClass("System", "Type"));
    bool includeInactive = false;
    void *args[] = {unity.type_get_object(unity.class_get_type(tmp)), &includeInactive};
    NSArray *labels = CardsIn(Call(find, root, args, NULL), FindClass("UnityEngine", "Component"));
    for (NSValue *entry in labels) {
        Object *label = entry.pointerValue;
        if (!unity.class_is_assignable_from(tmp, unity.object_get_class(label))) continue;
        NSString *text = ManagedString(Get(label, "get_text"));
        if (!text.length) continue;
        NSMutableArray<NSString *> *updatedLines = [NSMutableArray array];
        NSArray *originalLines = [text componentsSeparatedByString:@"\n"];
        for (NSString *line in originalLines) {
            NSString *key = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            NSString *replacement = nil;
            for (NSDictionary *row in lines) {
                if ([row[@"original"] isEqual:key]) { replacement = row[@"preview"]; break; }
            }
            [updatedLines addObject:replacement ?: line];
        }
        NSString *updated = [updatedLines componentsJoinedByString:@"\n"];
        if (![updated isEqual:text]) SetProperty(label, "set_text", unity.string_new(updated.UTF8String));
    }
}

static NSString *const EnchantAlwaysPreference = @"BPPEnchantPreviewAlways";

static BOOL EnchantAlways(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:EnchantAlwaysPreference];
}

static NSString *PreviewLanguage(void) {
    Object *preferences = StaticProperty(FindClass("", "PlayerPreferences") ?:
        FindClass("TheBazaar", "PlayerPreferences"), "Data");
    return ManagedString(Get(preferences, "get_LanguageCode")) ?: @"";
}

static NSArray<NSValue *> *SettingsComponents(Object *component, ClassInfo *type) {
    if (!component || !type) return @[];
    Object *root = Get(component, "get_gameObject");
    if (!root) return @[];
    bool includeInactive = true;
    void *args[] = {unity.type_get_object(unity.class_get_type(type)), &includeInactive};
    return CardsIn(Call(Overload(unity.object_get_class(root), "GetComponentsInChildren", 2, 0,
        FindClass("System", "Type")), root, args, NULL), FindClass("UnityEngine", "Component")) ?: @[];
}

static Object *SettingsClone(Object *transform, Object *parent) {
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
    SetProperty(clone, "SetActive", &active);
    return Get(clone, "get_transform");
}

static void SettingsDestroy(Object *object) {
    if (!object) return;
    void *args[] = {object};
    Call(Overload(FindClass("UnityEngine", "Object"), "DestroyImmediate", 1, 0,
        FindClass("UnityEngine", "Object")), NULL, args, NULL);
}

static Object *SettingsChildOf(Object *parent, Object *child) {
    if (!parent) return NULL;
    for (Object *next; child && child != parent; child = next) {
        next = Get(child, "get_parent");
        if (next == parent) return child;
    }
    return NULL;
}

static Object *SettingsFindTransform(Object *root, const char *path) {
    if (!root) return NULL;
    void *args[] = {unity.string_new(path)};
    return Call(Method(FindClass("UnityEngine", "Transform"), "Find", 1), root, args, NULL);
}

static BOOL SettingsSetObjectField(Object *target, const char *name, Object *value) {
    static void (*setFieldObject)(Object *, FieldInfo *, Object *);
    if (!setFieldObject) setFieldObject = (__typeof__(setFieldObject))dlsym(RTLD_DEFAULT, "il2cpp_field_set_value_object");
    FieldInfo *field = target ? unity.class_get_field_from_name(unity.object_get_class(target), name) : NULL;
    if (!setFieldObject || !field) return NO;
    setFieldObject(target, field, value);
    return unity.field_get_value_object(field, target) == value;
}

static NSString *SettingsInsertSection(Object *spy, Object *navigation, Object *section, Object *nextSection) {
    Object *entries = Field(spy, "_entries");
    if (!entries) return @"entry-list-missing";
    ClassInfo *entryType = entries ? game.class_get_element_class(unity.object_get_class(entries)) : NULL;
    if (!entryType) return @"entry-element-type-missing";
    BOOL valueEntries = game.class_is_valuetype(entryType);
    NSUInteger count = unity.array_length(entries);
    if (!count || count > 32) return @"entry-count";
    Object *expanded = game.array_new(entryType, count + 1);
    uint32_t alignment = 0;
    int32_t entrySize = valueEntries ? game.class_value_size(entryType, &alignment) : 0;
    if (valueEntries && (entrySize <= 0 || entrySize > 64)) return @"entry-value-size";
    uint8_t empty[64] = {0};
    Object *entry = valueEntries ? game.value_box(entryType, empty) : unity.object_new(entryType);
    static void (*setReference)(Object *, void **, void *);
    if (!setReference) setReference = (__typeof__(setReference))dlsym(RTLD_DEFAULT, "il2cpp_gc_wbarrier_set_field");
    const MethodInfo *setValue = valueEntries ? Overload(FindClass("System", "Array"), "SetValue", 2, 1,
        FindClass("System", "Int32")) : NULL;
    if (!entry || !expanded || (valueEntries ? !setValue : !setReference)) return @"entry-allocation";
    if (!SettingsSetObjectField(entry, "NavButtonRoot", navigation) ||
        !SettingsSetObjectField(entry, "SectionRoot", section)) return @"entry-fields";
    uint8_t *storage = (uint8_t *)entries + unity.array_object_header_size();
    Object *const *items = (void *)storage;
    void **newItems = (void *)((uint8_t *)expanded + unity.array_object_header_size());
    int32_t insertAt = (int32_t)count;
    for (int32_t i = 0; nextSection && i < (int32_t)count; i++) {
        Object *old = valueEntries ? game.value_box(entryType, storage + i * entrySize) : items[i];
        if (Field(old, "SectionRoot") == nextSection) { insertAt = i; break; }
    }
    for (int32_t i = 0; i <= (int32_t)count; i++) {
        int32_t oldIndex = i - (i > insertAt);
        Object *value = i == insertAt ? entry : valueEntries ? game.value_box(entryType, storage + oldIndex * entrySize) : items[oldIndex];
        if (valueEntries) {
            void *args[] = {value, &i};
            BOOL copied = NO;
            Call(setValue, expanded, args, &copied);
            if (!copied) return @"entry-array-copy";
        } else {
            setReference(expanded, &newItems[i], value);
        }
    }
    bool enabled = BoxedTrue(Get(spy, "get_enabled"));
    if (enabled) {
        bool disabled = false;
        SetProperty(spy, "set_enabled", &disabled);
    }
    BOOL installed = SettingsSetObjectField(spy, "_entries", expanded);
    if (enabled) SetProperty(spy, "set_enabled", &enabled);
    if (installed) {
        Get(spy, "RefreshActiveEntries");
        Get(spy, "SyncDisplayState");
    }
    return installed ? nil : @"entry-list-write";
}

static NSString *SettingsResetToggle(Object *toggle, bool on) {
    if (!toggle) return @"toggle-missing";
    FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(toggle), "onValueChanged");
    if (!field) return @"event-field-missing";
    ClassInfo *type = unity.class_from_type(game.field_get_type(field));
    Object *event = type ? unity.object_new(type) : NULL;
    BOOL ready = NO;
    if (event) Call(Method(type, ".ctor", 0), event, NULL, &ready);
    if (!ready) return @"event-construction-failed";
    if (!SettingsSetObjectField(toggle, "onValueChanged", event)) return @"event-write-failed";
    void *noGroup[] = {NULL};
    Call(Method(unity.object_get_class(toggle), "set_group", 1), toggle, noGroup, NULL);
    SetProperty(toggle, "SetIsOnWithoutNotify", &on);
    return nil;
}

static void SettingsMoveBefore(Object *transform, Object *next) {
    if (!transform || !next || Get(transform, "get_parent") != Get(next, "get_parent")) return;
    int32_t index = BoxedInteger(Get(next, "GetSiblingIndex")).intValue;
    SetProperty(transform, "SetSiblingIndex", &index);
}

static float SettingsScrollTarget(Object *scroll, Object *section) {
    Object *content = Get(scroll, "get_content");
    Object *contentRect = Get(content, "get_rect");
    Object *viewRect = Get(Get(scroll, "get_viewport"), "get_rect");
    Object *sectionRect = Get(section, "get_rect");
    if (!contentRect || !viewRect || !sectionRect) return 0;
    float contentBounds[4], viewBounds[4], sectionBounds[4];
    memcpy(contentBounds, unity.object_unbox(contentRect), sizeof(contentBounds));
    memcpy(viewBounds, unity.object_unbox(viewRect), sizeof(viewBounds));
    memcpy(sectionBounds, unity.object_unbox(sectionRect), sizeof(sectionBounds));
    float extent = contentBounds[3] - viewBounds[3];
    if (extent <= 0) return 1;
    float point[] = {0, sectionBounds[1] + sectionBounds[3], 0};
    ClassInfo *transform = FindClass("UnityEngine", "Transform");
    ClassInfo *vector = FindClass("UnityEngine", "Vector3");
    void *args[] = {point};
    Object *world = Call(Overload(transform, "TransformPoint", 1, 0, vector), section, args, NULL);
    if (!world) return 0;
    memcpy(point, unity.object_unbox(world), sizeof(point));
    Object *local = Call(Overload(transform, "InverseTransformPoint", 1, 0, vector), content, args, NULL);
    if (!local) return 0;
    float offset = contentBounds[1] + contentBounds[3] - ((const float *)unity.object_unbox(local))[1];
    return fminf(1, fmaxf(0, 1 - offset / extent));
}

static void SettingsLabels(Object *root, NSString *text) {
    ClassInfo *localizable = FindClass("TheBazaar.UIScripts", "LocalizableTextComponent") ?:
        FindClass("TheBazaar.Utilities", "LocalizableTextComponent") ?: FindClass("", "LocalizableTextComponent");
    for (NSValue *entry in SettingsComponents(root, localizable)) SettingsDestroy(entry.pointerValue);
    for (NSValue *entry in SettingsComponents(root, FindClass("TMPro", "TextMeshProUGUI"))) {
        Object *label = entry.pointerValue;
        SetProperty(label, "set_text", unity.string_new(text.UTF8String));
        Object *fontStyle = Get(label, "get_fontStyle");
        uint32_t style = fontStyle ? *(const uint32_t *)unity.object_unbox(fontStyle) : 0;
        style &= ~16u; // TMP UpperCase
        SetProperty(label, "set_fontStyle", &style);
    }
}

@interface PreviewSettings : NSObject
- (void)update;
@end

@implementation PreviewSettings {
    GCHandle _section;
    GCHandle _navigation;
    GCHandle _setting;
    GCHandle _combatSetting;
    GCHandle _scroll;
    GCHandle _navigationBackground;
    BOOL _selected;
    BOOL _nativeNavigation;
    BOOL _previousSetting;
    BOOL _previousCombatSetting;
    NSTimeInterval _nextSearch;
    NSString *_lastStatus;
}

- (void)record:(NSString *)status {
    if ([_lastStatus isEqual:status]) return;
    _lastStatus = status;
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *message = [NSString stringWithFormat:@"%s\n%@\n", BPP_BUILD_MARKER, status];
    [message writeToURL:[caches URLByAppendingPathComponent:@"BPPPreviewSettings.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (void)clearHandles {
    GCHandle *handles[] = {&_section, &_navigation, &_setting, &_combatSetting, &_scroll, &_navigationBackground};
    for (size_t i = 0; i < sizeof(handles) / sizeof(handles[0]); i++) {
        if (*handles[i]) unity.gchandle_free(*handles[i]);
        *handles[i] = 0;
    }
    _selected = NO;
    _nativeNavigation = NO;
}

- (void)prepareManualNavigation:(Object *)nav toggle:(Object *)toggle {
    Object *background = [SettingsComponents(SettingsFindTransform(nav, "Btn_Bg"), FindClass("UnityEngine.UI", "Image")) firstObject].pointerValue;
    Object *label = [SettingsComponents(SettingsFindTransform(nav, "Btn_Label"), FindClass("TMPro", "TextMeshProUGUI")) firstObject].pointerValue;
    if (background) _navigationBackground = unity.gchandle_new(background, false);
    if (!label) return;
    int32_t colorTint = 1;
    SetProperty(toggle, "set_transition", &colorTint);
    SetProperty(toggle, "set_targetGraphic", label);
    Object *colors = Get(toggle, "get_colors");
    if (!colors) return;
    ClassInfo *type = unity.object_get_class(colors);
    float normal[] = {1, 1, 1, 1}, pressed[] = {.9f, .68f, .43f, 1};
    void *normalArgs[] = {normal}, *pressedArgs[] = {pressed};
    void *block = unity.object_unbox(colors);
    Call(Method(type, "set_normalColor", 1), block, normalArgs, NULL);
    Call(Method(type, "set_pressedColor", 1), block, pressedArgs, NULL);
    SetProperty(toggle, "set_colors", block);
}

- (void)installInDialog:(Object *)dialog {
    ClassInfo *toggleType = FindClass("UnityEngine.UI", "Toggle");
    ClassInfo *spyType = FindClass("TheBazaar.UI.Components", "ScrollSpyController");
    Object *spy = [SettingsComponents(dialog, spyType) firstObject].pointerValue;
    Object *scroll = Field(spy, "_scrollRect");
    Object *content = Get(scroll, "get_content");
    if (!content) {
        [self record:spy ? @"settings-scroll-content-missing" : @"settings-scroll-spy-missing"];
        return;
    }
    Object *supportSection = SettingsFindTransform(content, "Sec_Support");
    Object *navigation = SettingsFindTransform(Get(dialog, "get_transform"),
        "ScalerOffset/SplitContainer/LeftPanel/Scroll View - Navigation/Viewport/Content/Btn_Support");
    Object *donor = NULL;
    const char *fields[] = {"_keywordLegend", "_socketEffectLegend", "_fastForwardFirstFight", "_hideOpponentNamesToggle", "_anonymousModeToggle"};
    for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++) {
        Object *candidate = Field(dialog, fields[i]);
        if (candidate && BoxedTrue(Get(Get(candidate, "get_gameObject"), "get_activeInHierarchy"))) {
            donor = candidate;
            break;
        }
    }
    Object *donorRoot = Get(donor, "get_transform");
    if (!donorRoot) donorRoot = SettingsFindTransform(content, "Sec_Gameplay/Checkbox_SocketEffectLegend");
    Object *donorSection = SettingsChildOf(content, donorRoot);
    if (!supportSection || !navigation || !donorSection || donorSection == donorRoot) {
        [self record:[NSString stringWithFormat:@"settings-donor-missing section=%d nav=%d row=%d",
            supportSection != NULL, navigation != NULL, donorSection != NULL && donorSection != donorRoot]];
        return;
    }
    while (Get(donorRoot, "get_parent") != donorSection) {
        Object *parent = Get(donorRoot, "get_parent");
        if (SettingsComponents(parent, FindClass("UnityEngine.UI", "Selectable")).count != 1) break;
        donorRoot = parent;
    }
    Object *section = SettingsClone(supportSection, content);
    Object *nav = SettingsClone(navigation, Get(navigation, "get_parent"));
    Object *navToggle = [SettingsComponents(nav, toggleType) firstObject].pointerValue;
    Object *header = SettingsFindTransform(section, "Label_Support");
    if (section && header) {
        int32_t count = BoxedInteger(Get(section, "get_childCount")).intValue;
        for (int32_t i = count - 1; i >= 0; i--) {
            void *args[] = {&i};
            Object *child = Call(Method(unity.object_get_class(section), "GetChild", 1), section, args, NULL);
            if (child != header) SettingsDestroy(Get(child, "get_gameObject"));
        }
    }
    Object *row = header && navToggle ? SettingsClone(donorRoot, section) : NULL;
    Object *toggle = [SettingsComponents(row, toggleType) firstObject].pointerValue;
    Object *combatRow = row ? SettingsClone(donorRoot, section) : NULL;
    Object *combatToggle = [SettingsComponents(combatRow, toggleType) firstObject].pointerValue;
    _previousSetting = EnchantAlways();
    _previousCombatSetting = BPPCombatStatusIsEnabled();
    NSString *navigationFailure = SettingsResetToggle(navToggle, false);
    NSString *settingFailure = SettingsResetToggle(toggle, _previousSetting);
    NSString *combatFailure = SettingsResetToggle(combatToggle, _previousCombatSetting);
    if (navigationFailure || settingFailure || combatFailure) {
        [self record:[NSString stringWithFormat:@"settings-toggle-initialization-failed nav=%@ row=%@ combat=%@",
            navigationFailure ?: @"ready", settingFailure ?: @"ready", combatFailure ?: @"ready"]];
        SettingsDestroy(Get(nav, "get_gameObject"));
        SettingsDestroy(Get(section, "get_gameObject"));
        return;
    }
    SettingsLabels(header, @"BazaarPlusPlus");
    SettingsLabels(nav, @"BazaarPlusPlus");
    NSString *language = PreviewLanguage().lowercaseString;
    SettingsLabels(row, [language hasPrefix:@"zh-t"] ? @"預設開啟附魔預覽" :
        !language.length || [language hasPrefix:@"zh"] ? @"附魔预览默认开启" : @"Show enchant previews by default");
    SettingsLabels(combatRow, [language hasPrefix:@"zh-t"] ? @"戰鬥狀態" :
        !language.length || [language hasPrefix:@"zh"] ? @"战斗状态" : @"Combat status");
    _section = unity.gchandle_new(section, false);
    _navigation = unity.gchandle_new(navToggle, false);
    _setting = unity.gchandle_new(toggle, false);
    _combatSetting = unity.gchandle_new(combatToggle, false);
    _scroll = unity.gchandle_new(scroll, false);
    Object *mobileSection = SettingsFindTransform(content, "Sec_Mobile");
    Object *mobileNavigation = SettingsFindTransform(Get(nav, "get_parent"), "Btn_Mobile");
    SettingsMoveBefore(nav, mobileNavigation);
    SettingsMoveBefore(section, mobileSection);
    bool active = true;
    Object *divider = SettingsClone(SettingsFindTransform(content, "Divider_3"), content);
    if (divider) {
        SettingsMoveBefore(divider, mobileSection);
        SetProperty(Get(divider, "get_gameObject"), "SetActive", &active);
    }
    SetProperty(Get(section, "get_gameObject"), "SetActive", &active);
    SetProperty(Get(nav, "get_gameObject"), "SetActive", &active);
    SetProperty(Get(row, "get_gameObject"), "SetActive", &active);
    SetProperty(Get(combatRow, "get_gameObject"), "SetActive", &active);
    NSString *navigationIssue = SettingsInsertSection(spy, nav, section, mobileSection);
    _nativeNavigation = !navigationIssue;
    if (navigationIssue) [self prepareManualNavigation:nav toggle:navToggle];
    [self record:_nativeNavigation ? @"settings-mounted-native-scroll-spy" :
        [@"settings-mounted-manual-scroll " stringByAppendingString:navigationIssue]];
    void *layoutArgs[] = {content};
    Call(Method(FindClass("UnityEngine.UI", "LayoutRebuilder"), "ForceRebuildLayoutImmediate", 1), NULL, layoutArgs, NULL);
}

- (void)update {
    Object *section = _section ? unity.gchandle_get_target(_section) : NULL;
    Object *sectionObject = Get(section, "get_gameObject");
    if (!sectionObject) {
        [self clearHandles];
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now < _nextSearch) return;
        _nextSearch = now + .75;
        if (!_lastStatus) [self record:@"waiting-for-native-settings"];
        ClassInfo *dialogType = FindClass("", "OptionsDialogController") ?:
            FindClass("TheBazaar", "OptionsDialogController") ?: FindClass("TheBazaar.UIScripts", "OptionsDialogController");
        if (!dialogType) return;
        void *args[] = {unity.type_get_object(unity.class_get_type(dialogType))};
        ClassInfo *unityObject = FindClass("UnityEngine", "Object"), *systemType = FindClass("System", "Type");
        const MethodInfo *find = Overload(unityObject, "FindFirstObjectByType", 1, 0, systemType) ?:
            Overload(unityObject, "FindObjectOfType", 1, 0, systemType);
        Object *dialog = Call(find, NULL, args, NULL);
        if (!BoxedTrue(Get(Get(dialog, "get_gameObject"), "get_activeInHierarchy"))) {
            Object *all = Call(Overload(FindClass("UnityEngine", "Resources"), "FindObjectsOfTypeAll", 1, 0, systemType),
                NULL, args, NULL);
            for (NSValue *entry in CardsIn(all, dialogType)) {
                Object *candidate = entry.pointerValue;
                if (!BoxedTrue(Get(Get(candidate, "get_gameObject"), "get_activeInHierarchy"))) continue;
                dialog = candidate;
                break;
            }
        }
        if (dialog && BoxedTrue(Get(Get(dialog, "get_gameObject"), "get_activeInHierarchy"))) [self installInDialog:dialog];
        return;
    }
    if (!BoxedTrue(Get(sectionObject, "get_activeInHierarchy"))) return;
    Object *nav = unity.gchandle_get_target(_navigation);
    Object *toggle = unity.gchandle_get_target(_setting);
    Object *scroll = unity.gchandle_get_target(_scroll);
    BOOL selected = BoxedTrue(Get(nav, "get_isOn"));
    if (!_nativeNavigation && !selected && _selected) {
        Object *position = Get(scroll, "get_verticalNormalizedPosition");
        if (position && fabsf(*(const float *)unity.object_unbox(position) - SettingsScrollTarget(scroll, section)) <= .025f) {
            bool on = true;
            SetProperty(nav, "SetIsOnWithoutNotify", &on);
            selected = YES;
        }
    }
    if (!_nativeNavigation && selected && !_selected) {
        float end = SettingsScrollTarget(scroll, section);
        Get(scroll, "StopMovement");
        SetProperty(scroll, "set_verticalNormalizedPosition", &end);
    } else if (!_nativeNavigation && selected) {
        Object *position = Get(scroll, "get_verticalNormalizedPosition");
        if (position && fabsf(*(const float *)unity.object_unbox(position) - SettingsScrollTarget(scroll, section)) > .025f) {
            bool off = false;
            SetProperty(nav, "SetIsOnWithoutNotify", &off);
            selected = NO;
        }
    }
    _selected = selected;
    if (_navigationBackground) {
        float color[] = {1, selected ? .86f : 1, selected ? .66f : 1, 1};
        SetProperty(unity.gchandle_get_target(_navigationBackground), "set_color", color);
    }
    BOOL on = BoxedTrue(Get(toggle, "get_isOn"));
    if (on != _previousSetting) {
        _previousSetting = on;
        [NSUserDefaults.standardUserDefaults setBool:on forKey:EnchantAlwaysPreference];
    }
    Object *combatToggle = _combatSetting ? unity.gchandle_get_target(_combatSetting) : NULL;
    if (combatToggle) {
        BOOL combatOn = BoxedTrue(Get(combatToggle, "get_isOn"));
        if (combatOn != _previousCombatSetting) {
            _previousCombatSetting = combatOn;
            BPPCombatStatusSetEnabled(combatOn);
        }
    }
}
@end

static NSDictionary *EnchantmentSnapshot(Object *card) {
    return @{@"item": ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card],
        @"tier": EnumName(Get(card, "get_Tier")) ?: @"",
        @"section": EnumName(Get(card, "get_Section")) ?: @"",
        @"enchantment": EnumName(Get(card, "get_Enchantment")) ?: @"",
        @"attributes": ReadItemAttributes(Get(card, "get_Attributes")) ?: @{},
        @"template": TemplateID(Get(card, "get_TemplateId")) ?: @""};
}

static NSArray *ItemPreviewInventoryState(Object *player) {
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    ClassInfo *skillType = FindClass("BazaarGameClient.Domain.Models.Cards", "SkillCard");
    NSArray *groups = @[
        CardsIn(Get(Get(player, "get_Hand"), "GetItems"), itemType) ?: @[],
        CardsIn(Get(Get(player, "get_Stash"), "GetItems"), itemType) ?: @[],
        CardsIn(Get(player, "get_Skills"), skillType) ?: @[]
    ];
    NSMutableArray *inventory = [NSMutableArray array];
    for (NSArray<NSValue *> *group in groups) {
        NSMutableArray *cards = [NSMutableArray array];
        for (NSValue *entry in group) {
            Object *card = entry.pointerValue;
            Object *socket = Get(card, "get_LeftSocketId");
            Object *attributes = Get(card, "get_Attributes");
            [cards addObject:@[
                ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card],
                EnumName(Get(card, "get_Tier")) ?: @"",
                EnumName(Get(card, "get_Enchantment")) ?: @"",
                ManagedString(socket) ?: TemplateID(socket) ?: BoxedInteger(socket) ?: @"",
                @((uintptr_t)attributes), BoxedInteger(Field(attributes, "_version")) ?: @0
            ]];
        }
        [inventory addObject:cards];
    }
    return inventory;
}

@interface ItemUpgradeWork : NSObject
@property(nonatomic) GCHandle card;
@property(nonatomic) NSDictionary *key;
@property(nonatomic) NSDictionary *context;
@property(nonatomic) NSDictionary *input;
@property(nonatomic) NSString *nextTier;
@property(nonatomic, weak) WKWebView *worker;
@end

@implementation ItemUpgradeWork
- (void)dealloc { if (_card) unity.gchandle_free(_card); }
@end

@interface ItemPreviews : NSObject
@property(nonatomic) ItemPreviewView *view;
@property(nonatomic, weak) WKWebView *sceneWorker;
@property(nonatomic) NSDictionary *sceneInput;
@property(nonatomic) NSDictionary *scene;
@property(nonatomic) NSTimeInterval sceneRetry;
@property(nonatomic) NSUInteger sceneGeneration;
@property(nonatomic) BOOL scenePending;
@property(nonatomic) uintptr_t runIdentity;
@property(nonatomic) GCHandle item;
@property(nonatomic) GCHandle tooltipController;
@property(nonatomic) uintptr_t intendedController;
@property(nonatomic) GCHandle previewCardController;
@property(nonatomic) BOOL ownsNativeUpgrade;
@property(nonatomic) NSString *itemKey;
@property(nonatomic) NSMutableDictionary<NSString *, NSNumber *> *upgradeOverrides;
@property(nonatomic) NSMutableDictionary<NSString *, NSNumber *> *enchantOverrides;
@property(nonatomic) BOOL upgradeShown;
@property(nonatomic) BOOL enchantShown;
@property(nonatomic) BOOL ownItem;
@property(nonatomic) NSString *upgradeText;
@property(nonatomic) NSDictionary *upgradeComparison;
@property(nonatomic) NSArray<NSDictionary *> *upgradeLines;
@property(nonatomic) NSString *enchantmentText;
@property(nonatomic) BOOL enchantAlways;
@property(nonatomic) BOOL keepingExitContent;
@property(nonatomic) NSUInteger enchantmentGeneration;
@property(nonatomic) NSCache<NSDictionary *, NSString *> *enchantmentCache;
@property(nonatomic) NSDictionary *enchantmentContext;
@property(nonatomic) NSDictionary *enchantmentJob;
@property(nonatomic) NSDictionary *visibleEnchantmentKey;
@property(nonatomic) GCHandle enchantmentCard;
@property(nonatomic) NSTimer *enchantmentTimer;
@property(nonatomic) NSArray<NSString *> *enchantmentNames;
@property(nonatomic) NSMutableArray<NSDictionary *> *enchantmentRows;
@property(nonatomic) NSUInteger enchantmentIndex;
@property(nonatomic) dispatch_queue_t enchantmentQueue;
@property(nonatomic) NSMutableSet<NSString *> *prewarmedItems;
@property(nonatomic) NSMutableSet<NSString *> *prewarmedUpgrades;
@property(nonatomic) NSCache<NSDictionary *, NSDictionary *> *upgradeCache;
@property(nonatomic) NSMutableDictionary<NSDictionary *, ItemUpgradeWork *> *upgradeWork;
@property(nonatomic) NSArray *enchantmentInventory;
@property(nonatomic) NSTimeInterval inventoryCheckedAt;
- (void)updateWithData:(ClassInfo *)data role:(NSString *)role run:(Object *)run
               player:(Object *)player controller:(Object *)controller worker:(WKWebView *)worker;
- (BOOL)waitingOnController:(Object *)controller;
- (void)keepUpgradeValuesOnController:(Object *)controller;
- (void)hide;
@end

@implementation ItemPreviews

- (instancetype)init {
    if ((self = [super init])) {
        _enchantmentCache = [NSCache new];
        _enchantmentCache.countLimit = 48;
        _prewarmedItems = [NSMutableSet set];
        _prewarmedUpgrades = [NSMutableSet set];
        _upgradeCache = [NSCache new];
        _upgradeCache.countLimit = 40;
        _upgradeWork = [NSMutableDictionary dictionary];
        _enchantmentQueue = dispatch_queue_create("bpp.enchantment.presentation", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)cancelEnchantmentJob {
    [self.enchantmentTimer invalidate];
    self.enchantmentTimer = nil;
    if (self.enchantmentCard) unity.gchandle_free(self.enchantmentCard);
    self.enchantmentCard = 0;
    self.enchantmentJob = nil;
    self.enchantmentGeneration++;
}

- (void)advanceEnchantmentJob {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self cancelEnchantmentJob];
        return;
    }
    ClassInfo *data = FindClass("TheBazaar", "Data");
    Object *run = StaticProperty(data, "Run");
    Object *card = unity.gchandle_get_target(self.enchantmentCard);
    if (!card || !run || [(NSNumber *)self.enchantmentContext[@"run"] unsignedLongLongValue] != (uintptr_t)run ||
        [self.enchantmentContext[@"state"] unsignedLongLongValue] != (uintptr_t)StaticProperty(data, "CurrentState") ||
        BoxedTrue(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL))) {
        [self cancelEnchantmentJob];
        return;
    }
    Object *template = ItemTemplate(data, card);
    if (self.enchantmentIndex < self.enchantmentNames.count && template) {
        NSString *name = self.enchantmentNames[self.enchantmentIndex++];
        ClassInfo *type = FindClass("BazaarGameShared.Domain.Core.Types", "EEnchantmentType");
        Object *key = NamedEnum(type, name.UTF8String);
        Object *enchantment = EnumDictionaryValue(Get(template, "get_Enchantments"), key);
        if (enchantment) {
            NSString *effect = RenderEnchantment(card, template, run, key, enchantment) ?: @"效果暂不可用";
            [self.enchantmentRows addObject:@{@"name": name, @"label": EnchantmentLabel(key, name), @"effect": effect}];
        }
        return;
    }
    NSDictionary *job = self.enchantmentJob;
    if (![job[@"card"] isEqual:EnchantmentSnapshot(card)]) {
        [self cancelEnchantmentJob];
        return;
    }
    NSArray<NSDictionary *> *rows = [self.enchantmentRows copy];
    BOOL hasCandidates = self.enchantmentNames != nil;
    NSUInteger generation = self.enchantmentGeneration;
    [self.enchantmentTimer invalidate];
    self.enchantmentTimer = nil;
    dispatch_async(self.enchantmentQueue, ^{
        NSString *text = hasCandidates ? FormatEnchantmentRows(rows, job[@"scene"]) : @"暂时无法读取附魔效果";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.enchantmentGeneration) return;
            [self.enchantmentCache setObject:text forKey:job];
            [self cancelEnchantmentJob];
            if (!self.keepingExitContent && self.enchantShown && [self.visibleEnchantmentKey isEqual:job]) {
                self.enchantmentText = text;
                [self present];
            }
        });
    });
}

- (NSDictionary *)enchantmentKeyFor:(Object *)card ownItem:(BOOL)ownItem {
    return @{@"card": EnchantmentSnapshot(card), @"scene": ownItem ? self.scene ?: @{} : @{}};
}

- (void)prepareEnchantment:(NSDictionary *)key card:(Object *)card template:(Object *)template {
    if (!card || !template || [self.enchantmentJob isEqual:key]) return;
    [self cancelEnchantmentJob];
    self.enchantmentCard = unity.gchandle_new(card, false);
    if (!self.enchantmentCard) return;
    self.enchantmentJob = key;
    self.enchantmentNames = EnchantmentCandidates(card, template);
    NSArray<NSString *> *allowed = key[@"scene"][@"enchantments"];
    if (allowed.count && self.enchantmentNames) {
        NSMutableArray<NSString *> *eligible = [NSMutableArray array];
        NSSet *names = [NSSet setWithArray:[allowed valueForKey:@"lowercaseString"]];
        for (NSString *name in self.enchantmentNames) {
            if ([names containsObject:name.lowercaseString]) [eligible addObject:name];
        }
        self.enchantmentNames = eligible;
    }
    self.enchantmentRows = [NSMutableArray array];
    self.enchantmentIndex = 0;
    __weak ItemPreviews *previews = self;
    // Native tooltip evaluation uses the game context. Spread it over timer turns;
    // the worker queue receives only copied strings and never touches Unity.
    self.enchantmentTimer = [NSTimer scheduledTimerWithTimeInterval:1. / 30 repeats:YES block:^(NSTimer *timer) {
        [previews advanceEnchantmentJob];
    }];
}

- (void)prepareInventoryEnchantments:(Object *)player data:(ClassInfo *)data {
    if (self.enchantmentJob) return;
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    if (!itemType) return;
    for (NSString *getter in @[@"get_Hand", @"get_Stash"]) {
        for (NSValue *entry in CardsIn(Get(Get(player, getter.UTF8String), "GetItems"), itemType)) {
            Object *card = entry.pointerValue;
            NSString *instance = ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card];
            if ([self.prewarmedItems containsObject:instance]) continue;
            NSDictionary *key = [self enchantmentKeyFor:card ownItem:YES];
            [self.prewarmedItems addObject:instance];
            if ([self.enchantmentCache objectForKey:key]) continue;
            [self prepareEnchantment:key card:card template:ItemTemplate(data, card)];
            if (self.enchantmentJob) return;
        }
    }
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (!lookup || !(game.method_get_flags(lookup, NULL) & 0x10)) return;
    Object *selection = Get(StaticProperty(data, "CurrentState"), "get_SelectionSet");
    NSUInteger remaining = 12;
    for (NSValue *entry in CardsIn(selection, stringType)) {
        if (!remaining) break;
        remaining--;
        void *args[] = {entry.pointerValue};
        Object *card = Call(lookup, NULL, args, NULL);
        if (!card || !unity.class_is_assignable_from(itemType, unity.object_get_class(card)) || Get(card, "get_Owner")) continue;
        NSString *instance = ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card];
        if ([self.prewarmedItems containsObject:instance]) continue;
        [self.prewarmedItems addObject:instance];
        NSDictionary *key = [self enchantmentKeyFor:card ownItem:NO];
        if ([self.enchantmentCache objectForKey:key]) continue;
        [self prepareEnchantment:key card:card template:ItemTemplate(data, card)];
        if (self.enchantmentJob) return;
    }
}

- (void)endNativeUpgrade:(BOOL)refresh {
    if (!self.previewCardController) return;
    Object *cardController = unity.gchandle_get_target(self.previewCardController);
    Object *tooltip = self.tooltipController ? unity.gchandle_get_target(self.tooltipController) : NULL;
    if (self.ownsNativeUpgrade && Get(cardController, "get_gameObject")) Get(cardController, "ExitUpgradePreview");
    if (refresh && tooltip && self.item && Get(tooltip, "get_CurrentCard") == unity.gchandle_get_target(self.item)) {
        RefreshItemTooltip(tooltip, cardController);
        ReflowItemTooltip(tooltip);
        [self.view invalidateLayout];
        [self.view syncLayoutWithContent];
    }
    unity.gchandle_free(self.previewCardController);
    self.previewCardController = 0;
    self.ownsNativeUpgrade = NO;
}

- (void)updateNativeUpgradeWithData:(ClassInfo *)data content:(Object *)content {
    if (!self.upgradeShown || !self.upgradeComparison) {
        [self endNativeUpgrade:YES];
        return;
    }
    if (self.previewCardController || !self.tooltipController || self.upgradeText) return;
    Object *tooltip = unity.gchandle_get_target(self.tooltipController);
    Object *card = unity.gchandle_get_target(self.item);
    Object *cardController = ItemCardController(data, card);
    Object *active = Field(cardController, "_isInUpgradePreview");
    if (!cardController || !active) {
        self.upgradeText = @"暂时无法显示升级效果";
        return;
    }
    self.previewCardController = unity.gchandle_new(cardController, false);
    if (!self.previewCardController) return;
    if (!BoxedTrue(active)) {
        BOOL entered = NO;
        Call(Method(unity.object_get_class(cardController), "EnterUpgradePreview", 0), cardController, NULL, &entered);
        if (!entered) {
            [self endNativeUpgrade:NO];
            self.upgradeText = @"暂时无法显示升级效果";
            return;
        }
        self.ownsNativeUpgrade = YES;
        RefreshItemTooltip(tooltip, cardController);
    }
    CompareItemEffectLines(content, self.upgradeLines);
    CompareItemCooldown(tooltip, self.upgradeComparison);
    ReflowItemTooltip(tooltip);
    [self.view invalidateLayout];
    [self.view syncLayoutWithContent];
}

- (void)storeSwitches {
    if (!self.itemKey || !self.view) return;
    BOOL upgrade = self.view.upgradeOn, enchant = self.view.enchantOn;
    if (upgrade != self.upgradeShown) self.upgradeOverrides[self.itemKey] = @(upgrade);
    if (enchant != self.enchantShown) self.enchantOverrides[self.itemKey] = @(enchant);
    self.upgradeShown = upgrade;
    self.enchantShown = enchant;
}

- (void)hide {
    [self storeSwitches];
    [self endNativeUpgrade:NO];
    if (self.view) [NSNotificationCenter.defaultCenter postNotificationName:BPPItemTooltipVisibilityChanged object:@NO];
    [self.view remove];
    self.view = nil;
    if (!self.item) return;
    unity.gchandle_free(self.item);
    if (self.tooltipController) unity.gchandle_free(self.tooltipController);
    self.tooltipController = 0;
    self.item = 0;
    self.itemKey = nil;
    self.upgradeText = nil;
    self.upgradeComparison = nil;
    self.upgradeLines = nil;
    self.enchantmentText = nil;
    self.visibleEnchantmentKey = nil;
}

- (void)present {
    [self.view showUpgrade:self.upgradeShown ? self.upgradeText : nil
        enchantment:self.enchantShown ? self.enchantmentText : nil];
}

- (BOOL)waitingOnController:(Object *)controller {
    if (self.intendedController != (uintptr_t)controller) return NO;
    if (!self.view.hasLayout || !self.tooltipController) return YES;
    return (self.ownItem && self.sceneInput.count && !self.scene) ||
        (self.enchantShown && !self.enchantmentText) ||
        (self.upgradeShown && !self.upgradeText && !self.previewCardController);
}

- (void)keepUpgradeValuesOnController:(Object *)controller {
    if (!self.upgradeShown || !self.upgradeComparison || !self.previewCardController ||
        !self.tooltipController || unity.gchandle_get_target(self.tooltipController) != controller) return;
    Object *scroll = Get(controller, "get_MobileSecondaryTooltipScrollRect") ?:
        Field(controller, "_mobileSecondaryTooltipScrollRect");
    CompareItemEffectLines(Get(scroll, "get_content"), self.upgradeLines);
    CompareItemCooldown(controller, self.upgradeComparison);
}

- (void)applySceneDefaults {
    if (!self.itemKey || !self.view) return;
    BOOL upgradeDefault = self.ownItem && [self.scene[@"upgradeDefault"] boolValue];
    BOOL enchantDefault = self.enchantAlways || (self.ownItem && [self.scene[@"enchantDefault"] boolValue]);
    self.upgradeShown = self.upgradeOverrides[self.itemKey] ?
        self.upgradeOverrides[self.itemKey].boolValue : upgradeDefault;
    self.enchantShown = self.enchantOverrides[self.itemKey] ?
        self.enchantOverrides[self.itemKey].boolValue : enchantDefault;
    self.view.upgradeOn = self.upgradeShown;
    self.view.enchantOn = self.enchantShown;
}

- (void)resolveScene:(NSDictionary *)input worker:(WKWebView *)worker run:(Object *)run {
    if (self.runIdentity != (uintptr_t)run || ![self.sceneInput isEqual:input]) {
        [self hide];
        self.runIdentity = (uintptr_t)run;
        self.sceneInput = input;
        self.sceneGeneration++;
        self.scene = nil;
        self.scenePending = NO;
        self.sceneRetry = 0;
        [self.prewarmedItems removeAllObjects];
        self.upgradeOverrides = [NSMutableDictionary dictionary];
        self.enchantOverrides = [NSMutableDictionary dictionary];
    }
    if (self.sceneWorker != worker) {
        self.sceneWorker = worker;
        self.sceneGeneration++;
        self.scenePending = NO;
        self.upgradeText = nil;
        self.upgradeComparison = nil;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.scene || self.scenePending || !worker || now < self.sceneRetry) return;
    self.scenePending = YES;
    self.sceneRetry = now + 1;
    NSUInteger generation = self.sceneGeneration;
    [worker callAsyncJavaScript:@"return await globalThis.itemPreviewScene(scene);"
        arguments:@{@"scene": input} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id snapshot, NSError *error) {
            if (generation != self.sceneGeneration) return;
            self.scenePending = NO;
            if (!error && [snapshot isKindOfClass:NSDictionary.class]) {
                [self storeSwitches];
                self.scene = snapshot;
                [self.prewarmedItems removeAllObjects];
                self.enchantmentText = nil;
                [self applySceneDefaults];
            }
        }];
}

- (BOOL)upgradeWorkIsCurrent:(ItemUpgradeWork *)job {
    return self.upgradeWork[job.key] == job && [self.enchantmentContext isEqual:job.context] &&
        job.worker && job.worker == self.sceneWorker;
}

- (void)finishUpgrade:(ItemUpgradeWork *)job result:(NSDictionary *)result {
    if ([self upgradeWorkIsCurrent:job] && result) [self.upgradeCache setObject:result forKey:job.key];
    if (self.upgradeWork[job.key] == job) [self.upgradeWork removeObjectForKey:job.key];
}

- (void)projectUpgrade:(ItemUpgradeWork *)job input:(NSDictionary *)input {
    [job.worker callAsyncJavaScript:@"return await globalThis.projectItemUpgrade(values);"
        arguments:@{@"values": input} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id result, NSError *error) {
            if (![self upgradeWorkIsCurrent:job]) { [self finishUpgrade:job result:nil]; return; }
            ClassInfo *data = FindClass("TheBazaar", "Data");
            Object *source = unity.gchandle_get_target(job.card);
            Object *base = ItemTemplate(data, source);
            Object *next = Get(source, "GetNextTier");
            if (!UpgradeSnapshotMatches(job.input, job.nextTier, source, base, next)) {
                [self finishUpgrade:job result:nil];
                return;
            }
            NSDictionary *values = !error && [result isKindOfClass:NSDictionary.class] ? result : nil;
            if (values && input == job.input) {
                Object *run = StaticProperty(data, "Run");
                Object *projected = ProjectedItem(source, next, values);
                NSDictionary *multipliers = projected && run ? AuraMultipliers(source, projected, run, data) : nil;
                NSMutableDictionary *revised = [input mutableCopy];
                for (NSString *name in multipliers) {
                    if (!revised[name]) continue;
                    NSMutableDictionary *attribute = [revised[name] mutableCopy];
                    [attribute addEntriesFromDictionary:multipliers[name]];
                    revised[name] = attribute;
                }
                if (![revised isEqual:input]) { [self projectUpgrade:job input:revised]; return; }
            }
            NSDictionary *comparison = values ? UpgradeComparison(source, base, next, values) : nil;
            if (!comparison) {
                [self finishUpgrade:job result:(!error ? @{@"text": @"暂时无法读取升级效果"} : nil)];
                return;
            }
            [job.worker callAsyncJavaScript:@"return await globalThis.formatInlineItemUpgrade(comparison);"
                arguments:@{@"comparison": comparison} inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id lines, NSError *failure) {
                    if (![self upgradeWorkIsCurrent:job]) { [self finishUpgrade:job result:nil]; return; }
                    Object *live = unity.gchandle_get_target(job.card);
                    if (!UpgradeSnapshotMatches(job.input, job.nextTier, live, ItemTemplate(data, live), Get(live, "GetNextTier"))) {
                        [self finishUpgrade:job result:nil];
                        return;
                    }
                    [self finishUpgrade:job result:failure ? nil :
                        @{@"comparison": comparison, @"lines": [lines isKindOfClass:NSArray.class] ? lines : @[]}];
                }];
        }];
}

- (void)prepareUpgrade:(Object *)card template:(Object *)template worker:(WKWebView *)worker visible:(BOOL)visible {
    if (!worker || !card || !template || !self.enchantmentContext || (visible && (self.upgradeText || self.upgradeComparison)))
        return;
    NSDictionary *key = EnchantmentSnapshot(card);
    NSDictionary *result = [self.upgradeCache objectForKey:key];
    if (result) {
        if (visible) {
            self.upgradeText = result[@"text"];
            self.upgradeComparison = result[@"comparison"];
            self.upgradeLines = result[@"lines"];
        }
        return;
    }
    if (self.upgradeWork[key] || self.upgradeWork.count >= (visible ? 2 : 1)) return;
    Object *tier = Get(card, "get_Tier"), *next = Get(card, "GetNextTier");
    NSString *currentName = EnumName(tier), *nextName = EnumName(next);
    BOOL maxTier = [currentName isEqual:@"Diamond"] || [currentName isEqual:@"Legendary"] ||
        (currentName && [currentName isEqual:nextName]);
    NSDictionary *query = tier && next && !maxTier ? ItemUpgradeQuery(card, template, tier, next) : nil;
    if (!query || !nextName) {
        NSString *text = maxTier ? @"无下一品阶" : @"暂时无法读取升级效果";
        [self.upgradeCache setObject:@{@"text": text} forKey:key];
        if (visible) self.upgradeText = text;
        return;
    }
    ItemUpgradeWork *job = [ItemUpgradeWork new];
    job.card = unity.gchandle_new(card, false);
    if (!job.card) return;
    job.key = key;
    job.context = self.enchantmentContext;
    job.input = query;
    job.nextTier = nextName;
    job.worker = worker;
    self.upgradeWork[key] = job;
    [self projectUpgrade:job input:query];
}

- (void)prepareInventoryUpgrades:(Object *)player data:(ClassInfo *)data worker:(WKWebView *)worker {
    if (!worker || ![self.scene[@"upgradeDefault"] boolValue] || self.upgradeWork.count) return;
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    for (NSString *getter in @[@"get_Hand", @"get_Stash"]) {
        for (NSValue *entry in CardsIn(Get(Get(player, getter.UTF8String), "GetItems"), itemType)) {
            Object *card = entry.pointerValue;
            NSString *identity = ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card];
            if ([self.prewarmedUpgrades containsObject:identity]) continue;
            [self.prewarmedUpgrades addObject:identity];
            [self prepareUpgrade:card template:ItemTemplate(data, card) worker:worker visible:NO];
            if (self.upgradeWork.count) return;
        }
    }
}

- (void)updateWithData:(ClassInfo *)data role:(NSString *)role run:(Object *)run
               player:(Object *)player controller:(Object *)controller worker:(WKWebView *)worker {
    self.intendedController = 0;
    [self resolveScene:ItemPedestalInput(data, role) worker:worker run:run];
    BOOL always = EnchantAlways();
    if (self.enchantAlways != always) {
        [self storeSwitches];
        self.enchantAlways = always;
        [self applySceneDefaults];
    }
    BOOL ready = role && run && player;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!ready) self.enchantmentInventory = nil;
    if (ready && (!self.enchantmentInventory || now - self.inventoryCheckedAt >= .5)) {
        self.enchantmentInventory = ItemPreviewInventoryState(player);
        self.inventoryCheckedAt = now;
    }
    NSDictionary *context = ready ? @{@"run": @((uintptr_t)run),
        @"state": @((uintptr_t)StaticProperty(data, "CurrentState")), @"role": role,
        @"day": BoxedInteger(Get(run, "get_Day")) ?: @0,
        @"language": PreviewLanguage(),
        @"inventory": self.enchantmentInventory ?: @[]} : nil;
    if (self.enchantmentContext != context && ![self.enchantmentContext isEqual:context]) {
        self.enchantmentContext = context;
        [self cancelEnchantmentJob];
        [self.enchantmentCache removeAllObjects];
        [self.upgradeCache removeAllObjects];
        [self.upgradeWork removeAllObjects];
        [self.prewarmedUpgrades removeAllObjects];
        [self.prewarmedItems removeAllObjects];
        self.enchantmentText = nil;
        self.visibleEnchantmentKey = nil;
    }
    Object *card = Get(controller, "get_CurrentCard") ?: Get(Get(controller, "get_CurrentTooltipData"), "get_CardInstance");
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    if (!ready || !card || !itemType || !unity.class_is_assignable_from(itemType, unity.object_get_class(card))) {
        [self hide];
        if (ready && (self.scene || !self.sceneInput.count)) {
            [self prepareInventoryEnchantments:player data:data];
            [self prepareInventoryUpgrades:player data:data worker:worker];
        }
        return;
    }
    Object *owner = Get(card, "get_Owner");
    NSString *section = EnumName(Get(card, "get_Section"));
    BOOL ownItem = owner == player && ([section isEqual:@"Hand"] || [section isEqual:@"Stash"]);
    Object *template = ItemTemplate(data, card);
    if (!template || (owner && !ownItem)) {
        [self hide];
        return;
    }
    self.intendedController = (uintptr_t)controller;
    Object *scroll = Get(controller, "get_MobileSecondaryTooltipScrollRect") ?:
        Field(controller, "_mobileSecondaryTooltipScrollRect");
    Object *content = Get(scroll, "get_content");
    if (!content) {
        [self hide];
        return;
    }
    if (!self.item || unity.gchandle_get_target(self.item) != card || ![self.view belongsTo:content]) {
        [self hide];
        Object *frame = Field(controller, "bronzeFrameSettings");
        Object *switchSprite = Get(frame, "get_TagFrame") ?: Field(frame, "tagFrame");
        self.view = [[ItemPreviewView alloc] initWithScroll:scroll
            fontSource:PassiveText(PassiveEffect(controller)) switchSprite:switchSprite];
        if (!self.view) return;
        [NSNotificationCenter.defaultCenter postNotificationName:BPPItemTooltipVisibilityChanged object:@YES];
        self.item = unity.gchandle_new(card, false);
        self.tooltipController = unity.gchandle_new(controller, false);
        self.itemKey = ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card];
        self.ownItem = ownItem;
        [self applySceneDefaults];
    }
    [self storeSwitches];
    if (self.upgradeShown) [self prepareUpgrade:card template:template worker:worker visible:YES];
    [self updateNativeUpgradeWithData:data content:content];
    if (self.scene || !self.sceneInput.count) {
        NSDictionary *key = [self enchantmentKeyFor:card ownItem:ownItem];
        if (![self.visibleEnchantmentKey isEqual:key]) {
            self.visibleEnchantmentKey = key;
            self.enchantmentText = nil;
        }
        if (!self.enchantmentText) self.enchantmentText = [self.enchantmentCache objectForKey:key];
        if (!self.enchantmentText && (self.enchantShown || !self.enchantmentJob))
            [self prepareEnchantment:key card:card template:template];
    }
    if (!self.enchantShown || self.enchantmentText) [self prepareInventoryEnchantments:player data:data];
    [self prepareInventoryUpgrades:player data:data worker:worker];
    [self present];
    [self.view syncLayoutWithContent];
}
@end

static NSArray<NSValue *> *FindAllObjects(ClassInfo *type) {
    if (!type) return nil;
    ClassInfo *unityObj = FindClass("UnityEngine", "Object");
    ClassInfo *sysType = FindClass("System", "Type");
    if (!unityObj || !sysType) return nil;
    Object *typeObj = unity.type_get_object(unity.class_get_type(type));
    if (!typeObj) return nil;
    const MethodInfo *find = Overload(unityObj, "FindObjectsByType", 3, 0, sysType);
    if (find && (game.method_get_flags(find, NULL) & 0x10)) {
        int32_t includeInactive = 1;
        int32_t sortMode = 0;
        void *args[] = {typeObj, &includeInactive, &sortMode};
        NSArray *res = CardsIn(Call(find, NULL, args, NULL), type);
        if (res.count) return res;
    }
    ClassInfo *resources = FindClass("UnityEngine", "Resources");
    find = resources ? Overload(resources, "FindObjectsOfTypeAll", 1, 0, sysType) : NULL;
    if (find && (game.method_get_flags(find, NULL) & 0x10)) {
        void *args[] = {typeObj};
        NSArray *res = CardsIn(Call(find, NULL, args, NULL), type);
        if (res.count) return res;
    }
    find = Overload(unityObj, "FindObjectsOfType", 1, 0, sysType);
    if (find && (game.method_get_flags(find, NULL) & 0x10)) {
        void *args[] = {typeObj};
        return CardsIn(Call(find, NULL, args, NULL), type);
    }
    return nil;
}

static BOOL IsActiveInHierarchy(Object *component) {
    if (!component) return NO;
    Object *go = Get(component, "get_gameObject");
    return go && BoxedTrue(Get(go, "get_activeInHierarchy"));
}

static Object *FindSettingsButton(BOOL *outInRun) {
    ClassInfo *fightType = FindClass("", "FightMenuDialog") ?: FindClass("TheBazaar", "FightMenuDialog");
    for (NSValue *entry in FindAllObjects(fightType)) {
        Object *fight = entry.pointerValue;
        Object *holder = Field(fight, "SettingButton") ?: Get(fight, "get_SettingButton")
            ?: Field(fight, "settingButton") ?: Field(fight, "_settingButton");
        Object *button = Get(holder, "GetButton");
        if (IsActiveInHierarchy(button)) {
            if (outInRun) *outInRun = YES;
            return button;
        }
    }
    ClassInfo *settingsType = FindClass("", "SettingDialogsView") ?: FindClass("TheBazaar", "SettingDialogsView");
    for (NSValue *entry in FindAllObjects(settingsType)) {
        Object *view = entry.pointerValue;
        Object *mainMenu = Field(view, "MainMenuSettingOptionButton")
            ?: Get(view, "get_MainMenuSettingOptionButton") ?: Field(view, "_mainMenuSettingOptionButton");
        if (IsActiveInHierarchy(mainMenu)) {
            if (outInRun) *outInRun = NO;
            return mainMenu;
        }
        Object *heroSelect = Field(view, "HeroSelectSettingOptionButton")
            ?: Get(view, "get_HeroSelectSettingOptionButton") ?: Field(view, "_heroSelectSettingOptionButton");
        if (IsActiveInHierarchy(heroSelect)) {
            if (outInRun) *outInRun = NO;
            return heroSelect;
        }
    }
    return NULL;
}

static BOOL ReadFloatValue(Object *value, float *outFloat) {
    if (!IsClass(value, "Single")) return NO;
    float v = *(const float *)unity.object_unbox(value);
    if (!isfinite(v)) return NO;
    if (outFloat) *outFloat = v;
    return YES;
}

static BOOL CanvasGroupVisible(Object *group, float threshold) {
    if (!group) return NO;
    float alpha = 0.0f;
    return ReadFloatValue(Get(group, "get_alpha"), &alpha) && alpha > threshold;
}

static Object *FindSceneObject(ClassInfo *type) {
    if (!type) return NULL;
    Object *inst = StaticProperty(type, "Instance");
    if (inst && Get(inst, "get_gameObject")) return inst;
    ClassInfo *unityObj = FindClass("UnityEngine", "Object");
    ClassInfo *sysType = FindClass("System", "Type");
    Object *typeObj = (unityObj && sysType) ? unity.type_get_object(unity.class_get_type(type)) : NULL;
    const MethodInfo *findFirst = (unityObj && sysType) ? Overload(unityObj, "FindFirstObjectByType", 1, 0, sysType) : NULL;
    Object *found = (findFirst && typeObj && (game.method_get_flags(findFirst, NULL) & 0x10))
        ? Call(findFirst, NULL, (void *[]){typeObj}, NULL) : NULL;
    if (found && unity.class_is_assignable_from(type, unity.object_get_class(found)) && Get(found, "get_gameObject")) {
        return found;
    }
    for (NSValue *entry in FindAllObjects(type)) {
        Object *candidate = entry.pointerValue;
        if (IsActiveInHierarchy(candidate)) return candidate;
    }
    for (NSValue *entry in FindAllObjects(type)) {
        Object *candidate = entry.pointerValue;
        if (candidate && Get(candidate, "get_gameObject")) return candidate;
    }
    return NULL;
}

static BOOL IsEndOfRun(void) {
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *current = StaticProperty(app, "CurrentState");
    if (!current) return NO;
    ClassInfo *ext = FindClass("TheBazaar", "DataExtensions");
    const MethodInfo *isEnd = ext ? Method(ext, "IsEndOfRunState", 1) : NULL;
    if (isEnd && (game.method_get_flags(isEnd, NULL) & 0x10)) {
        void *args[] = {current};
        if (BoxedTrue(Call(isEnd, NULL, args, NULL))) return YES;
    }
    for (ClassInfo *type = unity.object_get_class(current); type; type = game.class_get_parent(type)) {
        const char *name = game.class_get_name(type);
        if (name && strstr(name, "EndOfRun")) return YES;
    }
    return NO;
}

static void ReadRunAndReplayState(BOOL endOfRun, BOOL isInCombat, BOOL *outInRun, BOOL *outReplay) {
    BOOL inRun = isInCombat;
    BOOL replay = NO;
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *current = StaticProperty(app, "CurrentState");
    if (current) {
        ClassInfo *curType = unity.object_get_class(current);
        ClassInfo *replayType = FindClass("TheBazaar", "ReplayState") ?: FindClass("", "ReplayState");
        if (replayType && unity.class_is_assignable_from(replayType, curType)) {
            replay = YES;
            inRun = YES;
        } else if (!endOfRun) {
            ClassInfo *runAppType = FindClass("TheBazaar", "RunAppState") ?: FindClass("", "RunAppState");
            ClassInfo *startRunType = FindClass("TheBazaar", "StartRunAppState") ?: FindClass("", "StartRunAppState");
            if ((runAppType && unity.class_is_assignable_from(runAppType, curType)) ||
                (startRunType && unity.class_is_assignable_from(startRunType, curType))) {
                inRun = YES;
            }
        }
    }
    if (outInRun) *outInRun = inRun;
    if (outReplay) *outReplay = replay;
}

static Object *FindRootCanvas(Object *component) {
    if (!component) return NULL;
    Object *graphic = Get(component, "get_targetGraphic");
    Object *canvas = graphic ? Get(graphic, "get_canvas") : NULL;
    ClassInfo *canvasType = FindClass("UnityEngine", "Canvas");
    ClassInfo *sysType = FindClass("System", "Type");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    ClassInfo *goType = FindClass("UnityEngine", "GameObject");
    Object *typeObj = (canvasType && sysType) ? unity.type_get_object(unity.class_get_type(canvasType)) : NULL;
    if (!canvas && compType && typeObj) {
        const MethodInfo *inParent1 = Overload(compType, "GetComponentInParent", 1, 0, sysType);
        if (inParent1) canvas = Call(inParent1, component, (void *[]){typeObj}, NULL);
        if (!canvas) {
            const MethodInfo *inParent2 = Overload(compType, "GetComponentInParent", 2, 0, sysType);
            if (inParent2) {
                bool includeInactive = true;
                canvas = Call(inParent2, component, (void *[]){typeObj, &includeInactive}, NULL);
            }
        }
    }
    if (!canvas && typeObj) {
        const MethodInfo *getGoComp = goType ? Overload(goType, "GetComponent", 1, 0, sysType) : NULL;
        const MethodInfo *getComp = compType ? Overload(compType, "GetComponent", 1, 0, sysType) : NULL;
        Object *cursor = Get(component, "get_transform");
        while (cursor) {
            Object *go = getGoComp ? Get(cursor, "get_gameObject") : NULL;
            Object *found = (go && getGoComp)
                ? Call(getGoComp, go, (void *[]){typeObj}, NULL)
                : (getComp ? Call(getComp, cursor, (void *[]){typeObj}, NULL) : NULL);
            if (found) { canvas = found; break; }
            cursor = Get(cursor, "get_parent");
        }
    }
    return canvas ? (Get(canvas, "get_rootCanvas") ?: canvas) : NULL;
}

static BOOL WorldToScreen2D(Object *camera, ClassInfo *vec3Type, float x, float y, float z,
                            float *outX, float *outY) {
    if (!camera) {
        *outX = x;
        *outY = y;
        return YES;
    }
    if (!vec3Type) return NO;
    ClassInfo *camType = FindClass("UnityEngine", "Camera");
    ClassInfo *camClass = camType ?: unity.object_get_class(camera);
    float pt[3] = {x, y, z};
    const MethodInfo *m1 = Overload(camClass, "WorldToScreenPoint", 1, 0, vec3Type)
        ?: Overload(unity.object_get_class(camera), "WorldToScreenPoint", 1, 0, vec3Type);
    Object *res = m1 ? Call(m1, camera, (void *[]){pt}, NULL) : NULL;
    if (!res) {
        const MethodInfo *m2 = Overload(camClass, "WorldToScreenPoint", 2, 0, vec3Type)
            ?: Overload(unity.object_get_class(camera), "WorldToScreenPoint", 2, 0, vec3Type);
        if (m2) {
            int32_t eye = 2; // MonoOrStereoscopicEye.Mono
            res = Call(m2, camera, (void *[]){pt, &eye}, NULL);
        }
    }
    if (!res || unity.object_get_class(res) != vec3Type) return NO;
    const float *out = (const float *)unity.object_unbox(res);
    *outX = out[0];
    *outY = out[1];
    return YES;
}

static CGRect NormalizedScreenRect(Object *component, NSString **outDiag) {
    if (outDiag) *outDiag = @"none";
    if (!component) return CGRectZero;
    ClassInfo *rectType = FindClass("UnityEngine", "RectTransform");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    ClassInfo *sysType = FindClass("System", "Type");
    Object *transform = Get(component, "get_transform");
    Object *rect = (transform && rectType && unity.class_is_assignable_from(rectType, unity.object_get_class(transform)))
        ? transform : NULL;
    if (!rect && rectType && compType && sysType) {
        const MethodInfo *getComp = Overload(compType, "GetComponent", 1, 0, sysType);
        if (getComp) {
            void *args[] = {unity.type_get_object(unity.class_get_type(rectType))};
            Object *found = args[0] ? Call(getComp, component, args, NULL) : NULL;
            if (found && unity.class_is_assignable_from(rectType, unity.object_get_class(found))) rect = found;
        }
    }
    if (!rect) {
        if (outDiag) *outDiag = @"no-rect";
        return CGRectZero;
    }
    Object *rootCanvas = FindRootCanvas(component);
    if (!rootCanvas) {
        if (outDiag) *outDiag = @"no-canvas";
        return CGRectZero;
    }
    NSString *renderMode = EnumName(Get(rootCanvas, "get_renderMode"));
    BOOL isOverlay = [renderMode isEqual:@"ScreenSpaceOverlay"];
    Object *camera = isOverlay ? NULL : Get(rootCanvas, "get_worldCamera");

    ClassInfo *vec3Type = FindClass("UnityEngine", "Vector3");
    ClassInfo *vec2Type = FindClass("UnityEngine", "Vector2");
    uint32_t align = 0;
    int32_t stride = vec3Type ? game.class_value_size(vec3Type, &align) : 0;
    if (stride != 12) {
        if (outDiag) *outDiag = @"no-vec3";
        return CGRectZero;
    }
    Object *corners = game.array_new(vec3Type, 4);
    const MethodInfo *getCorners = Method(unity.object_get_class(rect), "GetWorldCorners", 1);
    if (!corners || !getCorners) {
        if (outDiag) *outDiag = @"no-corners-api";
        return CGRectZero;
    }
    BOOL gotCorners = NO;
    Call(getCorners, rect, (void *[]){corners}, &gotCorners);
    if (!gotCorners) {
        if (outDiag) *outDiag = @"corners-call-failed";
        return CGRectZero;
    }

    typedef struct { float x, y, z; } HudVec3;
    typedef struct { float x, y; } HudVec2;
    const uint8_t *base = (const uint8_t *)corners + unity.array_object_header_size();
    HudVec3 c0, c2;
    memcpy(&c0, base, 12);
    memcpy(&c2, base + 24, 12);

    float blX = 0, blY = 0, trX = 0, trY = 0;
    if (!WorldToScreen2D(camera, vec3Type, c0.x, c0.y, c0.z, &blX, &blY) ||
        !WorldToScreen2D(camera, vec3Type, c2.x, c2.y, c2.z, &trX, &trY)) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"proj-fail mode=%@ cam=%d",
            renderMode ?: @"?", camera != NULL];
        return CGRectZero;
    }

    int w = 0, h = 0;
    ClassInfo *screenType = FindClass("UnityEngine", "Screen");
    const MethodInfo *getW = screenType ? Method(screenType, "get_width", 0) : NULL;
    const MethodInfo *getH = screenType ? Method(screenType, "get_height", 0) : NULL;
    if (getW && (game.method_get_flags(getW, NULL) & 0x10)) w = BoxedInteger(Call(getW, NULL, NULL, NULL)).intValue;
    if (getH && (game.method_get_flags(getH, NULL) & 0x10)) h = BoxedInteger(Call(getH, NULL, NULL, NULL)).intValue;
    if (w <= 0 || h <= 0) {
        Object *displaySize = Get(rootCanvas, "get_renderingDisplaySize");
        if (displaySize && vec2Type && unity.object_get_class(displaySize) == vec2Type) {
            HudVec2 ds = *(const HudVec2 *)unity.object_unbox(displaySize);
            if (isfinite(ds.x) && isfinite(ds.y)) {
                w = (int)lroundf(ds.x);
                h = (int)lroundf(ds.y);
            }
        }
    }
    if ((w <= 0 || h <= 0) && camera) {
        w = BoxedInteger(Get(camera, "get_pixelWidth")).intValue;
        h = BoxedInteger(Get(camera, "get_pixelHeight")).intValue;
    }
    if (w <= 0 || h <= 0) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"no-screen mode=%@ cam=%d",
            renderMode ?: @"?", camera != NULL];
        return CGRectZero;
    }

    CGFloat nx = blX / (CGFloat)w;
    CGFloat ny = ((CGFloat)h - trY) / (CGFloat)h;
    CGFloat nw = (trX - blX) / (CGFloat)w;
    CGFloat nh = (trY - blY) / (CGFloat)h;
    if (outDiag) {
        *outDiag = [NSString stringWithFormat:@"mode=%@ cam=%d scr=%dx%d norm=(%.3f,%.3f,%.3f,%.3f)",
            renderMode ?: @"?", camera != NULL, w, h, nx, ny, nw, nh];
    }
    if (!isfinite(nx) || !isfinite(ny) || !isfinite(nw) || !isfinite(nh)) return CGRectZero;
    if (nw <= 0.005 || nh <= 0.005 || nw >= 0.5 || nh >= 0.5) return CGRectZero;
    CGFloat cx = nx + nw * 0.5, cy = ny + nh * 0.5;
    if (cx < 0 || cx > 1 || cy < 0 || cy > 1) return CGRectZero;
    return CGRectMake(nx, ny, nw, nh);
}

static BOOL IsEventCard(Object *card) {
    if (!card) return NO;
    const char *name = game.class_get_name(unity.object_get_class(card)) ?: "";
    NSString *type = EnumName(Get(card, "get_Type"));
    return !strcmp(name, "EventEncounterCard") || !strcmp(name, "EncounterStepCard") ||
        [type isEqual:@"EventEncounter"] || [type isEqual:@"EncounterStep"];
}

static NSArray<NSString *> *EventCandidates(ClassInfo *data) {
    Object *state = StaticProperty(data, "CurrentState");
    ClassInfo *stringType = FindClass("System", "String");
    NSArray *entries = CardsIn(Get(state, "get_SelectionSet"), stringType);
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (lookup && !(game.method_get_flags(lookup, NULL) & 0x10)) lookup = NULL;
    Object *entities = StaticProperty(data, "Entities");
    const MethodInfo *entityLookup = entities
        ? Overload(unity.object_get_class(entities), "get_Item", 1, 0, stringType) : NULL;
    NSMutableOrderedSet<NSString *> *result = [NSMutableOrderedSet orderedSet];
    NSString *current = TemplateID(Get(state, "get_CurrentEncounterId"));
    if (current) [result addObject:current];
    for (NSValue *entry in entries) {
        Object *selection = entry.pointerValue;
        NSString *identifier = TemplateID(selection);
        if (!identifier) {
            void *args[] = {selection};
            Object *card = Call(lookup, NULL, args, NULL) ?: Call(entityLookup, entities, args, NULL);
            if (IsEventCard(card)) identifier = TemplateID(Get(card, "get_TemplateId"));
        }
        if (identifier) [result addObject:identifier];
        if (result.count >= 12) break;
    }
    return result.array;
}

typedef void (*NativeTooltipFade)(Object *, const MethodInfo *);

@interface TooltipDeferredFade : NSObject
@property(nonatomic) GCHandle controller;
@property(nonatomic) uintptr_t tooltip;
@property(nonatomic) const MethodInfo *method;
@property(nonatomic) NativeTooltipFade start;
@end

@implementation TooltipDeferredFade
- (void)dealloc { if (_controller) unity.gchandle_free(_controller); }
@end

@interface TooltipCanvasGate : NSObject
@property(nonatomic) GCHandle controller;
@property(nonatomic) NSArray<NSNumber *> *masks;
@property(nonatomic) float alpha;
@property(nonatomic) NSTimeInterval retryMasksAt;
@property(nonatomic) BOOL dismissing;
@property(nonatomic) NSUInteger dismissalTouch;
@property(nonatomic) NSString *dismissedItem;
@property(nonatomic) BOOL reportedDismissalReplay;
@property(nonatomic) uintptr_t suppressedRequest;
@property(nonatomic) uint32_t suppressedOpeningMark;
- (BOOL)rejectsItem:(NSString *)identity;
- (BOOL)rejectsReplay:(NSString *)identity request:(uintptr_t)request openingMark:(uint32_t)mark deferred:(BOOL)deferred;
- (void)showWithAlpha:(float)alpha;
@end

@implementation TooltipCanvasGate
- (BOOL)rejectsItem:(NSString *)identity {
    return _dismissalTouch && _dismissalTouch == itemTouchNumber && identity && [_dismissedItem isEqual:identity];
}
- (BOOL)rejectsReplay:(NSString *)identity request:(uintptr_t)request openingMark:(uint32_t)mark deferred:(BOOL)deferred {
    return [self rejectsItem:identity] || (!deferred && request && _suppressedRequest == request &&
        _suppressedOpeningMark == mark && identity && [_dismissedItem isEqual:identity]);
}
- (void)setDismissing:(BOOL)dismissing {
    if (_dismissing == dismissing) return;
    _dismissing = dismissing;
    bool blocks = !dismissing;
    for (NSNumber *stored in _masks) {
        SetProperty(unity.gchandle_get_target(stored.unsignedLongLongValue), "set_blocksRaycasts", &blocks);
    }
}
- (void)showWithAlpha:(float)alpha {
    if (_alpha == alpha) return;
    _alpha = alpha;
    for (NSNumber *stored in _masks) {
        SetProperty(unity.gchandle_get_target(stored.unsignedLongLongValue), "set_alpha", &alpha);
    }
}
- (void)dealloc {
    [self showWithAlpha:1];
    for (NSNumber *stored in _masks) {
        GCHandle handle = stored.unsignedLongLongValue;
        SettingsDestroy(unity.gchandle_get_target(handle));
        unity.gchandle_free(handle);
    }
    if (_controller) unity.gchandle_free(_controller);
}
@end

@interface TooltipPresentation : NSObject
@property(nonatomic) GCHandle controller;
@property(nonatomic) uintptr_t subject;
@property(nonatomic) uintptr_t request;
@property(nonatomic) uint32_t openingMark;
@property(nonatomic) NSString *subjectIdentity;
@property(nonatomic) NSString *itemIdentity;
@property(nonatomic) BOOL sharesPrimaryItem;
@property(nonatomic) BOOL waiting;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL level;
@property(nonatomic) BOOL passiveVisible;
@property(nonatomic) BOOL dividerVisible;
@property(nonatomic) NSInteger stripIndex;
@property(nonatomic) TooltipCanvasGate *gate;
@property(nonatomic) NSTimeInterval revealAt;
@property(nonatomic) NSTimeInterval keepUntil;
@property(nonatomic) GCHandle entranceRect;
@property(nonatomic) float entranceDistance;
@property(nonatomic) float entranceOffset;
@property(nonatomic) float lastEntranceX;
@property(nonatomic) BOOL usesMobilePosition;
@property(nonatomic) BOOL reportedPositionReset;
@property(nonatomic) BOOL observedNativeDismissal;
@property(nonatomic) GCHandle selectionSource;
@property(nonatomic) NSString *original;
@property(nonatomic) NSString *rendered;
- (void)setEntranceDisplacement:(float)offset;
@end

@implementation TooltipPresentation
- (void)setEntranceDisplacement:(float)offset {
    Object *rect = _entranceRect ? unity.gchandle_get_target(_entranceRect) : NULL;
    Object *position = Get(rect, "get_anchoredPosition");
    if (!position) return;
    float point[2];
    memcpy(point, unity.object_unbox(position), sizeof(point));
    if (!isfinite(point[0]) || !isfinite(point[1])) return;
    float currentX = point[0];
    if (_usesMobilePosition) {
        Object *bounds = Get(rect, "get_rect");
        float width = bounds ? ((const float *)unity.object_unbox(bounds))[2] : 0;
        if (!isfinite(width) || width <= 0) return;
        point[0] = -width + offset;
    } else {
        // Preserve any native layout update made since the last frame we wrote.
        if (_entranceOffset && fabsf(point[0] - _lastEntranceX) < .25f) point[0] -= _entranceOffset;
        point[0] += offset;
    }
    if (fabsf(point[0] - currentX) >= .01f) SetProperty(rect, "set_anchoredPosition", point);
    _entranceOffset = offset;
    _lastEntranceX = point[0];
}
- (void)dealloc {
    if (_entranceRect) {
        if (_entranceOffset && !_usesMobilePosition) [self setEntranceDisplacement:0];
        unity.gchandle_free(_entranceRect);
    }
    if (_selectionSource) unity.gchandle_free(_selectionSource);
    if (_controller) unity.gchandle_free(_controller);
}
@end

static uint32_t TooltipOpeningMark(Object *controller) {
    Object *lastShown = Field(controller, "_lastNewTooltipShownTime");
    uint32_t bits = 0;
    if (IsClass(lastShown, "Single")) memcpy(&bits, unity.object_unbox(lastShown), sizeof(bits));
    return bits;
}

static NSString *TooltipItemIdentity(Object *card, ClassInfo *itemType) {
    if (!card || !itemType || !unity.class_is_assignable_from(itemType, unity.object_get_class(card))) return nil;
    return ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card];
}

static NSString *TooltipSubjectIdentity(Object *card, Object *tooltip, ClassInfo *itemType, ClassInfo *heroType) {
    NSString *item = TooltipItemIdentity(card, itemType);
    if (item) return item;
    if (IsEventCard(card)) {
        NSString *instance = ItemInstanceID(card);
        return instance.length ? [@"event:" stringByAppendingString:instance]
            : [NSString stringWithFormat:@"event:%p", card];
    }
    if (tooltip && heroType && unity.class_is_assignable_from(heroType, unity.object_get_class(tooltip))) {
        NSNumber *level = PlayerLevel(Field(tooltip, "_player"));
        return level ? [NSString stringWithFormat:@"hero-level:%@", level] : @"hero-level";
    }
    return nil;
}

static NSNumber *ItemSelectionState(Object *source) {
    Object *value = Field(source, "_cardState");
    NSNumber *number = BoxedInteger(value);
    if (number || !EnumName(value)) return number;
    uint32_t alignment = 0;
    return game.class_value_size(unity.object_get_class(value), &alignment) == sizeof(int32_t)
        ? @(*(const int32_t *)unity.object_unbox(value)) : nil;
}

static BOOL FinishItemTooltipFadeIn(Object *controller) {
    Object *sequence = Field(controller, "fadeInSequence");
    if (!sequence) return NO;
    ClassInfo *tweens = FindClass("DG.Tweening", "TweenExtensions");
    void *args[] = {sequence};
    if (!BoxedTrue(Call(Method(tweens, "IsActive", 1), NULL, args, NULL)) ||
        BoxedTrue(Call(Method(tweens, "IsComplete", 1), NULL, args, NULL))) return NO;

    // Preserve the game's show-completed callback while settling its position behind the mask.
    bool callbacks = true;
    void *completeArgs[] = {sequence, &callbacks};
    BOOL completed = NO;
    Call(Method(tweens, "Complete", 2), NULL, completeArgs, &completed);
    return completed;
}

@interface EncounterTooltip : NSObject <WKNavigationDelegate>
@property(nonatomic) CatalogServer *server;
@property(nonatomic) WKWebView *worker;
@property(nonatomic) BOOL loaded;
@property(nonatomic) PreviewSettings *previewSettings;
@property(nonatomic) ItemPreviews *itemPreviews;
@property(nonatomic) BOOL attemptedCanvas;
@property(nonatomic) BOOL hasCanvas;
@property(nonatomic) BOOL reportedNativeFadeHook;
@property(nonatomic) BOOL presenting;
@property(nonatomic) uintptr_t itemController;
@property(nonatomic) uintptr_t itemCard;
@property(nonatomic) NSTimeInterval retryAt;
@property(nonatomic) NSTimeInterval contextAt;
@property(nonatomic) uintptr_t contextRun;
@property(nonatomic) uintptr_t contextState;
@property(nonatomic) NSDictionary *context;
@property(nonatomic) NSMutableDictionary<NSNumber *, TooltipPresentation *> *presentations;
@property(nonatomic) NSMutableDictionary<NSNumber *, TooltipDeferredFade *> *deferredFades;
@property(nonatomic) NSMutableDictionary<NSNumber *, TooltipCanvasGate *> *canvasGates;
@property(nonatomic) CADisplayLink *revealLink;
@property(nonatomic) NSCache<NSDictionary *, NSString *> *previews;
@property(nonatomic) NSCache<NSArray *, NSString *> *descriptions;
@property(nonatomic) NSMutableSet<NSDictionary *> *inFlight;
@property(nonatomic) NSDictionary *warmQuery;
@property(nonatomic) NSMutableArray<NSDictionary *> *samples;
@property(nonatomic) GCHandle settingsAnchor;
@property(nonatomic) BOOL settingsInRun;
@property(nonatomic) NSTimeInterval nextAnchorCheck;
@property(nonatomic) GCHandle popupManager;
@property(nonatomic) NSTimeInterval nextPopupCheck;
@property(nonatomic) GCHandle sceneLoaderHandle;
@property(nonatomic) GCHandle loadingScreenHandle;
@property(nonatomic) GCHandle betweenSceneHandle;
@property(nonatomic) GCHandle searchTransitionHandle;
@property(nonatomic) GCHandle appLoadingHandle;
@property(nonatomic) NSTimeInterval nextTransitionScan;
@property(nonatomic) NSMutableArray<NSString *> *hudHistory;
@property(nonatomic) NSString *lastHudHistoryKey;
@property(nonatomic) BOOL hudPosted;
@property(nonatomic) BOOL lastHudVisible;
@property(nonatomic) BOOL lastHudInRun;
@property(nonatomic) CGRect lastGearRect;
@property(nonatomic) NSString *lastHudDiag;
- (void)beforeCanvas;
- (BOOL)deferFade:(Object *)controller method:(const MethodInfo *)method start:(NativeTooltipFade)start;
@end

static EncounterTooltip *encounterTooltip;

static void BeforeItemCanvas(void *target, const MethodInfo *method) {
    @autoreleasepool { [encounterTooltip beforeCanvas]; }
}

static struct {
    ClassInfo *type;
    NativeTooltipFade start;
} nativeFades[4];

static void DeferTooltipFade(Object *controller, const MethodInfo *method) {
    ClassInfo *type = unity.object_get_class(controller);
    for (size_t i = 0; i < sizeof(nativeFades) / sizeof(nativeFades[0]); i++) {
        if (nativeFades[i].type != type) continue;
        NativeTooltipFade start = nativeFades[i].start;
        @autoreleasepool {
            if (![encounterTooltip deferFade:controller method:method start:start]) start(controller, method);
        }
        return;
    }
}

static BOOL InstallNativeTooltipFade(Object *controller) {
    ClassInfo *type = unity.object_get_class(controller);
    size_t index = 0;
    for (; index < sizeof(nativeFades) / sizeof(nativeFades[0]); index++) {
        if (nativeFades[index].type == type) return YES;
        if (!nativeFades[index].type) break;
    }
    if (index == sizeof(nativeFades) / sizeof(nativeFades[0])) return NO;
    const MethodInfo *method = Method(type, "StartTooltipFadeIn", 0);
    if (!method || !(game.method_get_flags(method, NULL) & 0x40)) return NO;
    uint32_t branch = 0;
    const uint8_t *lookup = (const uint8_t *)game.object_get_virtual_method;
    memcpy(&branch, lookup, sizeof(branch));
    if ((branch & 0xfc000000) != 0x14000000) return NO;
    int64_t displacement = (int32_t)(branch << 6) >> 4;
    const uint32_t expected[] = {0xf9400008, 0x7940a269, 0x8b091108, 0x91050108, 0xf9400114};
    // Pinned 13334 object_get_virtual_method's non-interface path loads
    // MethodInfo.slot at 0x50 and the vtable entries at Il2CppClass + 0x138.
    if (memcmp(lookup + displacement + 0xc0, expected, sizeof(expected))) return NO;
    uint16_t slot = 0;
    memcpy(&slot, (const uint8_t *)method + 0x50, sizeof(slot));
    if (slot != 12) return NO;
    struct { NativeTooltipFade start; const MethodInfo *method; } *entry = (void *)((uint8_t *)type + 0x138 + slot * 16);
    if (entry->method != game.object_get_virtual_method(controller, method) || !entry->start) return NO;
    Dl_info image;
    if (!dladdr((const void *)entry->start, &image) || !strstr(image.dli_fname ?: "", "UnityFramework")) return NO;
    mach_vm_address_t address = (mach_vm_address_t)entry;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t region;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    typedef kern_return_t (*RegionQuery)(vm_map_t, mach_vm_address_t *, mach_vm_size_t *, vm_region_flavor_t,
        vm_region_info_t, mach_msg_type_number_t *, mach_port_t *);
    RegionQuery query = (RegionQuery)dlsym(RTLD_DEFAULT, "mach_vm_region");
    if (!query) return NO;
    kern_return_t match = query(mach_task_self(), &address, &size, VM_REGION_BASIC_INFO_64,
        (vm_region_info_t)&region, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (match != KERN_SUCCESS || !(region.protection & VM_PROT_WRITE) ||
        (mach_vm_address_t)entry < address || (mach_vm_address_t)(entry + 1) > address + size) return NO;
    nativeFades[index].type = type;
    nativeFades[index].start = entry->start;
    entry->start = DeferTooltipFade;
    return YES;
}

static BOOL InstallItemCanvasCallback(void) {
    ClassInfo *canvas = FindClass("UnityEngine", "Canvas");
    const MethodInfo *add = Method(canvas, "add_preWillRenderCanvases", 1);
    const MethodInfo *placeholder = Method(FindClass("System.Threading", "Thread"), "MemoryBarrier", 0);
    if (!add || !placeholder || !(game.method_get_flags(placeholder, NULL) & 0x10)) return NO;
    ClassInfo *delegateType = unity.class_from_type(unity.method_get_param(add, 0));
    const MethodInfo *invoke = Method(delegateType, "Invoke", 0);
    const MethodInfo *init = Method(delegateType, ".ctor", 2);
    if (!invoke || !init) return NO;

    // The pinned arm64 IL2CPP delegate passes method_code and method to invoke_impl.
    // Verify that ABI before changing the dispatch slots of our own delegate.
    const uint32_t *instructions = NULL;
    memcpy(&instructions, invoke, sizeof(instructions));
    const uint32_t expected[] = {0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040};
    Dl_info image;
    if (!instructions || !dladdr(instructions, &image) || !strstr(image.dli_fname ?: "", "UnityFramework") ||
        memcmp(instructions, expected, sizeof(expected))) return NO;
    ClassInfo *base = FindClass("System", "Delegate");
    FieldInfo *methodPtr = base ? unity.class_get_field_from_name(base, "method_ptr") : NULL;
    FieldInfo *invokeImpl = base ? unity.class_get_field_from_name(base, "invoke_impl") : NULL;
    if (!methodPtr || !invokeImpl || game.field_get_offset(methodPtr) != 0x10 ||
        game.field_get_offset(invokeImpl) != 0x18) return NO;

    Object *delegate = unity.object_new(delegateType);
    if (!delegate) return NO;
    void *args[] = {NULL, &placeholder};
    BOOL constructed = NO;
    Call(init, delegate, args, &constructed);
    if (!constructed) return NO;
    void (*callback)(void *, const MethodInfo *) = BeforeItemCanvas;
    memcpy((uint8_t *)delegate + 0x10, &callback, sizeof(callback));
    memcpy((uint8_t *)delegate + 0x18, &callback, sizeof(callback));
    void *addArgs[] = {delegate};
    BOOL registered = NO;
    Call(add, NULL, addArgs, &registered);
    return registered;
}

static NSArray<NSNumber *> *CreateTooltipMasks(Object *controller) {
    ClassInfo *canvas = FindClass("UnityEngine", "Canvas");
    ClassInfo *groupType = FindClass("UnityEngine", "CanvasGroup");
    if (!groupType) return @[];
    Object *hider = Get(controller, "get_CanvasHiderComponent");
    NSMutableOrderedSet<NSValue *> *roots = [NSMutableOrderedSet orderedSet];
    [roots addObjectsFromArray:CardsIn(Field(hider, "_canvasReferences"), canvas) ?: @[]];
    [roots addObjectsFromArray:SettingsComponents(controller, canvas)];
    Object *positioning = Get(controller, "get_PositioningCanvasGroup");
    Object *locked = Get(controller, "get_LockModeCanvasGroup");
    Object *mobileScroll = Get(controller, "get_MobileSecondaryTooltipScrollRect");
    if (positioning) [roots addObject:[NSValue valueWithPointer:positioning]];
    if (locked) [roots addObject:[NSValue valueWithPointer:locked]];
    if (mobileScroll) [roots addObject:[NSValue valueWithPointer:mobileScroll]];
    for (NSValue *entry in SettingsComponents(controller, groupType)) {
        if (BoxedTrue(Get(entry.pointerValue, "get_ignoreParentGroups"))) [roots addObject:entry];
    }
    if (!roots.count) [roots addObject:[NSValue valueWithPointer:controller]];
    NSMutableSet<NSValue *> *objects = [NSMutableSet set];
    NSMutableArray<NSNumber *> *masks = [NSMutableArray array];
    for (NSValue *root in roots) {
        Object *gameObject = Get(root.pointerValue, "get_gameObject");
        if (!gameObject) continue;
        NSValue *identity = [NSValue valueWithPointer:gameObject];
        if ([objects containsObject:identity]) continue;
        [objects addObject:identity];
        const MethodInfo *add = Overload(unity.object_get_class(gameObject), "AddComponent", 1, 0, FindClass("System", "Type"));
        void *args[] = {unity.type_get_object(unity.class_get_type(groupType))};
        Object *mask = Call(add, gameObject, args, NULL);
        GCHandle handle = mask ? unity.gchandle_new(mask, false) : 0;
        if (handle) [masks addObject:@(handle)];
        else SettingsDestroy(mask);
    }
    return masks;
}

@implementation EncounterTooltip

- (instancetype)init {
    if ((self = [super init])) {
        _presentations = [NSMutableDictionary dictionary];
        _deferredFades = [NSMutableDictionary dictionary];
        _canvasGates = [NSMutableDictionary dictionary];
        _previews = [NSCache new];
        _previews.countLimit = 64;
        _descriptions = [NSCache new];
        _descriptions.countLimit = 64;
        _inFlight = [NSMutableSet set];
        _itemPreviews = [ItemPreviews new];
        _previewSettings = [PreviewSettings new];
    }
    return self;
}

- (TooltipCanvasGate *)gateForController:(Object *)controller {
    if (!self.hasCanvas || !controller) return nil;
    NSNumber *key = @((uintptr_t)controller);
    TooltipCanvasGate *gate = self.canvasGates[key];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (gate && (gate.masks.count || now < gate.retryMasksAt)) return gate;
    BOOL initial = gate == nil;
    if (initial) {
        gate = [TooltipCanvasGate new];
        gate.controller = unity.gchandle_new(controller, false);
        self.canvasGates[key] = gate;
    }
    float alpha = gate.alpha;
    BOOL dismissing = gate.dismissing;
    gate.masks = CreateTooltipMasks(controller);
    if (dismissing) {
        gate.dismissing = NO;
        gate.dismissing = YES;
    }
    gate.alpha = 1;
    [gate showWithAlpha:alpha];
    gate.retryMasksAt = now + .18;
    if (initial || gate.masks.count) {
        [self record:gate.masks.count ? @"tooltip-mask-primed" : @"tooltip-mask-prime-unavailable" query:nil preview:nil];
    }
    return gate;
}

- (void)record:(NSString *)action query:(NSDictionary *)query preview:(NSString *)preview {
    if (!self.samples) self.samples = [NSMutableArray array];
    if (self.samples.count >= 96) [self.samples removeObjectAtIndex:0];
    [self.samples addObject:@{@"action": action, @"query": query ?: @{}, @"preview": preview ?: @"",
        @"unixTime": @(NSDate.date.timeIntervalSince1970)}];
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *record = [NSJSONSerialization dataWithJSONObject:@{@"build": @BPP_BUILD_MARKER, @"samples": self.samples}
        options:NSJSONWritingPrettyPrinted error:nil];
    [record writeToURL:[caches URLByAppendingPathComponent:@"BPPEncounterTooltips.json"] atomically:YES];
}

- (void)startWorker {
    NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
    self.server = [[CatalogServer alloc] initWithDirectory:directory];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    self.worker = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.worker.navigationDelegate = self;
    NSURL *url = [NSURL URLWithString:@"encounter-core.html" relativeToURL:self.server.pageURL].absoluteURL;
    [self.worker loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    if (view == self.worker) self.loaded = YES;
}

- (void)resetWorker:(WKWebView *)view {
    if (view != self.worker) return;
    self.worker = nil;
    self.server = nil;
    self.loaded = NO;
    [self.inFlight removeAllObjects];
    self.warmQuery = nil;
    self.retryAt = NSProcessInfo.processInfo.systemUptime + 1;
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self record:@"worker-load-error" query:nil preview:error.localizedDescription];
    [self resetWorker:view];
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self record:@"worker-load-error" query:nil preview:error.localizedDescription];
    [self resetWorker:view];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self resetWorker:view];
}

- (void)request:(NSDictionary *)query warm:(BOOL)warm {
    if (!self.loaded || [self.inFlight containsObject:query] || [self.previews objectForKey:query] ||
        (warm && (self.warmQuery || self.inFlight.count)) || self.inFlight.count >= 4 ||
        NSProcessInfo.processInfo.systemUptime < self.retryAt) return;
    [self.inFlight addObject:query];
    if (warm) self.warmQuery = query;
    WKWebView *worker = self.worker;
    [worker callAsyncJavaScript:@"return await globalThis.encounterTooltipTemplates(query);"
        arguments:@{@"query": query} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id ids, NSError *error) {
            if (worker != self.worker) return;
            if (error) { [self resetWorker:worker]; return; }
            NSMutableDictionary *payload = [query mutableCopy];
            if ([ids isKindOfClass:NSArray.class] && [ids count] && [ids count] <= 96)
                payload[@"nativeDescriptions"] = NativeDescriptions(ids);
            [worker callAsyncJavaScript:@"return await globalThis.describeEncounterTooltip(payload);"
                arguments:@{@"payload": payload} inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id text, NSError *failure) {
                    if (worker != self.worker) return;
                    [self.inFlight removeObject:query];
                    if ([self.warmQuery isEqual:query]) self.warmQuery = nil;
                    if ([text isKindOfClass:NSString.class]) {
                        [self.previews setObject:text forKey:query];
                    } else if (failure) {
                        [self resetWorker:worker];
                    } else {
                        self.retryAt = NSProcessInfo.processInfo.systemUptime + .8;
                        [self record:@"data-unavailable" query:query preview:nil];
                    }
                }];
        }];
}

- (void)refreshContext:(ClassInfo *)data run:(Object *)run player:(Object *)player now:(NSTimeInterval)now {
    uintptr_t state = (uintptr_t)StaticProperty(data, "CurrentState");
    if (self.contextRun == (uintptr_t)run && self.contextState == state &&
        now - self.contextAt < .35) return;
    self.contextAt = now;
    self.contextRun = (uintptr_t)run;
    self.contextState = state;
    self.context = run && player ? @{
        @"day": BoxedInteger(Get(run, "get_Day")) ?: NSNull.null,
        @"hero": EnumName(Get(player, "get_Hero")) ?: NSNull.null,
        @"mode": TemplateID(Get(run, "get_GameModeId")) ?: NSNull.null,
        @"inventory": EncounterInventory(player) ?: NSNull.null,
        @"language": PreviewLanguage()
    } : nil;
}

- (NSDictionary *)queryFor:(NSString *)identifier nativeText:(NSString *)text level:(NSNumber *)level
                    player:(Object *)player includeInventory:(BOOL)includeInventory {
    return @{@"id": identifier ?: @"00000000-0000-0000-0000-000000000000",
        @"nativeText": level ? @"" : text ?: @"",
        @"day": self.context[@"day"] ?: NSNull.null,
        @"hero": level ? EnumName(Get(player, "get_Hero")) ?: NSNull.null : self.context[@"hero"] ?: NSNull.null,
        @"mode": self.context[@"mode"] ?: NSNull.null, @"level": level ?: NSNull.null,
        @"inventory": includeInventory ? self.context[@"inventory"] ?: NSNull.null : NSNull.null,
        @"language": self.context[@"language"] ?: @""};
}

- (void)prepareDetails:(ClassInfo *)data player:(Object *)player role:(NSString *)role {
    if (!self.loaded || !self.context || self.inFlight.count || self.warmQuery) return;
    NSNumber *level = PlayerLevel(player);
    if (level.intValue > 0) {
        NSDictionary *query = [self queryFor:nil nativeText:nil level:level player:player includeInventory:NO];
        if (![self.previews objectForKey:query]) { [self request:query warm:YES]; return; }
    }
    if (![role isEqual:@"choice"] && ![role isEqual:@"current"]) return;
    for (NSString *identifier in EventCandidates(data)) {
        NSArray *key = @[self.context[@"language"] ?: @"", identifier];
        NSString *description = [self.descriptions objectForKey:key];
        if (!description) {
            description = NativeDescription(data, identifier);
            if (description.length) [self.descriptions setObject:description forKey:key];
        }
        if (!description.length) continue;
        NSDictionary *query = [self queryFor:identifier nativeText:description level:nil player:player includeInventory:YES];
        if (![self.previews objectForKey:query]) { [self request:query warm:YES]; return; }
    }
}

- (void)restoreText:(TooltipPresentation *)state {
    if (!state.rendered) return;
    Object *controller = unity.gchandle_get_target(state.controller);
    Object *label = PassiveText(PassiveEffect(controller));
    BOOL ownsText = [ManagedString(Get(label, "get_text")) isEqual:state.rendered];
    if (state.level) {
        RestoreLevelRewardStrip(controller, state.stripIndex);
        if (ownsText) SetLevelVisibility(controller, state.passiveVisible, state.dividerVisible);
    }
    if (ownsText) WriteText(controller, state.original);
}

- (void)keepRenderedText:(TooltipPresentation *)state on:(Object *)controller {
    if (!state.rendered.length) return;
    Object *effect = PassiveEffect(controller);
    NSString *text = ManagedString(Get(PassiveText(effect), "get_text"));
    if ([text isEqual:state.rendered] || (text.length && ![text isEqual:state.original])) return;
    SetProperty(effect, "SetText", unity.string_new(state.rendered.UTF8String));
}

- (BOOL)keepClosingPresentation:(TooltipPresentation *)state controller:(Object *)controller {
    if (!state.ready) return NO;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!state.keepUntil) {
        if (state.subjectIdentity) {
            state.gate.dismissing = YES;
            state.gate.dismissalTouch = itemTouchNumber;
            state.gate.dismissedItem = state.subjectIdentity;
            state.gate.reportedDismissalReplay = NO;
            state.gate.suppressedRequest = 0;
        }
        float duration = .30f;
        const char *getters[] = {"get_SecondaryTooltipAnimationDuration", "get_LockAnimationTime"};
        for (size_t i = 0; i < sizeof(getters) / sizeof(getters[0]); i++) {
            Object *value = Get(controller, getters[i]);
            float seconds = value ? *(const float *)unity.object_unbox(value) : 0;
            if (isfinite(seconds)) duration = fmaxf(duration, seconds);
        }
        state.keepUntil = now + fminf(duration, .8f) + .04;
        if (state.revealAt && !state.usesMobilePosition) [state setEntranceDisplacement:0];
        state.revealAt = 0;
        NSDictionary *exitState = state.subjectIdentity ? @{
            @"touch": @(itemTouchNumber), @"item": state.subjectIdentity,
            @"locked": @(BoxedTrue(Get(controller, "get_IsLocked"))),
            @"hasCurrentCard": @(Get(controller, "get_CurrentCard") != NULL),
            @"hasCurrentTooltip": @(Get(controller, "get_CurrentTooltipData") != NULL),
            @"selection": state.itemIdentity
                ? (ItemSelectionState(state.selectionSource ? unity.gchandle_get_target(state.selectionSource) : NULL) ?: NSNull.null)
                : NSNull.null
        } : nil;
        [self record:@"tooltip-keeping-content-through-exit" query:exitState preview:nil];
    }
    // Once the game has hidden the tooltip, or the player starts another press,
    // the old preview must relinquish the shared panel before its next layout.
    if (state.subjectIdentity && (state.observedNativeDismissal || state.gate.dismissalTouch != itemTouchNumber)) return NO;
    if (now >= state.keepUntil) return NO;
    [self keepRenderedText:state on:controller];
    return YES;
}

- (BOOL)composePreview:(NSString *)preview on:(Object *)controller state:(TooltipPresentation *)state
                  text:(NSString *)original level:(BOOL)level {
    if (!preview.length || preview.length > 8192) return YES;
    NSString *formatted = [[preview stringByReplacingOccurrencesOfString:@"<line-height=1.4em>" withString:@"<line-height=1.2em>"]
        stringByReplacingOccurrencesOfString:@"<line-height=1.9em>" withString:@"<line-height=1.35em>"];
    NSString *combined = [NSString stringWithFormat:@"%@<size=85%%>%@</size>",
        level ? @"" : [original stringByAppendingString:@"\n"], formatted];
    if (level) {
        state.passiveVisible = BoxedTrue(Get(Field(controller, "passiveEffectParentVisibilityControl"), "IsVisible"));
        state.dividerVisible = BoxedTrue(Get(Field(controller, "dividerParent"), "get_activeSelf"));
        ClearLevelQuestRows(controller);
        state.stripIndex = PlaceLevelRewardStrip(controller);
        SetLevelVisibility(controller, YES, YES);
    }
    if (!WriteText(controller, combined)) {
        if (level) {
            SetLevelVisibility(controller, state.passiveVisible, state.dividerVisible);
            RestoreLevelRewardStrip(controller, state.stripIndex);
        }
        return NO;
    }
    state.level = level;
    state.original = original;
    state.rendered = ManagedString(Get(PassiveText(PassiveEffect(controller)), "get_text")) ?: combined;
    return YES;
}

- (void)presentController:(Object *)controller state:(TooltipPresentation *)state ready:(BOOL)ready {
    NSNumber *key = @((uintptr_t)controller);
    TooltipDeferredFade *deferred = self.deferredFades[key];
    if (!ready) {
        if (!state.waiting) {
            [self record:deferred ? @"tooltip-native-fade-deferred" :
                state.gate.masks.count ? @"tooltip-waiting-behind-primed-mask" : @"tooltip-mask-unavailable" query:nil preview:nil];
        }
        [state.gate showWithAlpha:0];
        state.waiting = YES;
        return;
    }
    state.ready = YES;
    BOOL concealed = state.gate.masks.count && state.gate.alpha == 0;
    BOOL startedNativeFade = NO;
    if (deferred) {
        [self.deferredFades removeObjectForKey:key];
        deferred.start(controller, deferred.method);
        startedNativeFade = YES;
    }
    if (state.subjectIdentity && state.gate.masks.count && FinishItemTooltipFadeIn(controller)) {
        [self record:@"tooltip-native-fade-completed-before-reveal"
            query:@{@"touch": @(itemTouchNumber), @"subject": state.subjectIdentity} preview:nil];
    }
    if (concealed && !state.sharesPrimaryItem) {
        Object *scroll = Get(controller, "get_MobileSecondaryTooltipScrollRect") ?:
            Field(controller, "_mobileSecondaryTooltipScrollRect");
        Object *rect = Get(scroll, "get_transform");
        BOOL mobileScrollActive = BoxedTrue(Get(Get(rect, "get_gameObject"), "get_activeInHierarchy"));
        if (!mobileScrollActive) {
            rect = Get(controller, "get_PositioningRectTransform") ?: Get(controller, "get_TooltipRectTransform");
        }
        if (rect) {
            BOOL moving = NO;
            for (TooltipPresentation *other in self.presentations.allValues) {
                if (other.revealAt && other.entranceRect && unity.gchandle_get_target(other.entranceRect) == rect) {
                    moving = YES;
                    break;
                }
            }
            if (!moving) {
                Object *bounds = Get(rect, "get_rect");
                float width = bounds ? ((const float *)unity.object_unbox(bounds))[2] : 0;
                state.entranceRect = unity.gchandle_new(rect, false);
                state.entranceDistance = isfinite(width) && width > 0 ? fminf(1200, fmaxf(280, width)) : 700;
                // MobileTooltipFadeAnimator.GetShowXPosition anchors this scroll rectangle at -width.
                state.usesMobilePosition = state.subjectIdentity && mobileScrollActive && isfinite(width) && width > 0;
                [state setEntranceDisplacement:state.entranceDistance];
            }
        }
        state.revealAt = NSProcessInfo.processInfo.systemUptime;
        if (!state.usesMobilePosition && !self.revealLink) {
            self.revealLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(stepReveals:)];
            [self.revealLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
        [self record:state.usesMobilePosition ? @"tooltip-fixed-right-entrance-after-layout" :
            state.entranceRect ? @"tooltip-right-entrance-after-layout" :
            startedNativeFade ? @"tooltip-native-entrance-after-layout" : @"tooltip-fade-after-layout"
            query:state.subjectIdentity ? @{@"touch": @(itemTouchNumber), @"subject": state.subjectIdentity} : nil preview:nil];
    } else {
        [state.gate showWithAlpha:1];
    }
    state.waiting = NO;
}

- (void)advanceReveal:(TooltipPresentation *)state {
    if (!state.revealAt) return;
    float elapsed = NSProcessInfo.processInfo.systemUptime - state.revealAt;
    float progress = fminf(1, elapsed / .26f);
    float remaining = 1 - progress;
    [state setEntranceDisplacement:state.entranceDistance * remaining * remaining * remaining];
    [state.gate showWithAlpha:fminf(1, progress * 4)];
    if (progress == 1) state.revealAt = 0;
}

- (void)stepReveals:(CADisplayLink *)link {
    BOOL active = NO;
    for (TooltipPresentation *state in self.presentations.allValues) {
        if (!state.usesMobilePosition) {
            [self advanceReveal:state];
            if (state.revealAt) active = YES;
        }
    }
    if (!active) {
        [link invalidate];
        self.revealLink = nil;
    }
}

- (BOOL)deferFade:(Object *)controller method:(const MethodInfo *)method start:(NativeTooltipFade)start {
    if (!self.hasCanvas || !controller || !start || UIApplication.sharedApplication.applicationState != UIApplicationStateActive)
        return NO;
    ClassInfo *data = FindClass("TheBazaar", "Data");
    NSString *role = EncounterRole();
    if (!role || [role isEqual:@"combat"] || BoxedTrue(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL))) return NO;
    Object *parent = StaticProperty(data, "TooltipParentComponent");
    Object *primaryController = Get(parent, "get_CardTooltipController");
    BOOL primary = primaryController == controller;
    if (!primary && Get(parent, "get_SecondaryCardTooltipController") != controller &&
        Get(parent, "get_AuxiliaryTooltipController") != controller) return NO;
    Object *tooltip = Get(controller, "get_CurrentTooltipData");
    Object *card = Get(controller, "get_CurrentCard") ?: Get(tooltip, "get_CardInstance");
    ClassInfo *hero = FindClass("TheBazaar.Tooltips", "HeroLevelTooltipData");
    ClassInfo *item = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    NSString *itemIdentity = TooltipItemIdentity(card, item);
    NSString *subjectIdentity = TooltipSubjectIdentity(card, tooltip, item, hero);
    BOOL level = tooltip && hero && unity.class_is_assignable_from(hero, unity.object_get_class(tooltip));
    BOOL eligible = level || IsEventCard(card);
    if (!eligible && itemIdentity) {
        Object *owner = Get(card, "get_Owner");
        Object *player = Get(StaticProperty(data, "Run"), "get_Player");
        Object *primaryCard = Get(primaryController, "get_CurrentCard") ?:
            Get(Get(primaryController, "get_CurrentTooltipData"), "get_CardInstance");
        eligible = (primary || [itemIdentity isEqual:TooltipItemIdentity(primaryCard, item)]) && (!owner || owner == player);
    }
    if (!eligible) return NO;
    NSNumber *key = @((uintptr_t)controller);
    TooltipPresentation *state = self.presentations[key];
    if ([self.canvasGates[key] rejectsItem:subjectIdentity]) return NO;
    if (state.ready && !state.keepUntil) {
        if (subjectIdentity && [state.subjectIdentity isEqual:subjectIdentity]) return YES;
        if (state.subject == (uintptr_t)tooltip || state.subject == (uintptr_t)card) return NO;
    }
    TooltipDeferredFade *pending = self.deferredFades[key];
    if (pending && pending.tooltip == (uintptr_t)tooltip) return YES;
    pending = [TooltipDeferredFade new];
    pending.controller = unity.gchandle_new(controller, false);
    if (!pending.controller) return NO;
    pending.tooltip = (uintptr_t)tooltip;
    pending.method = method;
    pending.start = start;
    self.deferredFades[key] = pending;
    return YES;
}

- (void)presentDetails:(Object *)parent player:(Object *)player combat:(BOOL)combat {
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    NSMutableSet<NSNumber *> *controllers = [NSMutableSet set];
    ClassInfo *heroType = FindClass("TheBazaar.Tooltips", "HeroLevelTooltipData");
    ClassInfo *hiddenTag = FindClass("BazaarGameShared.Domain.Core.Types", "EHiddenTag");
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    BOOL primaryVisible = BoxedTrue(Get(parent, "get_IsPrimaryTooltipVisible"));
    Object *primaryController = Get(parent, "get_CardTooltipController");
    Object *primaryTooltipData = Get(primaryController, "get_CurrentTooltipData");
    Object *primaryCard = Get(primaryController, "get_CurrentCard") ?:
        Get(primaryTooltipData, "get_CardInstance");
    NSString *primaryIdentity = TooltipItemIdentity(primaryCard, itemType);
    NSString *primarySubject = TooltipSubjectIdentity(primaryCard, primaryTooltipData, itemType, heroType);
    const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};
    for (size_t index = 0; parent && index < sizeof(getters) / sizeof(*getters); index++) {
        Object *controller = Get(parent, getters[index]);
        if (!controller) continue;
        NSNumber *key = @((uintptr_t)controller);
        [controllers addObject:key];
        TooltipCanvasGate *gate = [self gateForController:controller];
        TooltipDeferredFade *deferred = self.deferredFades[key];
        Object *nativeTooltip = Get(controller, "get_CurrentTooltipData");
        if (deferred && deferred.tooltip && (uintptr_t)nativeTooltip != deferred.tooltip) {
            [self.deferredFades removeObjectForKey:key];
            deferred = nil;
        }
        TooltipPresentation *state = self.presentations[key];
        Object *hider = Get(controller, "get_CanvasHiderComponent");
        Object *label = PassiveText(PassiveEffect(controller));
        BOOL labelActive = BoxedTrue(Get(label, "get_isActiveAndEnabled"));
        BOOL stripActive = BoxedTrue(Get(LevelRewardStrip(controller), "get_activeInHierarchy"));
        BOOL visible = index == 0 ? primaryVisible : hider ? BoxedTrue(Get(hider, "IsVisible")) : labelActive || stripActive;
        Object *nativeCard = Get(controller, "get_CurrentCard");
        if (!deferred && (!visible || (!nativeTooltip && !nativeCard))) {
            gate.suppressedRequest = 0;
            if ([self keepClosingPresentation:state controller:controller]) {
                [seen addObject:key];
                continue;
            }
            [gate showWithAlpha:0];
            if (state.subjectIdentity && state.keepUntil && (nativeTooltip || nativeCard)) {
                [self restoreText:state];
                state.rendered = nil;
                [seen addObject:key];
            }
            continue;
        }
        void *args[] = {controller};
        Object *tooltip = Call(Method(unity.object_get_class(parent), "GetCurrentTooltipDataFromCardTooltipController", 1),
            parent, args, NULL) ?: nativeTooltip;
        if (deferred && nativeTooltip) tooltip = nativeTooltip;
        Object *card = nativeCard ?: Get(tooltip, "get_CardInstance");
        uint32_t openingMark = TooltipOpeningMark(controller);
        NSString *itemIdentity = TooltipItemIdentity(card, itemType);
        NSString *subjectIdentity = TooltipSubjectIdentity(card, tooltip, itemType, heroType);
        uintptr_t request = (uintptr_t)(nativeTooltip ?: nativeCard ?: tooltip);
        BOOL hasNativeSubject = nativeCard != NULL ||
            (nativeTooltip != NULL && heroType && unity.class_is_assignable_from(heroType, unity.object_get_class(nativeTooltip)));
        if ((hasNativeSubject || deferred || !state.keepUntil || state.openingMark != openingMark) &&
            [gate rejectsReplay:subjectIdentity request:request openingMark:openingMark deferred:deferred != nil]) {
            gate.suppressedRequest = request;
            gate.suppressedOpeningMark = openingMark;
            [self.deferredFades removeObjectForKey:key];
            if (!gate.reportedDismissalReplay) {
                gate.reportedDismissalReplay = YES;
                [self record:@"tooltip-reopen-from-dismissal-touch"
                    query:@{@"touch": @(itemTouchNumber), @"subject": subjectIdentity ?: @""} preview:nil];
            }
            [gate showWithAlpha:0];
            continue;
        }
        BOOL sameSubject = subjectIdentity && [state.subjectIdentity isEqual:subjectIdentity];
        BOOL sameRequest = state.request == (uintptr_t)tooltip &&
            (state.subject == (uintptr_t)card || state.subject == (uintptr_t)tooltip);
        BOOL reopenedAfterDismissal = state.observedNativeDismissal && (nativeCard || (state.level && nativeTooltip)) && visible;
        BOOL previousOpen = state.keepUntil && !reopenedAfterDismissal && (sameSubject || sameRequest) && state.openingMark == openingMark && !deferred;
        if (previousOpen) {
            BOOL showsExit = [self keepClosingPresentation:state controller:controller];
            if (showsExit || state.subjectIdentity) [seen addObject:key];
            if (!showsExit) {
                [gate showWithAlpha:0];
                [self restoreText:state];
                state.rendered = nil;
            }
            continue;
        }
        if (state.ready && (sameRequest || sameSubject) && !state.keepUntil) {
            [seen addObject:key];
            if (sameSubject && state.request != (uintptr_t)tooltip) {
                state.request = (uintptr_t)tooltip;
                state.subject = (uintptr_t)((state.level || IsEventCard(card)) && tooltip ? tooltip : card);
                [self record:@"tooltip-refresh-kept-entrance" query:nil preview:nil];
            }
            state.openingMark = openingMark;
            if (subjectIdentity && state.gate.masks.count && FinishItemTooltipFadeIn(controller)) {
                [self record:@"tooltip-native-fade-completed-after-reveal" query:nil preview:nil];
            }
            [self keepRenderedText:state on:controller];
            if (state.usesMobilePosition && !state.revealAt) {
                Object *rect = unity.gchandle_get_target(state.entranceRect);
                Object *position = Get(rect, "get_anchoredPosition");
                if (!state.reportedPositionReset && position &&
                    fabsf(*(const float *)unity.object_unbox(position) - state.lastEntranceX) >= 2) {
                    state.reportedPositionReset = YES;
                    [self record:@"tooltip-native-position-reset-while-visible" query:nil preview:nil];
                }
                [state setEntranceDisplacement:0];
            } else {
                [self advanceReveal:state];
            }
            continue;
        }
        Object *levelPlayer = !combat && tooltip && heroType &&
            unity.class_is_assignable_from(heroType, unity.object_get_class(tooltip)) ? Field(tooltip, "_player") : NULL;
        NSNumber *level = levelPlayer ? PlayerLevel(levelPlayer) : nil;
        BOOL event = !combat && IsEventCard(card);
        BOOL item = itemIdentity != nil;
        BOOL package = item && ([TagNames(Get(card, "get_HiddenTags"), hiddenTag) containsObject:@"Package"] ||
            [TagNames(Get(Get(card, "get_Template"), "get_HiddenTags"), hiddenTag) containsObject:@"Package"]);
        BOOL itemInScope = item && (index == 0 || [itemIdentity isEqual:primaryIdentity]);
        BOOL itemWaiting = itemInScope && [self.itemPreviews waitingOnController:primaryController];
        if (!(level.intValue > 0 || event || package || itemInScope)) {
            if (combat || tooltip || card) {
                gate.dismissing = NO;
                gate.dismissedItem = nil;
                [gate showWithAlpha:1];
            }
            continue;
        }
        uintptr_t subject = (uintptr_t)((levelPlayer || event) && tooltip ? tooltip : card);
        if (!subject) continue;
        [seen addObject:key];
        if (!state || (!sameSubject && (state.subject != subject || state.request != (uintptr_t)tooltip)) ||
            (state.keepUntil && (deferred || reopenedAfterDismissal || state.openingMark != openingMark))) {
            gate.dismissing = NO;
            gate.dismissedItem = nil;
            [gate showWithAlpha:0];
            [self restoreText:state];
            state = [TooltipPresentation new];
            state.subject = subject;
            state.request = (uintptr_t)tooltip;
            state.openingMark = openingMark;
            state.subjectIdentity = subjectIdentity;
            state.itemIdentity = itemIdentity;
            if (itemIdentity && index == 0 && !combat) {
                Object *source = ItemCardController(FindClass("TheBazaar", "Data"), card);
                if (source) state.selectionSource = unity.gchandle_new(source, false);
            }
            state.sharesPrimaryItem = (itemInScope || (event && [subjectIdentity isEqual:primarySubject])) && index != 0;
            state.controller = unity.gchandle_new(controller, false);
            state.gate = gate;
            self.presentations[key] = state;
        }
        if (state.ready) continue;
        if (itemWaiting) {
            [self presentController:controller state:state ready:NO];
            continue;
        }
        if (!level && !event && !package) {
            [self presentController:controller state:state ready:YES];
            continue;
        }
        NSString *identifier = level ? nil : TemplateID(Get(card, "get_TemplateId"));
        NSString *native = level ? @"" : ManagedString(Get(label, "get_text"));
        if ((!level && (!identifier || !native.length || (!labelActive && !deferred))) ||
            (level && !stripActive && !deferred)) {
            [self presentController:controller state:state ready:NO];
            continue;
        }
        NSDictionary *query = [self queryFor:identifier nativeText:native level:level
            player:levelPlayer ?: player includeInventory:event];
        NSString *preview = [self.previews objectForKey:query];
        if (!preview) [self request:query warm:NO];
        BOOL ready = preview && [self composePreview:preview on:controller state:state text:native level:level != nil];
        if (ready && preview.length) [self record:@"ready-before-fade" query:nil preview:nil];
        [self presentController:controller state:state ready:ready];
    }
    for (NSNumber *key in self.presentations.allKeys) {
        if ([seen containsObject:key]) continue;
        TooltipPresentation *state = self.presentations[key];
        [self restoreText:state];
        [self.presentations removeObjectForKey:key];
    }
    for (NSNumber *key in self.deferredFades.allKeys) {
        if (![seen containsObject:key]) [self.deferredFades removeObjectForKey:key];
    }
    for (NSNumber *key in self.canvasGates.allKeys) {
        if (![controllers containsObject:key]) [self.canvasGates removeObjectForKey:key];
    }
}

- (Object *)cachedObjectInSlot:(GCHandle *)slot
                          type:(ClassInfo *)type
                   allowSearch:(BOOL)allowSearch
                       canScan:(BOOL)canScan {
    if (!slot) return NULL;
    Object *obj = *slot ? unity.gchandle_get_target(*slot) : NULL;
    if (obj && Get(obj, "get_gameObject")) return obj;
    if (*slot) {
        unity.gchandle_free(*slot);
        *slot = 0;
    }
    if (!type || !allowSearch || !canScan) return NULL;
    Object *found = FindSceneObject(type);
    if (found) *slot = unity.gchandle_new(found, false);
    return found;
}

- (BOOL)isChangingOrLoadingWithData:(ClassInfo *)data
                                now:(NSTimeInterval)now
                        allowSearch:(BOOL)allowSearch
                        activeScene:(NSString * __autoreleasing *)outScene
                             reason:(NSString * __autoreleasing *)outReason {
    BOOL canScan = allowSearch && now >= self.nextTransitionScan;
    BOOL scanned = NO;
    NSString *sceneName = nil;

    ClassInfo *loaderType = FindClass("", "SceneLoader") ?: FindClass("TheBazaar", "SceneLoader");
    if (loaderType && (game.class_is_inited(loaderType) || !Method(loaderType, ".cctor", 0))) {
        const MethodInfo *isTrans = Method(loaderType, "get_IsTransitioning", 0);
        if (isTrans && (game.method_get_flags(isTrans, NULL) & 0x10) &&
            BoxedTrue(Call(isTrans, NULL, NULL, NULL))) {
            if (outScene) *outScene = sceneName;
            if (outReason) *outReason = @"scene_trans";
            return YES;
        }
        const MethodInfo *activeSceneMethod = Method(loaderType, "get_ActiveScene", 0);
        if (activeSceneMethod && (game.method_get_flags(activeSceneMethod, NULL) & 0x10)) {
            sceneName = EnumName(Call(activeSceneMethod, NULL, NULL, NULL));
        }
        if (outScene) *outScene = sceneName;
        if ([sceneName isEqual:@"DefaultLoading"] || [sceneName isEqual:@"GameplayLoading"] ||
            [sceneName isEqual:@"InitializationScene"]) {
            if (outReason) *outReason = @"scene_loading_id";
            return YES;
        }
        if (!_sceneLoaderHandle) scanned = canScan;
        Object *loader = [self cachedObjectInSlot:&_sceneLoaderHandle type:loaderType
                                      allowSearch:allowSearch canScan:canScan];
        if (loader && BoxedTrue(Get(loader, "get_IsLoading"))) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"scene_loading";
            return YES;
        }
    } else if (outScene) {
        *outScene = nil;
    }

    Object *loading = StaticProperty(data, "LoadingScreenController");
    if (!loading) {
        ClassInfo *loadingType = FindClass("TheBazaar", "LoadingScreenController")
            ?: FindClass("", "LoadingScreenController");
        if (loadingType) {
            if (!_loadingScreenHandle) scanned = scanned || canScan;
            loading = [self cachedObjectInSlot:&_loadingScreenHandle type:loadingType
                                     allowSearch:allowSearch canScan:canScan];
        }
    }
    if (loading && BoxedTrue(Get(loading, "get_isActiveAndEnabled"))) {
        if (BoxedTrue(Get(loading, "get_IsFadingOut"))) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"loading_fading";
            return YES;
        }
        Object *fade = Get(loading, "get_FadeAlpha") ?: Field(loading, "FadeAlpha") ?: Field(loading, "_fadeAlpha");
        float alpha = 0.0f;
        // LoadingScreenController keeps FadeAlpha < 1.0f while covering the screen and fades it toward 1.0f as it exits.
        if (ReadFloatValue(fade, &alpha) && alpha < 1.0f) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"loading_alpha";
            return YES;
        }
    }

    Object *newDay = StaticProperty(data, "NewDayTransitionController");
    if (newDay && IsActiveInHierarchy(newDay) && BoxedTrue(Get(newDay, "get_IsActive"))) {
        if (scanned) self.nextTransitionScan = now + 0.5;
        if (outReason) *outReason = @"new_day";
        return YES;
    }

    ClassInfo *betweenType = FindClass("", "BetweenSceneController") ?: FindClass("TheBazaar", "BetweenSceneController");
    if (betweenType) {
        if (!_betweenSceneHandle) scanned = scanned || canScan;
        Object *between = [self cachedObjectInSlot:&_betweenSceneHandle type:betweenType
                                       allowSearch:allowSearch canScan:canScan];
        if (between && IsActiveInHierarchy(between) && CanvasGroupVisible(Field(between, "_baseGroup"), 0.01f)) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"between_scene";
            return YES;
        }
    }

    ClassInfo *searchType = FindClass("", "SearchOpponentTransition") ?: FindClass("TheBazaar", "SearchOpponentTransition");
    if (searchType) {
        if (game.class_is_inited(searchType) || !Method(searchType, ".cctor", 0)) {
            const MethodInfo *isInTrans = Method(searchType, "get_IsInTransition", 0);
            if (isInTrans && (game.method_get_flags(isInTrans, NULL) & 0x10) &&
                BoxedTrue(Call(isInTrans, NULL, NULL, NULL))) {
                if (scanned) self.nextTransitionScan = now + 0.5;
                if (outReason) *outReason = @"search_opp";
                return YES;
            }
        }
        if (!_searchTransitionHandle) scanned = scanned || canScan;
        Object *search = [self cachedObjectInSlot:&_searchTransitionHandle type:searchType
                                      allowSearch:allowSearch canScan:canScan];
        if (search && IsActiveInHierarchy(search) && CanvasGroupVisible(Field(search, "_canvasGroup"), 0.01f)) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"search_opp_alpha";
            return YES;
        }
    }

    ClassInfo *appLoadingType = FindClass("TheBazaar", "UIAppLoadingScreen") ?: FindClass("", "UIAppLoadingScreen");
    if (appLoadingType) {
        if (!_appLoadingHandle) scanned = scanned || canScan;
        Object *appLoading = [self cachedObjectInSlot:&_appLoadingHandle type:appLoadingType
                                          allowSearch:allowSearch canScan:canScan];
        if (appLoading && IsActiveInHierarchy(appLoading)) {
            if (scanned) self.nextTransitionScan = now + 0.5;
            if (outReason) *outReason = @"app_loading";
            return YES;
        }
    }

    if (scanned) self.nextTransitionScan = now + 0.5;
    if (outReason) *outReason = @"-";
    return NO;
}

- (void)readHudGatesWithData:(ClassInfo *)data
                         now:(NSTimeInterval)now
                 allowSearch:(BOOL)allowSearch
                    hasPopup:(BOOL *)outPopup
                  inspecting:(BOOL *)outInspecting
                    changing:(BOOL *)outChanging
                 activeScene:(NSString * __autoreleasing *)outScene
                   chgReason:(NSString * __autoreleasing *)outChgReason
                    endOfRun:(BOOL *)outEndOfRun {
    Object *popup = self.popupManager ? unity.gchandle_get_target(self.popupManager) : NULL;
    if ((!popup || !Get(popup, "get_gameObject")) && allowSearch && now >= self.nextPopupCheck) {
        self.nextPopupCheck = now + 0.5;
        if (self.popupManager) {
            unity.gchandle_free(self.popupManager);
            self.popupManager = 0;
        }
        ClassInfo *popupType = FindClass("TheBazaar", "PopupManager") ?: FindClass("", "PopupManager");
        ClassInfo *unityObj = FindClass("UnityEngine", "Object");
        ClassInfo *sysType = FindClass("System", "Type");
        Object *typeObj = (popupType && sysType) ? unity.type_get_object(unity.class_get_type(popupType)) : NULL;
        const MethodInfo *findFirst = (unityObj && sysType) ? Overload(unityObj, "FindFirstObjectByType", 1, 0, sysType) : NULL;
        Object *found = (findFirst && typeObj && (game.method_get_flags(findFirst, NULL) & 0x10))
            ? Call(findFirst, NULL, (void *[]){typeObj}, NULL) : NULL;
        if (found && (!popupType || !unity.class_is_assignable_from(popupType, unity.object_get_class(found)))) {
            found = NULL;
        }
        if (!found) {
            for (NSValue *entry in FindAllObjects(popupType)) {
                if (IsActiveInHierarchy(entry.pointerValue)) {
                    found = entry.pointerValue;
                    break;
                }
            }
        }
        if (found) {
            self.popupManager = unity.gchandle_new(found, false);
            popup = found;
        } else {
            popup = NULL;
        }
    }

    BOOL hasPopup = popup && Get(popup, "get_gameObject") &&
        (BoxedTrue(Get(popup, "get_IsAnyPopupOpen")) || BoxedTrue(Get(popup, "get_IsSettingsOpen")));
    Object *parent = StaticProperty(data, "TooltipParentComponent");
    Object *primaryCtrl = BoxedTrue(Get(parent, "get_IsPrimaryTooltipVisible"))
        ? Get(parent, "get_CardTooltipController") : NULL;
    BOOL inspecting = (primaryCtrl && Get(primaryCtrl, "get_CurrentCard") != NULL) || (self.itemPreviews.view != nil);
    NSString *activeScene = nil;
    NSString *chgReason = @"-";
    BOOL changing = [self isChangingOrLoadingWithData:data now:now allowSearch:allowSearch
                                          activeScene:&activeScene reason:&chgReason];
    BOOL endOfRun = IsEndOfRun();
    if (outPopup) *outPopup = hasPopup;
    if (outInspecting) *outInspecting = inspecting;
    if (outChanging) *outChanging = changing;
    if (outScene) *outScene = activeScene;
    if (outChgReason) *outChgReason = chgReason;
    if (outEndOfRun) *outEndOfRun = endOfRun;
}

- (void)updateShortcutHudWithData:(ClassInfo *)data now:(NSTimeInterval)now {
    BOOL playing = BoxedTrue(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL));
    Object *anchor = self.settingsAnchor ? unity.gchandle_get_target(self.settingsAnchor) : NULL;
    if (!playing && (!anchor || !IsActiveInHierarchy(anchor)) && now >= self.nextAnchorCheck) {
        self.nextAnchorCheck = now + 0.25;
        if (self.settingsAnchor) {
            unity.gchandle_free(self.settingsAnchor);
            self.settingsAnchor = 0;
        }
        BOOL inRun = NO;
        Object *found = FindSettingsButton(&inRun);
        if (found) {
            self.settingsAnchor = unity.gchandle_new(found, false);
            self.settingsInRun = inRun;
            anchor = found;
        } else {
            self.settingsInRun = NO;
            anchor = NULL;
        }
    }

    BOOL hasPopup = NO, inspecting = NO, changing = NO, endOfRun = NO;
    NSString *activeScene = nil;
    NSString *chgReason = @"-";
    [self readHudGatesWithData:data now:now allowSearch:YES
        hasPopup:&hasPopup inspecting:&inspecting changing:&changing
        activeScene:&activeScene chgReason:&chgReason endOfRun:&endOfRun];

    BOOL anchorAvailable = anchor && IsActiveInHierarchy(anchor);
    NSString *rectDiag = nil;
    CGRect gearRect = (anchorAvailable && !playing && !hasPopup && !inspecting && !changing && !endOfRun)
        ? NormalizedScreenRect(anchor, &rectDiag) : CGRectZero;
    BOOL visible = !CGRectIsEmpty(gearRect);
    BOOL inRun = visible && self.settingsInRun;

    BOOL clockInRun = NO, isReplay = NO;
    ReadRunAndReplayState(endOfRun, playing, &clockInRun, &isReplay);
    BOOL inGameScene = (!activeScene.length || [activeScene isEqual:@"GameScene"]);
    BOOL clockInRunReady = inGameScene && clockInRun && (playing || isReplay || (anchorAvailable && self.settingsInRun));
    BPPCombatStatusTick(YES, hasPopup, inspecting, changing, endOfRun,
        clockInRunReady, inGameScene && isReplay, inGameScene && playing, now);

    NSString *histKey = [NSString stringWithFormat:@"s=%@ v=%d r=%d a=%d p=%d pop=%d i=%d c=%d(%@) e=%d",
        activeScene ?: @"?", visible, inRun, anchorAvailable, playing, hasPopup, inspecting, changing, chgReason ?: @"-", endOfRun];
    if (![histKey isEqual:self.lastHudHistoryKey]) {
        self.lastHudHistoryKey = histKey;
        if (!self.hudHistory) self.hudHistory = [NSMutableArray array];
        [self.hudHistory addObject:histKey];
        if (self.hudHistory.count > 16) [self.hudHistory removeObjectAtIndex:0];
    }
    NSString *diag = [NSString stringWithFormat:@"%s\nscene=%@ vis=%d run=%d anchor=%d play=%d pop=%d insp=%d chg=%d(%@) eor=%d\nrect=%@\nhistory:\n%@\n",
        BPP_BUILD_MARKER, activeScene ?: @"?", visible, inRun, anchorAvailable, playing, hasPopup, inspecting, changing,
        chgReason ?: @"-", endOfRun, rectDiag ?: @"skipped",
        self.hudHistory.count ? [self.hudHistory componentsJoinedByString:@"\n"] : @"-"];
    if (![diag isEqual:self.lastHudDiag]) {
        self.lastHudDiag = diag;
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        [diag writeToURL:[caches URLByAppendingPathComponent:@"BPPShortcutHud.txt"]
            atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    BOOL rectChanged = fabs(gearRect.origin.x - self.lastGearRect.origin.x) > 0.002 ||
        fabs(gearRect.origin.y - self.lastGearRect.origin.y) > 0.002 ||
        fabs(gearRect.size.width - self.lastGearRect.size.width) > 0.002 ||
        fabs(gearRect.size.height - self.lastGearRect.size.height) > 0.002;
    if (!self.hudPosted || visible != self.lastHudVisible || inRun != self.lastHudInRun || rectChanged) {
        self.hudPosted = YES;
        self.lastHudVisible = visible;
        self.lastHudInRun = inRun;
        self.lastGearRect = gearRect;
        NSDictionary *info = @{
            @"visible": @(visible),
            @"inRun": @(inRun),
            @"gearRect": [NSValue valueWithCGRect:gearRect],
        };
        [NSNotificationCenter.defaultCenter postNotificationName:BPPShortcutHudChanged object:nil userInfo:info];
    }
}

- (void)refresh:(BOOL)background {
    if (self.presenting || UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !BindEncounterAPI()) return;
    self.presenting = YES;
    ClassInfo *data = FindClass("TheBazaar", "Data");
    NSString *role = EncounterRole();
    Object *parent = StaticProperty(data, "TooltipParentComponent");
    Object *run = StaticProperty(data, "Run");
    Object *player = Get(run, "get_Player");
    BOOL isInCombat = BoxedTrue(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL));
    BOOL combat = [role isEqual:@"combat"] || isInCombat;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (background) {
        [self.previewSettings update];
        [self updateShortcutHudWithData:data now:now];
        if (role && !combat && !self.worker && now >= self.retryAt) [self startWorker];
        if (role && !self.attemptedCanvas) {
            self.attemptedCanvas = YES;
            self.hasCanvas = InstallItemCanvasCallback();
            [self record:self.hasCanvas ? @"canvas-callback-ready" : @"canvas-callback-unavailable" query:nil preview:nil];
        }
        if (self.hasCanvas && parent) {
            const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};
            BOOL attempted = NO, installed = NO;
            for (size_t i = 0; i < sizeof(getters) / sizeof(getters[0]); i++) {
                Object *candidate = Get(parent, getters[i]);
                if (!candidate) continue;
                attempted = YES;
                if (InstallNativeTooltipFade(candidate)) installed = YES;
                [self gateForController:candidate];
            }
            if (attempted && !self.reportedNativeFadeHook) {
                self.reportedNativeFadeHook = YES;
                [self record:installed ? @"tooltip-native-fade-hook-ready" : @"tooltip-native-fade-hook-unavailable" query:nil preview:nil];
            }
        }
    } else {
        BOOL hasPopup = NO, inspecting = NO, changing = NO, endOfRun = NO;
        NSString *activeScene = nil;
        [self readHudGatesWithData:data now:now allowSearch:NO
            hasPopup:&hasPopup inspecting:&inspecting changing:&changing
            activeScene:&activeScene chgReason:nil endOfRun:&endOfRun];
        Object *anchor = self.settingsAnchor ? unity.gchandle_get_target(self.settingsAnchor) : NULL;
        BOOL anchorAvailable = anchor && IsActiveInHierarchy(anchor);
        BOOL clockInRun = NO, isReplay = NO;
        ReadRunAndReplayState(endOfRun, isInCombat, &clockInRun, &isReplay);
        BOOL inGameScene = (!activeScene.length || [activeScene isEqual:@"GameScene"]);
        BOOL clockInRunReady = inGameScene && clockInRun && (isInCombat || isReplay || (anchorAvailable && self.settingsInRun));
        BPPCombatStatusTick(NO, hasPopup, inspecting, changing, endOfRun,
            clockInRunReady, inGameScene && isReplay, inGameScene && isInCombat, now);
    }
    [self refreshContext:data run:run player:player now:now];
    Object *primary = Get(parent, "get_CardTooltipController");
    NSNumber *primaryKey = @((uintptr_t)primary);
    BOOL primaryVisible = BoxedTrue(Get(parent, "get_IsPrimaryTooltipVisible"));
    BOOL deferred = self.deferredFades[primaryKey] != nil;
    Object *primaryData = Get(primary, "get_CurrentTooltipData");
    Object *currentCard = Get(primary, "get_CurrentCard");
    Object *primaryCard = currentCard ?: Get(primaryData, "get_CardInstance");
    TooltipPresentation *primaryState = self.presentations[primaryKey];
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    ClassInfo *heroType = FindClass("TheBazaar.Tooltips", "HeroLevelTooltipData");
    NSString *primarySubject = TooltipSubjectIdentity(primaryCard, primaryData, itemType, heroType);
    BOOL sameSubject = primarySubject && [primaryState.subjectIdentity isEqual:primarySubject];
    BOOL primaryReopened = primaryState.observedNativeDismissal &&
        (currentCard || (primaryState.level && primaryData)) && primaryVisible;
    BOOL closePending = !deferred && (!primaryVisible || (!primaryData && !primaryCard));
    if (primaryState.keepUntil && !deferred && !primaryReopened &&
        primaryState.openingMark == TooltipOpeningMark(primary) &&
        (sameSubject || primaryState.subject == (uintptr_t)primaryCard || primaryState.request == (uintptr_t)primaryData)) {
        closePending = YES;
    }
    BOOL keepsItem = closePending && [self keepClosingPresentation:primaryState controller:primary];
    BOOL hasPrimarySubject = currentCard != NULL ||
        (primaryData != NULL && heroType && unity.class_is_assignable_from(heroType, unity.object_get_class(primaryData)));
    if (primaryVisible && (hasPrimarySubject || deferred || !primaryState.keepUntil || primaryState.openingMark != TooltipOpeningMark(primary)) &&
        [self.canvasGates[primaryKey] rejectsReplay:primarySubject
        request:(uintptr_t)(primaryData ?: currentCard) openingMark:TooltipOpeningMark(primary) deferred:deferred]) {
        closePending = YES;
        keepsItem = NO;
    }
    if (primaryState.subjectIdentity && primaryState.keepUntil && closePending && !currentCard && !deferred &&
        !primaryState.observedNativeDismissal && !combat && primaryState.openingMark == TooltipOpeningMark(primary) &&
        (!primaryData || primaryState.request == (uintptr_t)primaryData)) {
        Object *displayed = Get(parent, "get_IsPrimaryTooltipDisplayed");
        if (IsClass(displayed, "Boolean") && !BoxedTrue(displayed)) {
            primaryState.observedNativeDismissal = YES;
            keepsItem = NO;
            if (primaryState.itemIdentity) {
                Object *source = primaryState.selectionSource ? unity.gchandle_get_target(primaryState.selectionSource) : NULL;
                const MethodInfo *isDragging = source ? Method(unity.object_get_class(source), "get_IsAnyCardDragging", 0) : NULL;
                Object *dragging = Call(isDragging, NULL, NULL, NULL);
                NSNumber *selection = ItemSelectionState(source);
                BOOL cleared = NO;
                // In build 13334 Select writes 1. The native mobile dismissal resets it before Deselect.
                if (selection.intValue == 1 && [primaryState.itemIdentity isEqual:TooltipItemIdentity(Get(source, "get_CardData"), itemType)] &&
                    IsClass(dragging, "Boolean") && !BoxedTrue(dragging) &&
                    Get(source, "get_gameObject")) {
                    Object *screen = Call(Method(FindClass("UnityEngine.InputSystem", "Touchscreen"), "get_current", 0), NULL, NULL, NULL);
                    Object *pressed = Get(Get(Get(screen, "get_primaryTouch"), "get_press"), "get_isPressed");
                    NSNumber *touches = IsClass(pressed, "Boolean") ? @(BoxedTrue(pressed)) :
                        BoxedInteger(Call(Method(FindClass("UnityEngine", "Input"), "get_touchCount", 0), NULL, NULL, NULL));
                    // A new press can select this item again before its tooltip data arrives.
                    // Never retry a dismissal across a subsequent input gesture.
                    if (primaryState.gate.dismissalTouch == itemTouchNumber && touches && touches.integerValue == 0) {
                        Call(Method(unity.object_get_class(source), "ChangeStateAndDeselect", 0), source, NULL, &cleared);
                    }
                }
                [self record:@"tooltip-item-dismissed" query:@{@"selectionBefore": selection ?: NSNull.null,
                    @"deselected": @(cleared), @"selectionAfter": ItemSelectionState(source) ?: NSNull.null,
                    @"dragging": dragging ? @(BoxedTrue(dragging)) : NSNull.null} preview:nil];
            } else {
                [self record:@"tooltip-subject-dismissed" query:@{@"subject": primaryState.subjectIdentity} preview:nil];
            }
        }
    }
    if (keepsItem && !self.itemPreviews.keepingExitContent) [self.itemPreviews keepUpgradeValuesOnController:primary];
    self.itemPreviews.keepingExitContent = keepsItem && primaryState.itemIdentity != nil;
    if (closePending && !keepsItem) {
        [primaryState.gate showWithAlpha:0];
        primary = NULL;
        primaryCard = NULL;
    }
    if (!keepsItem && (background || self.itemController != (uintptr_t)primary || self.itemCard != (uintptr_t)primaryCard)) {
        self.itemController = (uintptr_t)primary;
        self.itemCard = (uintptr_t)primaryCard;
        [self.itemPreviews updateWithData:data role:combat ? nil : role run:run player:player controller:primary
            worker:self.loaded ? self.worker : nil];
    }
    if (!background || !self.hasCanvas) [self presentDetails:parent player:player combat:combat];
    if (background && !combat) [self prepareDetails:data player:player role:role];
    self.presenting = NO;
}

- (void)beforeCanvas { [self refresh:NO]; }
@end

void InstallEncounterTooltips(void) {
    if (encounterTooltip) return;
    encounterTooltip = [EncounterTooltip new];
    [NSTimer scheduledTimerWithTimeInterval:.10 repeats:YES block:^(NSTimer *timer) { [encounterTooltip refresh:YES]; }];
}
