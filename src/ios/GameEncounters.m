#import "GameEncounters.h"
#import "CatalogServer.h"
#import <UIKit/UIKit.h>
#import "UnityRuntime.h"
#include <dlfcn.h>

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
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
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

static Object *StaticCard(ClassInfo *data, NSString *idString) {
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

    ClassInfo *tooltipType = FindClass("TheBazaar.Tooltips", "CardTooltipData");
    const MethodInfo *init = Method(tooltipType, ".ctor", 3);
    ClassInfo *monsterType = init ? unity.class_from_type(unity.method_get_param(init, 2)) : NULL;
    if (!monsterType || game.class_is_valuetype(monsterType)) return nil;
    Object *tooltip = unity.object_new(tooltipType);
    if (!tooltip) return nil;
    void *args[] = {card, template, NULL};
    BOOL created = NO;
    Call(init, tooltip, args, &created);
    if (!created) return nil;
    Object *description = Get(tooltip, "GetCardDescription");
    NSString *native = ManagedString(Field(description, "Item1"));
    NSString *effects = ManagedString(Get(tooltip, "BuildCombinedEffectDescription"));
    if (!native.length) return effects;
    if (!effects.length || [native isEqual:effects]) return native;
    return [NSString stringWithFormat:@"%@\n%@", native, effects];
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
        Call(Method(FindClass("UnityEngine", "Canvas"), "ForceUpdateCanvases", 0), NULL, NULL, NULL);
        Call(Method(FindClass("TheBazaar.Utilities", "TempoUIUtility"), "ForceRebuildRecursive", 1), NULL, rectArgs, NULL);
        Call(Method(unity.object_get_class(controller), "KeepTooltipWithinBounds", 0), controller, NULL, NULL);
    }
    return success;
}

@interface EncounterTooltip : NSObject <WKNavigationDelegate>
@property(nonatomic) CatalogServer *server;
@property(nonatomic) WKWebView *worker;
@property(nonatomic) BOOL loaded;
@property(nonatomic) BOOL pending;
@property(nonatomic) NSTimeInterval retryAt;
@property(nonatomic) NSTimeInterval resolvedAt;
@property(nonatomic) NSDictionary *query;
@property(nonatomic) NSString *preview;
@property(nonatomic) GCHandle controller;
@property(nonatomic) NSString *original;
@property(nonatomic) NSString *rendered;
@property(nonatomic) NSString *composed;
@property(nonatomic) BOOL levelPreview;
@property(nonatomic) BOOL previousPassiveVisible;
@property(nonatomic) BOOL previousDividerVisible;
@property(nonatomic) NSInteger previousStripIndex;
@property(nonatomic) NSArray<NSDictionary *> *inventory;
@property(nonatomic) NSTimeInterval inventoryAt;
@property(nonatomic) uintptr_t inventoryPlayer;
@property(nonatomic) NSMutableArray<NSDictionary *> *samples;
@property(nonatomic) NSString *status;
@end

@implementation EncounterTooltip

- (void)record:(NSString *)action query:(NSDictionary *)query preview:(NSString *)preview {
    if (!self.samples) self.samples = [NSMutableArray array];
    if (self.samples.count >= 32) [self.samples removeObjectAtIndex:0];
    [self.samples addObject:@{@"action": action, @"query": query ?: @{}, @"preview": preview ?: @"",
        @"unixTime": @(NSDate.date.timeIntervalSince1970)}];
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *record = [NSJSONSerialization dataWithJSONObject:@{@"build": @BPP_BUILD_MARKER, @"samples": self.samples}
        options:NSJSONWritingPrettyPrinted error:nil];
    [record writeToURL:[caches URLByAppendingPathComponent:@"BPPEncounterTooltips.json"] atomically:YES];
}

- (void)observe:(NSString *)status {
    if ([self.status isEqual:status]) return;
    self.status = status;
    [self record:status query:nil preview:nil];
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
    self.pending = NO;
    self.retryAt = NSProcessInfo.processInfo.systemUptime + 2;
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

- (void)resolve:(NSDictionary *)query via:(WKWebView *)worker {
    if (worker != self.worker) return;
    [worker callAsyncJavaScript:@"return await globalThis.describeEncounterTooltip(payload);"
        arguments:@{@"payload": query} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id result, NSError *error) {
            if (worker != self.worker) return;
            self.pending = NO;
            NSTimeInterval finished = NSProcessInfo.processInfo.systemUptime;
            NSMutableDictionary *originalQuery = [query mutableCopy];
            [originalQuery removeObjectForKey:@"nativeDescriptions"];
            if (error || ![result isKindOfClass:NSString.class]) {
                self.retryAt = finished + 2;
                if ([self.query isEqual:originalQuery]) self.query = nil;
                if (error) [self resetWorker:worker];
                [self record:error ? @"core-error" : @"data-unavailable" query:originalQuery preview:error.localizedDescription];
                return;
            }
            self.query = originalQuery;
            self.preview = result;
            self.resolvedAt = finished;
        }];
}

- (void)request:(NSDictionary *)query at:(NSTimeInterval)now {
    if (self.pending || now < self.retryAt) return;
    if (!self.worker) [self startWorker];
    if (!self.loaded) return;
    self.pending = YES;
    WKWebView *worker = self.worker;
    [worker callAsyncJavaScript:@"return await globalThis.encounterTooltipTemplates(query);"
        arguments:@{@"query": query} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id ids, NSError *error) {
            if (worker != self.worker) return;
            NSMutableDictionary *payload = [query mutableCopy];
            if ([ids isKindOfClass:NSArray.class] && [ids count] > 0 && [ids count] <= 96)
                payload[@"nativeDescriptions"] = NativeDescriptions(ids);
            [self resolve:payload via:worker];
        }];
}

- (void)clear {
    if (!self.controller) return;
    Object *controller = unity.gchandle_get_target(self.controller);
    Object *label = PassiveText(PassiveEffect(controller));
    BOOL ownsText = [ManagedString(Get(label, "get_text")) isEqual:self.rendered];
    if (self.levelPreview) {
        RestoreLevelRewardStrip(controller, self.previousStripIndex);
        if (ownsText) SetLevelVisibility(controller, self.previousPassiveVisible, self.previousDividerVisible);
    }
    if (ownsText)
        WriteText(controller, self.original);
    unity.gchandle_free(self.controller);
    self.controller = 0;
    self.original = nil;
    self.rendered = nil;
    self.composed = nil;
    self.levelPreview = NO;
    [self record:@"clear" query:nil preview:nil];
}

- (void)update {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (!BindEncounterAPI()) {
        [self observe:@"unity-unavailable"];
        return;
    }
    NSString *role = EncounterRole();
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    ClassInfo *data = FindClass("TheBazaar", "Data");
    BOOL combat = [role isEqual:@"combat"] || BoxedTrue(Call(Method(data, "get_IsInCombat", 0), NULL, NULL, NULL));
    BOOL supportsEvents = !combat;
    if (role && supportsEvents && !self.worker && now >= self.retryAt) [self startWorker];
    if (!supportsEvents) self.inventoryAt = 0;
    Object *parent = StaticProperty(data, "TooltipParentComponent");
    Object *run = StaticProperty(data, "Run");
    Object *player = Get(run, "get_Player");
    Object *controller = NULL;
    Object *label = NULL;
    NSString *idString = nil;
    NSString *text = nil;
    NSNumber *level = nil;
    Object *shownPlayer = player;
    BOOL eventCard = NO;
    BOOL hasCard = NO;
    BOOL hasEvent = NO;
    ClassInfo *behaviour = FindClass("UnityEngine", "Behaviour");
    ClassInfo *tmpText = FindClass("TMPro", "TMP_Text");
    ClassInfo *heroTooltip = FindClass("TheBazaar.Tooltips", "HeroLevelTooltipData");
    ClassInfo *hiddenTag = FindClass("BazaarGameShared.Domain.Core.Types", "EHiddenTag");
    ClassInfo *controllerType = FindClass("TheBazaar.UI.Tooltips", "CardTooltipController");
    const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};
    for (size_t index = 0; parent && index < sizeof(getters) / sizeof(*getters); index++) {
        Object *candidate = Get(parent, getters[index]);
        if (!candidate || !controllerType || !unity.class_is_assignable_from(controllerType, unity.object_get_class(candidate)))
            continue;
        Object *textLabel = PassiveText(PassiveEffect(candidate));
        if (!textLabel || !tmpText || !unity.class_is_assignable_from(tmpText, unity.object_get_class(textLabel))) continue;
        void *controllerArgs[] = {candidate};
        Object *tooltip = Call(Method(unity.object_get_class(parent), "GetCurrentTooltipDataFromCardTooltipController", 1),
            parent, controllerArgs, NULL) ?: Get(candidate, "get_CurrentTooltipData");
        Object *levelPlayer = tooltip && heroTooltip && unity.class_is_assignable_from(heroTooltip, unity.object_get_class(tooltip))
            ? Field(tooltip, "_player") : NULL;
        NSNumber *candidateLevel = !combat && levelPlayer &&
            BoxedTrue(Get(LevelRewardStrip(candidate), "get_activeInHierarchy")) &&
            (index != 0 || BoxedTrue(Get(parent, "get_IsPrimaryTooltipVisible"))) ? PlayerLevel(levelPlayer) : nil;
        NSString *visible = ManagedString(Call(Method(tmpText, "get_text", 0), textLabel, NULL, NULL));
        NSString *templateID = @"00000000-0000-0000-0000-000000000000";
        BOOL isEvent = NO;
        if (candidateLevel.intValue <= 0) {
            candidateLevel = nil;
            Object *active = Call(Method(behaviour, "get_isActiveAndEnabled", 0), textLabel, NULL, NULL);
            if (!BoxedTrue(active) || !visible.length) continue;
            Object *card = Get(candidate, "get_CurrentCard") ?: Get(tooltip, "get_CardInstance");
            if (!card) continue;
            hasCard = YES;
            const char *className = game.class_get_name(unity.object_get_class(card)) ?: "";
            NSString *kind = EnumName(Get(card, "get_Type"));
            isEvent = !strcmp(className, "EventEncounterCard") || !strcmp(className, "EncounterStepCard") ||
                [kind isEqual:@"EventEncounter"] || [kind isEqual:@"EncounterStep"];
            BOOL isPackage = !isEvent && ([kind isEqual:@"Item"] || !strcmp(className, "ItemCard")) &&
                ([TagNames(Get(card, "get_HiddenTags"), hiddenTag) containsObject:@"Package"] ||
                 [TagNames(Get(Get(card, "get_Template"), "get_HiddenTags"), hiddenTag) containsObject:@"Package"]);
            if (!(isEvent ? supportsEvents : isPackage)) continue;
            templateID = TemplateID(Get(card, "get_TemplateId"));
            if (!templateID) continue;
        }
        hasEvent = YES;
        controller = candidate;
        label = textLabel;
        text = visible ?: @"";
        idString = templateID;
        level = candidateLevel;
        if (level) shownPlayer = levelPlayer;
        eventCard = isEvent;
        break;
    }
    if (!label) {
        [self clear];
        [self observe:!parent ? @"tooltip-parent-unavailable" : !hasCard ? @"no-active-card" : !hasEvent ? @"other-card" : @"event-text-unavailable"];
        return;
    }
    [self observe:@"event-tooltip-found"];
    BOOL hasPreview = self.controller && unity.gchandle_get_target(self.controller) == controller && [text isEqual:self.rendered];
    NSString *nativeText = hasPreview ? self.original : text;

    NSNumber *day = BoxedInteger(Get(run, "get_Day"));
    if (eventCard && (self.inventoryPlayer != (uintptr_t)player || now - self.inventoryAt >= .6)) {
        self.inventory = EncounterInventory(player);
        self.inventoryAt = now;
        self.inventoryPlayer = (uintptr_t)player;
    }
    NSDictionary *query = @{@"id": idString, @"nativeText": nativeText,
        @"day": day.intValue > 0 ? day : NSNull.null,
        @"hero": EnumName(Get(shownPlayer, "get_Hero")) ?: NSNull.null,
        @"mode": TemplateID(Get(run, "get_GameModeId")) ?: NSNull.null,
        @"level": level ?: NSNull.null,
        @"inventory": eventCard ? self.inventory ?: NSNull.null : NSNull.null};

    BOOL resolved = [self.query isEqual:query];
    if (!resolved || now - self.resolvedAt >= 5) [self request:query at:now];
    NSString *preview = [[self.preview stringByReplacingOccurrencesOfString:@"<line-height=1.4em>" withString:@"<line-height=1.2em>"]
        stringByReplacingOccurrencesOfString:@"<line-height=1.9em>" withString:@"<line-height=1.35em>"];
    NSString *combined = resolved && preview.length && preview.length <= 8192 ?
        [NSString stringWithFormat:@"%@<size=85%%>%@</size>", level ? @"" : [nativeText stringByAppendingString:@"\n"], preview] : nil;
    if (hasPreview && [combined isEqual:self.composed]) return;
    [self clear];
    if (!combined) return;
    if (level) {
        self.previousPassiveVisible = BoxedTrue(Get(Field(controller, "passiveEffectParentVisibilityControl"), "IsVisible"));
        self.previousDividerVisible = BoxedTrue(Get(Field(controller, "dividerParent"), "get_activeSelf"));
        ClearLevelQuestRows(controller);
        self.previousStripIndex = PlaceLevelRewardStrip(controller);
        SetLevelVisibility(controller, YES, YES);
    }
    if (!WriteText(controller, combined)) {
        if (level) {
            SetLevelVisibility(controller, self.previousPassiveVisible, self.previousDividerVisible);
            RestoreLevelRewardStrip(controller, self.previousStripIndex);
        }
        return;
    }

    self.controller = unity.gchandle_new(controller, false);
    self.original = nativeText;
    self.composed = combined;
    self.levelPreview = level != nil;
    self.rendered = ManagedString(Get(label, "get_text")) ?: combined;
    [self record:@"append" query:query preview:self.preview];
}
@end

void InstallEncounterTooltips(void) {
    EncounterTooltip *tooltip = [EncounterTooltip new];
    [NSTimer scheduledTimerWithTimeInterval:.18 repeats:YES block:^(NSTimer *timer) { [tooltip update]; }];
}
