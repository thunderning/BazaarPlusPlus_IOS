#import "TooltipDock.h"
#include "TooltipPresentationRules.h"
#import "TooltipExtras.h"
#import "QoL.h"
#import "HapticsObserver.h"
#import "DiagnosticExport.h"
#import "RankDisplay.h"
#import "RunSkillImpact.h"
#import "RunSkillStore.h"
#import "GameEncounters.h"
#import "HistoryArchive.h"
#import "NativeReplay.h"
#import "NativeReplayGate.h"
#import "VersionCheck.h"
#import "HistoryValues.h"
#import "CombatStatus.h"
#import "CoreWebHost.h"
#import "GameFrameCoordinator.h"
#import "ItemPreviewView.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/CADisplayLink.h>
#import "UnityRuntime.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <math.h>

NSNotificationName const BPPItemTooltipVisibilityChanged = @"BPPItemTooltipVisibilityChanged";

static NSUInteger itemTouchNumber;
void ItemTooltipTouchBegan(void) {
    itemTouchNumber++;
}

static inline Object *StaticProperty(ClassInfo *klass, const char *name) {
    return UnityStaticProperty(klass, name);
}

static inline BOOL IsClass(Object *object, const char *name) {
    return UnityIsClass(object, name);
}

static inline NSString *ManagedString(Object *object) {
    return UnityManagedString(object);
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

static inline NSNumber *BoxedInteger(Object *object) {
    return UnityBoxedUInt(object);
}

static inline NSString *EnumName(Object *value) {
    return UnityEnumName(value);
}

static inline Object *Field(Object *object, const char *name) {
    return UnityFieldObject(object, name);
}

static inline BOOL BoxedTrue(Object *value) {
    return UnityUnboxBool(value);
}

static inline NSArray<NSValue *> *CardsIn(Object *list, ClassInfo *elementType) {
    return UnityObjectsInList(list, elementType);
}

static Object *EnumArray(Object *collection, ClassInfo *enumType) {
    if (!collection || !enumType) return NULL;
    NSNumber *size = BoxedInteger(Get(collection, "get_Count"));
    if (!size || size.unsignedIntValue > 256) return NULL;
    NSUInteger count = size.unsignedIntValue;
    Object *array = unity.array_new(enumType, count);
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
    int32_t stride = unity.class_value_size(enumType, &alignment);
    if (stride < 1 || stride > 8) return NULL;
    uint8_t *start = (uint8_t *)array + unity.array_object_header_size();
    return unity.value_box(enumType, start + (size_t)index * stride);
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

static inline Object *NamedEnum(ClassInfo *type, const char *name) {
    return UnityNamedEnum(type, name);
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
    ClassInfo *app = FindClassIn2("TheBazaar", "", "AppState");
    return EncounterRoleForAppState(StaticProperty(app, "CurrentState"));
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

NSString *ReadHistoryGameModeID(Object *run) {
    return TemplateID(Get(run, "get_GameModeId"));
}

static NSDictionary *HistorySocketEffects(Object *player);

static NSDictionary *HistoryAttributes(Object *dictionary, ClassInfo *type) {
    Object *keys = EnumArray(Get(dictionary, "get_Keys"), type);
    if (!keys) return nil;
    NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
    for (uint32_t i = 0; i < unity.array_length(keys); i++) {
        Object *key = ArrayEnumAt(keys, type, i);
        NSString *name = EnumName(key);
        Object *boxed = EnumDictionaryValue(dictionary, key);
        NSNumber *value = IsClass(boxed, "UInt32") ? UnityBoxedUInt(boxed) : UnityBoxedInt(boxed);
        if (name.length && value) attributes[name] = value;
    }
    return [attributes copy];
}

NSDictionary *ReadHistoryPlayerAttributes(Object *player) {
    return HistoryAttributes(Get(player, "get_Attributes"),
        FindClass("BazaarGameShared.Domain.Core.Types", "EPlayerAttributeType"));
}

NSDictionary *ReadHistoryLoadout(Object *player) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"board", @"skills"]) {
        BOOL skill = [key isEqual:@"skills"];
        Object *list = skill ? Get(player, "get_Skills") : Get(Get(player, "get_Hand"), "GetItems");
        ClassInfo *type = FindClass("BazaarGameClient.Domain.Models.Cards", skill ? "SkillCard" : "ItemCard");
        NSArray *entries = CardsIn(list, type);
        if (!entries) continue;
        NSDictionary *effects = !skill && entries.count ? HistorySocketEffects(player) : nil;
        NSMutableArray *cards = [NSMutableArray array];
        for (NSValue *entry in entries) {
            Object *card = entry.pointerValue;
            Object *owner = Get(card, "get_Owner");
            if (owner && owner != player) break;
            if (!skill && (!owner || ![EnumName(Get(card, "get_Section")) isEqual:@"Hand"])) break;
            NSDictionary *row;
            if (skill) {
                NSString *identifier = TemplateID(Get(card, "get_TemplateId"));
                if (!identifier) break;
                NSString *tier = EnumName(Get(card, "get_Tier"));
                row = tier ? @{@"id": identifier, @"tier": tier} : @{@"id": identifier};
            } else {
                row = TenWinCard(card, cards.count);
            }
            if (!row) break;
            NSMutableDictionary *snapshot = [row mutableCopy];
            if (effects.count) snapshot[@"socketEffects"] = BPPHistorySocketFlags(effects, row[@"slot"], row[@"size"]);
            snapshot[@"instanceId"] = BPPHistoryInstance(Get(card, "get_InstanceId"));
            snapshot[@"type"] = EnumName(Get(card, "get_Type"));
            snapshot[@"state"] = EnumName(Get(card, "get_State"));
            snapshot[@"section"] = EnumName(Get(card, "get_Section"));
            Object *tags = Get(card, "get_Tags"), *hidden = Get(card, "get_HiddenTags");
            if (tags) snapshot[@"tags"] = TagNames(tags,
                FindClass("BazaarGameShared.Domain.Core.Types", "ECardTag"));
            if (hidden) snapshot[@"hiddenTags"] = TagNames(hidden,
                FindClass("BazaarGameShared.Domain.Core.Types", "EHiddenTag"));
            snapshot[@"attributes"] = HistoryAttributes(Get(card, "get_Attributes"),
                FindClass("BazaarGameShared.Domain.Core.Types", "ECardAttributeType"));
            [cards addObject:[snapshot copy]];
        }
        if (cards.count == entries.count) result[key] = [cards copy];
    }
    return [result copy];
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
    if (!lookup || !(unity.method_get_flags(lookup, NULL) & 0x10)) return nil;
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
    if (NativeReplayPlaybackActive() || !BindUnity()) return empty;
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
    Object *manager = getStatic && (unity.method_get_flags(getStatic, NULL) & 0x10)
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
    UnitySetProperty(target, name, value);
}

static BOOL SeedStartingAttributes(Object *attributes, Object *template, Object *tier) {
    if (!attributes || !template || !tier) return NO;
    ClassInfo *hasTier = FindClass("BazaarGameShared.Domain.Cards.Interfaces", "IHasTierData");
    if (!hasTier || !unity.class_is_assignable_from(hasTier, unity.object_get_class(template))) return NO;
    const MethodInfo *getTiers = Method(hasTier, "get_Tiers", 0);
    Object *tiers = getTiers ? Call(unity.object_get_virtual_method(template, getTiers), template, NULL, NULL) : NULL;
    NSString *startingTier = EnumName(tier);
    if (!tiers || !startingTier) return NO;
    ClassInfo *attribute = FindClass("BazaarGameShared.Domain.Core.Types", "ECardAttributeType");
    const MethodInfo *assign = Overload(unity.object_get_class(attributes), "set_Item", 2, 0, attribute);
    if (!assign) return NO;
    ClassInfo *valueClass = unity.class_from_type(unity.method_get_param(assign, 1));
    if (!valueClass || !unity.class_is_valuetype(valueClass)) return NO;

    BOOL complete = YES;
    for (NSString *name in @[@"Bronze", @"Silver", @"Gold", @"Diamond", @"Legendary"]) {
        Object *tierKey = NamedEnum(unity.object_get_class(tier), name.UTF8String);
        Object *base = Get(EnumDictionaryValue(tiers, tierKey), "get_Attributes");
        Object *keys = EnumArray(Get(base, "get_Keys"), attribute);
        if (!tierKey || (base && !keys)) complete = NO;
        uint32_t count = keys ? unity.array_length(keys) : 0;
        for (uint32_t i = 0; i < count; i++) {
            Object *key = ArrayEnumAt(keys, attribute, i);
            Object *value = EnumDictionaryValue(base, key);
            if (!value || unity.object_get_class(value) != valueClass) {
                complete = NO;
                continue;
            }
            void *args[] = {unity.object_unbox(key), unity.object_unbox(value)};
            BOOL written = NO;
            Call(assign, attributes, args, &written);
            if (!written) complete = NO;
        }
        if ([name isEqual:startingTier]) return complete;
    }
    return NO;
}

static ClassInfo *ParameterClass(const MethodInfo *method, unsigned index) {
    const Type *type = method ? unity.method_get_param(method, index) : NULL;
    return type ? unity.class_from_type(type) : NULL;
}

static BOOL AcceptsObject(const MethodInfo *method, unsigned index, Object *object) {
    ClassInfo *type = ParameterClass(method, index);
    return type && !unity.class_is_valuetype(type) && UnityIsKind(object, type);
}

static Object *NewCardTooltip(Object *card, Object *template) {
    ClassInfo *type = FindClass("TheBazaar.Tooltips", "CardTooltipData");
    const MethodInfo *init = Method(type, ".ctor", 3);
    ClassInfo *monsterType = ParameterClass(init, 2);
    if (!monsterType || unity.class_is_valuetype(monsterType) ||
        !AcceptsObject(init, 0, card) || !AcceptsObject(init, 1, template)) return NULL;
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

static Object *CreateTemplateCard(NSString *idString, Object *kind) {
    ClassInfo *dto = FindClass("TheBazaar", "DTOUtils");
    const MethodInfo *create = Overload(dto, "CreateCard", 2, 0, FindClass("System", "String"));
    if (!create || !(unity.method_get_flags(create, NULL) & 0x10) ||
        ParameterClass(create, 1) != unity.object_get_class(kind))
        return NULL;
    void *createArgs[] = {unity.string_new(idString.UTF8String), unity.object_unbox(kind)};
    return createArgs[0] ? Call(create, NULL, createArgs, NULL) : NULL;
}

static NSString *NativeDescription(ClassInfo *data, NSString *idString) {
    Object *template = StaticCard(data, idString);
    Object *kind = Get(template, "get_Type");
    Object *tier = Get(template, "get_StartingTier");
    if (!kind || !tier) return nil;
    Object *card = CreateTemplateCard(idString, kind);
    if (!card) return nil;
    SetProperty(card, "set_Template", template);
    SetProperty(card, "set_Tier", unity.object_unbox(tier));
    Object *size = Get(template, "get_Size");
    if (size) SetProperty(card, "set_Size", unity.object_unbox(size));
    SetProperty(card, "set_Tags", Get(template, "get_Tags"));

    const MethodInfo *attributes = Method(unity.object_get_class(card), "get_Attributes", 0);
    Object *dictionary = Call(attributes, card, NULL, NULL);
    if (!dictionary && attributes) {
        const Type *returnType = unity.method_get_return_type(attributes);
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
    if (!BindUnity()) return @{};
    ClassInfo *data = FindClass("TheBazaar", "Data");
    NSMutableDictionary *descriptions = [NSMutableDictionary dictionary];
    for (id entry in ids) {
        if (![entry isKindOfClass:NSString.class]) continue;
        NSString *text = NativeDescription(data, entry);
        if (text.length) descriptions[entry] = text;
    }
    return descriptions;
}

static Object *SelectPassiveEffect(Object *controller, NSString *__strong *selection) {
    if (!controller) return NULL;
    ClassInfo *controllerType = FindClass("TheBazaar.UI.Tooltips", "CardTooltipController");
    if (!UnityIsKind(controller, controllerType)) return NULL;
    if (BoxedTrue(Get(controller, "get_IsLegendTrayOnlyMode"))) return NULL;
    Object *card = Get(controller, "get_CurrentCard") ?: Get(Get(controller, "get_CurrentTooltipData"), "get_CardInstance");
    if ([EnumName(Get(card, "get_Type")) isEqual:@"SocketEffect"]) return NULL;
    Object *legacy = Field(controller, "passiveEffectText");
    if (legacy) {
        if (selection) *selection = @"legacy";
        return legacy;
    }
    Object *array = Field(controller, "passiveEffectObjects");
    if (!array || unity.class_get_rank(unity.object_get_class(array)) != 1) return NULL;
    Object *const *slots = (void *)((uint8_t *)array + unity.array_object_header_size());
    uint32_t count = unity.array_length(array), chosen = count;
    for (uint32_t i = count; i; --i) {
        Object *slot = slots[i - 1];
        if (!slot) continue;
        if (chosen == count) chosen = i - 1; // Empty block for level rewards.
        if (ManagedString(Get(Field(slot, "textObject"), "get_text")).length) {
            chosen = i - 1;
            break;
        }
    }
    if (chosen == count) return NULL;
    if (selection) *selection = [NSString stringWithFormat:@"passiveEffectObjects[%u/%u]", chosen, count];
    return slots[chosen];
}

static Object *PassiveEffect(Object *controller) {
    return SelectPassiveEffect(controller, NULL);
}

static Object *PassiveText(Object *effect) {
    return Field(effect, "textObject");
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
        if (!type || unity.class_is_valuetype(type)) return;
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

static BOOL WriteText(Object *controller, Object *effect, NSString *text) {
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

// The primary tooltip is recycled. Only undo text that is still ours.
static void PresentSkill(GameFrameSnapshot *frame, Object *controller, Object *card) {
    static GCHandle previous, slot;
    static NSString *original, *rendered;
    static BOOL passive, divider;
    static bool visible;
    NSString *line = nil;
    BOOL live = frame.inGameScene && !frame.endOfRun && (frame.clockInRun || frame.role);
    if (card && frame.player && [EnumName(Get(card, "get_Type")) isEqual:@"Skill"] &&
        BPPSkillVisible(BPPRunSkillPreference(NSUserDefaults.standardUserDefaults), live,
            frame.isReplay || NativeReplayPlaybackActive(), Get(card, "get_Owner") == frame.player)) {
        NSString *identifier = BPPHistoryInstance(Get(card, "get_InstanceId"));
        if (BPPRunSkillLine(identifier).length) {
            ClassInfo *skill = FindClass("BazaarGameClient.Domain.Models.Cards", "SkillCard");
            for (NSValue *entry in CardsIn(Get(frame.player, "get_Skills"), skill)) {
                if (entry.pointerValue == card) {
                    line = BPPRunSkillLine(identifier);
                    break;
                }
            }
        }
    }
    Object *effect = line.length ? SelectPassiveEffect(controller, NULL) : NULL;
    if (previous) {
        Object *old = unity.gchandle_get_target(previous);
        Object *label = unity.gchandle_get_target(slot);
        if (old && label && [ManagedString(Get(PassiveText(label), "get_text")) isEqual:rendered]) {
            if (old == controller && label == effect && [rendered isEqual:BPPSkillText(original,line)]) return;
            WriteText(old,label,original);
            SetLevelVisibility(old,passive,divider);
            SetProperty(label,"SetVisible",&visible);
        }
        unity.gchandle_free(previous);
        unity.gchandle_free(slot);
        previous = slot = 0;
        rendered = original = nil;
    }
    if (!effect) return;
    original = ManagedString(Get(PassiveText(effect), "get_text")) ?: @"";
    rendered = BPPSkillText(original,line);
    if ([original isEqual:rendered]) return;
    passive = BoxedTrue(Get(Field(controller, "passiveEffectParentVisibilityControl"), "IsVisible"));
    divider = BoxedTrue(Get(Field(controller, "dividerParent"), "get_activeSelf"));
    visible = BoxedTrue(Get(PassiveText(effect), "get_isActiveAndEnabled"));
    bool show = true;
    SetLevelVisibility(controller, YES, YES);
    SetProperty(effect,"SetVisible",&show);
    if (WriteText(controller,effect,rendered)) {
        previous = unity.gchandle_new(controller,false);
        slot = unity.gchandle_new(effect,false);
    } else {
        SetLevelVisibility(controller,passive,divider);
        SetProperty(effect,"SetVisible",&visible);
    }
}

// Overlay rows are pooled. Retain only edited labels and compare their live text
// before restoring, including when a row leaves the active list.
static BOOL UpdateSkillLabel(NSMutableDictionary *edits, NSValue *key, Object *label,
                             int32_t version, NSString *instance, NSString *line) {
    NSMutableDictionary *edit = edits[key];
    GCHandle handle = BPPHandleFromNumber(edit[@"label"]);
    Object *old = handle ? unity.gchandle_get_target(handle) : NULL;
    BOOL changed = NO;
    if (edit && (!old || old != label)) {
        if (old && Get(old, "get_gameObject")) {
            NSDictionary *prior = edit[@"binding"];
            if ([ManagedString(Get(old,"get_text")) isEqual:prior[@"written"]]) {
                SetProperty(old,"set_text",unity.string_new([prior[@"base"] UTF8String]));
                changed = YES;
            }
            if (edit[@"auto"]) {
                bool off = false;
                SetProperty(old,"set_enableAutoSizing",&off);
            }
        }
        unity.gchandle_free(handle);
        [edits removeObjectForKey:key];
        edit = nil;
    }
    if (!label || (!line.length && !edit)) return changed;
    NSString *current = ManagedString(Get(label, "get_text"));
    if (!current && !edit) return changed;
    NSMutableDictionary *binding = edit[@"binding"] ?: [NSMutableDictionary dictionary];
    NSString *next = BPPSkillOverlayText(binding, version, instance, current, line);
    if (binding.count && !edit) {
        handle = unity.gchandle_new(label, false);
        if (!handle) return changed;
        edit = [@{@"label":@(handle), @"binding":binding} mutableCopy];
        edits[key] = edit;
    }
    if (!binding.count && edit) {
        if (edit[@"auto"]) {
            bool off = false;
            SetProperty(label, "set_enableAutoSizing", &off);
        }
        unity.gchandle_free(handle);
        [edits removeObjectForKey:key];
    }
    if (!next || [current isEqual:next]) return changed;
    SetProperty(label, "set_text", unity.string_new(next.UTF8String));
    bool no = false;
    const MethodInfo *mesh = Method(unity.object_get_class(label), "ForceMeshUpdate", 2);
    Call(mesh, label, (void *[]){&no,&no}, NULL);
    if (binding.count && BoxedTrue(Get(label, "get_isTextOverflowing")) &&
        !BoxedTrue(Get(label, "get_enableAutoSizing"))) {
        bool on = true;
        SetProperty(label, "set_enableAutoSizing", &on);
        edit[@"auto"] = @YES;
        Call(mesh, label, (void *[]){&no,&no}, NULL);
    }
    return YES;
}

static void PresentSkillOverlay(GameFrameSnapshot *frame) {
    if (!frame.isLowFreq) return;
    static NSMutableDictionary *edits;
    Object *overlay = frame.mobileSkillOverlay;
    Object *builder = NULL;
    NSArray<NSValue *> *rows = nil;
    float alpha = 0;
    if (UnityIsActiveInHierarchy(overlay) &&
        UnityUnboxFloat(Get(Field(overlay,"_canvasGroup"),"get_alpha"),&alpha) && alpha > .01f) {
        builder = Field(overlay,"_listBuilder");
        rows = CardsIn(Field(builder,"_activeRows"),FindClass("","MobileSkillOverlayRowView"));
    }

    BOOL enabled = rows.count && BPPRunSkillPreference(NSUserDefaults.standardUserDefaults);
    BOOL live = frame.inGameScene && !frame.endOfRun && (frame.clockInRun || frame.role);
    BOOL replay = frame.isReplay || NativeReplayPlaybackActive();
    BOOL changed = NO;
    NSMutableSet *stale = edits.count ? [NSMutableSet setWithArray:edits.allKeys] : nil;
    if (enabled && live && !replay && frame.player) {
        if (!edits) edits = [NSMutableDictionary dictionary];
        NSMutableSet *equipped = [NSMutableSet set];
        ClassInfo *skill = FindClass("BazaarGameClient.Domain.Models.Cards","SkillCard");
        for (NSValue *item in CardsIn(Get(frame.player,"get_Skills"),skill)) {
            NSString *identifier = BPPHistoryInstance(Get(item.pointerValue,"get_InstanceId"));
            if (identifier.length) [equipped addObject:identifier];
        }
        for (NSValue *row in rows) {
            if (!UnityIsActiveInHierarchy(row.pointerValue)) continue;
            for (NSString *side in @[@"_leftEntry",@"_rightEntry"]) {
                Object *entry = Field(row.pointerValue,side.UTF8String);
                if (!UnityIsActiveInHierarchy(entry)) continue;
                Object *label = Field(entry,"_descriptionText");
                if (!UnityIsActiveInHierarchy(label)) continue;
                Object *proxy = Field(entry,"_skillProxy");
                Object *card = Get(proxy,"get_Card");
                NSString *identifier = BPPHistoryInstance(Get(card,"get_InstanceId")) ?:
                                       BPPHistoryInstance(Get(proxy,"get_InstanceId"));
                NSNumber *version = UnityBoxedInt(Field(entry,"_bindVersion"));
                if (!version || !identifier.length ||
                    !BPPSkillVisible(enabled, live, replay, [equipped containsObject:identifier])) continue;
                NSValue *key = [NSValue valueWithPointer:entry];
                [stale removeObject:key];
                changed |= UpdateSkillLabel(edits,key,label,version.intValue,identifier,BPPRunSkillLine(identifier));
            }
        }
    }
    for (NSValue *key in stale) changed |= UpdateSkillLabel(edits,key,NULL,0,nil,nil);
    if (changed && builder) {
        Object *content = Field(builder,"_scrollContent");
        const MethodInfo *layout = Method(FindClass("UnityEngine.UI","LayoutRebuilder"),"ForceRebuildLayoutImmediate",1);
        if (content) Call(layout,NULL,(void *[]){content},NULL);
        Get(builder,"RefreshEntryDescriptionMargins");
        Get(builder,"ApplyScrollContentMinHeight");
        if (content) Call(layout,NULL,(void *[]){content},NULL);
    }
    static NSUInteger lastRows, lastLines;
    if (BPPDebugLogIsEnabled() && (lastRows != rows.count || lastLines != edits.count)) {
        lastRows = rows.count;
        lastLines = edits.count;
        BPPDebugLog(@"skills",[NSString stringWithFormat:@"overlay=%@ rows=%lu lines=%lu",
            lastRows ? @"shown" : @"hidden",(unsigned long)lastRows,(unsigned long)lastLines]);
    }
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
    if (object) Call(init, unity.class_is_valuetype(type) ? unity.object_unbox(object) : object, args, &initialized);
    return initialized ? object : NULL;
}

static void *ContextArgument(Object *context) {
    return unity.class_is_valuetype(unity.object_get_class(context)) ? unity.object_unbox(context) : context;
}

static Object *RunCardContext(ClassInfo *type, Object *run, Object *card) {
    const MethodInfo *init = Method(type, ".ctor", 3);
    if (!init) return NULL;
    ClassInfo *eventType = unity.class_from_type(unity.method_get_param(init, 2));
    if (!eventType) return NULL;
    // These out-of-combat reads have no triggering event.
    uint64_t emptyEvent[8] = {0};
    BOOL valueEvent = unity.class_is_valuetype(eventType);
    uint32_t alignment = 0;
    if (valueEvent && (size_t)unity.class_value_size(eventType, &alignment) > sizeof(emptyEvent)) return NULL;
    void *args[] = {run, card, valueEvent ? emptyEvent : NULL};
    return NewPreviewContext(type, 3, args);
}

static Object *CallInterface(Object *target, ClassInfo *type, const char *name, int count, void **args) {
    if (!target || !type || !unity.class_is_assignable_from(type, unity.object_get_class(target))) return NULL;
    const MethodInfo *method = Method(type, name, count);
    if (!method) return NULL;
    const MethodInfo *implementation = unity.object_get_virtual_method(target, method);
    if (!implementation) return NULL;
    ClassInfo *owner = unity.method_get_class(implementation);
    if (!owner) return NULL;
    // The resolved method of a boxed struct expects the value's address as its receiver.
    void *receiver = unity.class_is_valuetype(owner) ? unity.object_unbox(target) : target;
    return Call(implementation, receiver, args, NULL);
}

static NSArray<NSValue *> *PreviewObjects(Object *collection, ClassInfo *type) {
    NSArray *known = CardsIn(collection, type);
    if (known || !collection || !type) return known;
    NSNumber *size = BoxedInteger(Get(collection, "get_Count"));
    if (size && size.unsignedIntValue <= 128) {
        if (!size.unsignedIntValue) return @[];
        Object *array = unity.array_new(type, size.unsignedIntValue);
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

// Mirror AndroidCardTemplateIndex.SocketEffectAttribute. Read only same-owner
// effects from this frame. Never infer a socket effect from a neighboring card.
static NSDictionary *HistorySocketEffects(Object *player) {
    Object *inventory = Get(player, "get_SocketEffects");
    NSArray *entries = CardsIn(Get(inventory, "GetItems"),
        FindClass("BazaarGameClient.Domain.Models.Cards", "SocketEffect"));
    if (!entries.count || entries.count > 10) return nil;
    ClassInfo *effect = FindClass("BazaarGameShared.Domain.Cards.Socket", "TCardSocketEffect");
    ClassInfo *tierType = FindClass("BazaarGameShared.Domain.Core.Types", "ETier");
    const MethodInfo *auras = Overload(effect, "GetAuraTemplatesByTier", 1, 0, tierType);
    ClassInfo *aura = FindClass("BazaarGameShared.Domain.Effect", "TCardAura");
    ClassInfo *modify = FindClass("BazaarGameShared.Domain.Effect.AuraActions", "TAuraActionCardModifyAttribute");
    if (!auras || !aura || !modify) return nil;
    NSMutableDictionary *effects = [NSMutableDictionary dictionary];
    for (NSValue *entry in entries) {
        Object *card = entry.pointerValue;
        if (Get(card, "get_Owner") != player || ![EnumName(Get(card, "get_Type")) isEqual:@"SocketEffect"]) continue;
        NSString *slot = EnumName(Get(card, "get_LeftSocketId"));
        if (slot.length != 8 || ![slot hasPrefix:@"Socket_"]) continue;
        int index = [slot characterAtIndex:7] - '0';
        if (index < 0 || index > 9) continue;
        Object *tier = Get(card, "get_Tier"), *template = Get(card, "get_Template");
        if (!UnityIsKind(tier, tierType) || !UnityIsKind(template, effect) ||
            ![TemplateID(Get(template, "get_Id")) isEqual:TemplateID(Get(card, "get_TemplateId"))]) continue;
        void *args[] = {unity.object_unbox(tier)};
        for (NSValue *value in PreviewObjects(Call(auras, template, args, NULL), aura)) {
            Object *action = Get(value.pointerValue, "get_Action");
            if (!UnityIsKind(action, modify)) continue;
            NSString *name = EnumName(Get(action, "get_AttributeType"));
            if (![name isEqual:@"Heated"] && ![name isEqual:@"Chilled"]) continue;
            NSMutableOrderedSet *flags = effects[@(index)];
            if (!flags) effects[@(index)] = flags = [NSMutableOrderedSet orderedSet];
            [flags addObject:name];
            break;
        }
    }
    return effects;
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
    int32_t size = unity.class_value_size(type, &alignment);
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

static BOOL AssignPreview(Object *target, const char *name, Object *value) {
    if (!target || !value) return NO;
    const MethodInfo *method = Method(unity.object_get_class(target), name, 1);
    ClassInfo *type = ParameterClass(method, 0);
    if (!type || !UnityIsKind(value, type)) return NO;
    void *args[] = {unity.class_is_valuetype(type) ? unity.object_unbox(value) : value};
    BOOL ok = NO;
    Call(method, target, args, &ok);
    return ok;
}

static Object *NewPreviewCollection(Object *card, const char *getter) {
    const MethodInfo *method = Method(unity.object_get_class(card), getter, 0);
    const Type *type = method ? unity.method_get_return_type(method) : NULL;
    ClassInfo *klass = type ? unity.class_from_type(type) : NULL;
    return klass && !unity.class_is_valuetype(klass) ? NewPreviewContext(klass, 0, NULL) : NULL;
}

static BOOL ApplyItemPreview(Object *template, Object *copy, Object *attributes, Object *key) {
    const MethodInfo *apply = Method(FindClass("TheBazaar", "CardExtensions"), "ApplyPreviewEnchantment", 4);
    ClassInfo *nullableType = ParameterClass(apply, 3);
    ClassInfo *enchantment = FindClass("BazaarGameShared.Domain.Core.Types", "EEnchantmentType");
    if (!nullableType || !unity.class_is_valuetype(nullableType) ||
        !(unity.method_get_flags(apply, NULL) & 0x10) || !AcceptsObject(apply, 0, template) ||
        !AcceptsObject(apply, 1, copy) || !AcceptsObject(apply, 2, attributes) ||
        !enchantment || ParameterClass(Method(nullableType, ".ctor", 1), 0) != enchantment ||
        (key && unity.object_get_class(key) != enchantment)) return NO;
    void *nullableArgs[] = {key ? unity.object_unbox(key) : NULL};
    // A zero-initialized Nullable<T> represents an unenchanted item.
    Object *nullable = key ? NewPreviewContext(nullableType, 1, nullableArgs) : unity.object_new(nullableType);
    if (!nullable) return NO;
    void *args[] = {template, copy, attributes, unity.object_unbox(nullable)};
    BOOL applied = NO;
    Call(apply, NULL, args, &applied);
    return applied;
}

static BOOL HistoryTags(Object *card, Object *template, NSArray *saved, BOOL hidden) {
    const char *getter = hidden ? "get_HiddenTags" : "get_Tags";
    ClassInfo *type = FindClass("BazaarGameShared.Domain.Core.Types", hidden ? "EHiddenTag" : "ECardTag");
    if (!saved) {
        Object *defaults = Get(template, getter);
        if (!defaults) return YES;
        saved = TagNames(defaults, type);
        if (!saved) return NO;
    }
    Object *tags = NewPreviewCollection(card, getter);
    if (!tags) return NO;
    const MethodInfo *add = Overload(unity.object_get_class(tags), "Add", 1, 0, type);
    for (NSString *name in saved) {
        Object *tag = NamedEnum(type, name.UTF8String);
        if (!tag || !add) return NO;
        void *args[] = {unity.object_unbox(tag)};
        BOOL ok = NO;
        Call(add, tags, args, &ok);
        if (!ok) return NO;
    }
    return AssignPreview(card, hidden ? "set_HiddenTags" : "set_Tags", tags);
}

// AndroidNativeCardSetUp.Fill operates on a fresh DTO. Never resolve an instance
// against Data.Run or attach a player, board, live card or live attribute map.
NSString *ReadHistoryTooltip(NSDictionary *snapshot) {
    if (!NSThread.isMainThread || !BindUnity()) return nil;
    NSString *identifier = snapshot[@"id"];
    Object *template = StaticCard(FindClass("TheBazaar", "Data"), identifier);
    Object *kind = Get(template, "get_Type"), *start = Get(template, "get_StartingTier");
    ClassInfo *tierType = FindClass("BazaarGameShared.Domain.Core.Types", "ETier");
    if (!UnityIsKind(start, tierType) || ![EnumName(kind) isEqual:snapshot[@"type"]]) return nil;
    NSArray *tiers = @[@"Bronze", @"Silver", @"Gold", @"Diamond", @"Legendary"];
    NSUInteger rank = [tiers indexOfObject:snapshot[@"tier"]];
    if (rank == NSNotFound || rank < [tiers indexOfObject:EnumName(start)]) return nil;
    BOOL item = [snapshot[@"type"] isEqual:@"Item"];
    ClassInfo *expected = FindClass("BazaarGameClient.Domain.Models.Cards", item ? "ItemCard" : "SkillCard");
    Object *tier = NamedEnum(tierType, [snapshot[@"tier"] UTF8String]);
    Object *card = CreateTemplateCard(identifier, kind);
    if (!tier || !UnityIsKind(card, expected) || !AssignPreview(card, "set_Template", template)) return nil;

    Object *seed = NewPreviewCollection(card, "get_Attributes");
    if (!AssignPreview(card, "set_Attributes", seed)) return nil;
    if (!SeedStartingAttributes(seed, template, start)) return nil;
    if (!AssignPreview(card, "set_Tier", tier)) return nil;
    const MethodInfo *build = Method(FindClass("TheBazaar", "CardExtensions"), "BuildAttributeDictionaryForTier", 3);
    if (!AcceptsObject(build, 0, card) || !AcceptsObject(build, 1, template) ||
        ParameterClass(build, 2) != tierType || !(unity.method_get_flags(build, NULL) & 0x10)) return nil;
    void *args[] = {card, template, unity.object_unbox(tier)};
    Object *attributes = Call(build, NULL, args, NULL);
    if (!attributes || unity.object_get_class(attributes) != unity.object_get_class(seed)) return nil;
    Object *size = Get(template, "get_Size");
    NSMutableDictionary *values = [snapshot[@"attributes"] mutableCopy];
    if (item) {
        NSString *name = snapshot[@"enchantment"];
        Object *key = NULL;
        if (name && ![name isEqual:@"None"]) {
            key = NamedEnum(FindClass("BazaarGameShared.Domain.Core.Types", "EEnchantmentType"), name.UTF8String);
            if (!key || !EnumDictionaryValue(Get(template, "get_Enchantments"), key)) return nil;
        }
        if (!ApplyItemPreview(template, card, attributes, key)) return nil;
        NSArray *sizes = @[@"Small", @"Medium", @"Large"];
        NSUInteger original = [sizes indexOfObject:EnumName(size)];
        if (original == NSNotFound) return nil;
        if ([sizes indexOfObject:snapshot[@"size"]] < original) values[@"Tiny"] = @1;
        size = NamedEnum(FindClass("BazaarGameShared.Domain.Core.Types", "ECardSize"), [snapshot[@"size"] UTF8String]);
    }
    ClassInfo *attribute = ItemAttributeType();
    const MethodInfo *assign = Overload(unity.object_get_class(attributes), "set_Item", 2, 0, attribute);
    ClassInfo *intType = FindClass("System", "Int32");
    if (!assign || !intType || ParameterClass(assign, 1) != intType) return nil;
    for (NSString *name in values) {
        Object *key = NamedEnum(attribute, name.UTF8String);
        if (!key) return nil;
        int32_t value = [values[name] intValue];
        void *pair[] = {unity.object_unbox(key), &value};
        BOOL ok = NO;
        Call(assign, attributes, pair, &ok);
        if (!ok) return nil;
    }
    if (!AssignPreview(card, "set_Attributes", attributes) || !AssignPreview(card, "set_Size", size) ||
        !HistoryTags(card, template, snapshot[@"tags"], NO) ||
        !HistoryTags(card, template, snapshot[@"hiddenTags"], YES)) return nil;
    return CardTooltipText(NewCardTooltip(card, template));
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
    if (!ApplyItemPreview(template, copy, attributes, key)) return nil;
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

static NSString *EnchantmentColorHex(NSDictionary *colors, NSString *name) {
    NSString *hex = colors[name];
    if ([hex isKindOfClass:NSString.class] && hex.length) return hex;
    return @{@"Deadly": @"F4523C", @"Ethereal": @"2177E2", @"Fiery": @"FB943E",
        @"Golden": @"F5D021", @"Shielded": @"F5D021", @"Heavy": @"CDA06E",
        @"Icy": @"3EC8F8", @"Mystical": @"FF6DFA", @"Obsidian": @"B44177",
        @"Radiant": @"A5FF82", @"Restorative": @"8FE930", @"Mossy": @"8FE930",
        @"Shiny": @"FFFFFF", @"Tiny": @"F09FFF", @"Toxic": @"0EBE4E",
        @"Turbo": @"00EAC2"}[name] ?: @"FFFFFF";
}

static NSString *FormatEnchantmentRows(NSArray<NSDictionary *> *rows, NSDictionary *colors) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSDictionary *row in rows) {
        NSString *name = row[@"name"];
        NSString *hex = EnchantmentColorHex(colors, name);
        [lines addObject:[NSString stringWithFormat:@"<color=#%@>%@</color>：%@", hex, row[@"label"], row[@"effect"]]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : @"此物品没有可预览的附魔";
}

static NSDictionary *ItemPedestalInput(ClassInfo *data, NSString *role, Object *state, Object *screen) {
    if (![role isEqual:@"current"] && ![role isEqual:@"level-up"]) return @{};
    NSString *current = TemplateID(Get(state, "get_CurrentEncounterId"));
    ClassInfo *pedestal = FindClass("TheBazaar", "PedestalState");
    if (screen && pedestal && unity.class_is_assignable_from(pedestal, unity.object_get_class(screen)))
        return current ? @{@"current": current} : @{};
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (lookup && !(unity.method_get_flags(lookup, NULL) & 0x10)) lookup = NULL;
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

static Object *LookupCardController(ClassInfo *data, Object *card) {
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
    return UnitySetObjectField(target, name, value);
}

static NSString *SettingsInsertSection(Object *spy, Object *navigation, Object *section, Object *nextSection) {
    Object *entries = Field(spy, "_entries");
    if (!entries) return @"entry-list-missing";
    ClassInfo *entryType = entries ? unity.class_get_element_class(unity.object_get_class(entries)) : NULL;
    if (!entryType) return @"entry-element-type-missing";
    BOOL valueEntries = unity.class_is_valuetype(entryType);
    NSUInteger count = unity.array_length(entries);
    if (!count || count > 32) return @"entry-count";
    Object *expanded = unity.array_new(entryType, count + 1);
    uint32_t alignment = 0;
    int32_t entrySize = valueEntries ? unity.class_value_size(entryType, &alignment) : 0;
    if (valueEntries && (entrySize <= 0 || entrySize > 64)) return @"entry-value-size";
    uint8_t empty[64] = {0};
    Object *entry = valueEntries ? unity.value_box(entryType, empty) : unity.object_new(entryType);
    const MethodInfo *setValue = valueEntries ? Overload(FindClass("System", "Array"), "SetValue", 2, 1,
        FindClass("System", "Int32")) : NULL;
    if (!entry || !expanded || (valueEntries ? !setValue : !UnityHasGCWriteBarrier())) return @"entry-allocation";
    if (!SettingsSetObjectField(entry, "NavButtonRoot", navigation) ||
        !SettingsSetObjectField(entry, "SectionRoot", section)) return @"entry-fields";
    uint8_t *storage = (uint8_t *)entries + unity.array_object_header_size();
    Object *const *items = (void *)storage;
    void **newItems = (void *)((uint8_t *)expanded + unity.array_object_header_size());
    int32_t insertAt = (int32_t)count;
    for (int32_t i = 0; nextSection && i < (int32_t)count; i++) {
        Object *old = valueEntries ? unity.value_box(entryType, storage + i * entrySize) : items[i];
        if (Field(old, "SectionRoot") == nextSection) { insertAt = i; break; }
    }
    for (int32_t i = 0; i <= (int32_t)count; i++) {
        int32_t oldIndex = i - (i > insertAt);
        Object *value = i == insertAt ? entry : valueEntries ? unity.value_box(entryType, storage + oldIndex * entrySize) : items[oldIndex];
        if (valueEntries) {
            void *args[] = {value, &i};
            BOOL copied = NO;
            Call(setValue, expanded, args, &copied);
            if (!copied) return @"entry-array-copy";
        } else {
            UnityGCWriteBarrierSet(expanded, &newItems[i], value);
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
    ClassInfo *type = unity.class_from_type(unity.field_get_type(field));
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

static void StripSettingsLocalization(Object *root) {
    ClassInfo *localizable = FindClass("TheBazaar.UIScripts", "LocalizableTextComponent") ?:
        FindClass("TheBazaar.Utilities", "LocalizableTextComponent") ?: FindClass("", "LocalizableTextComponent");
    for (NSValue *entry in UnityComponentsInChildren(root, localizable)) UnityDestroyImmediate(entry.pointerValue);
}

static void SettingsLabels(Object *root, NSString *text) {
    StripSettingsLocalization(root);
    for (NSValue *entry in UnityComponentsInChildren(root, FindClass("TMPro", "TextMeshProUGUI"))) {
        Object *label = entry.pointerValue;
        SetProperty(label, "set_text", unity.string_new(text.UTF8String));
        Object *fontStyle = Get(label, "get_fontStyle");
        uint32_t style = fontStyle ? *(const uint32_t *)unity.object_unbox(fontStyle) : 0;
        style &= ~16u; // TMP UpperCase
        SetProperty(label, "set_fontStyle", &style);
    }
}

// Resolve only the component attached to this transform, never a nested label's layout.
static Object *SettingsComponent(Object *root, const char *name, BOOL add) {
    Object *go = Get(root, "get_gameObject");
    ClassInfo *type = FindClass("UnityEngine.UI", name);
    if (!go || !type) return NULL;
    Object *key = unity.type_get_object(unity.class_get_type(type));
    const MethodInfo *method = Overload(FindClass("UnityEngine", "GameObject"),
        add ? "AddComponent" : "GetComponent", 1, 0, FindClass("System", "Type"));
    return key ? Call(method, go, (void *[]){key}, NULL) : NULL;
}

static float SettingsHeight(Object *root) {
    Object *rect = Get(root, "get_rect");
    return rect ? ((const float *)unity.object_unbox(rect))[3] : 0;
}

static float SettingsFloat(Object *target, const char *getter) {
    float value = 0;
    UnityUnboxFloat(Get(target, getter), &value);
    return value;
}

static void VersionLabelProperty(Object *label, const char *setter, ClassInfo *expected, void *value) {
    if (!label || !expected) return;
    const MethodInfo *method = Method(unity.object_get_class(label), setter, 1);
    if (!method || (unity.method_get_flags(method, NULL) & 0x10)) return;
    if (unity.class_from_type(unity.method_get_param(method, 0)) == expected)
        Call(method, label, (void *[]){value}, NULL);
}

static void TightenVersionMargin(Object *label) {
    ClassInfo *vector = FindClass("UnityEngine", "Vector4");
    const MethodInfo *getter = Method(unity.object_get_class(label), "get_margin", 0);
    if (!vector || !getter || (unity.method_get_flags(getter, NULL) & 0x10) ||
        unity.class_from_type(unity.method_get_return_type(getter)) != vector) return;
    Object *boxed = Call(getter, label, NULL, NULL);
    if (!boxed || unity.object_get_class(boxed) != vector) return;
    float margin[4];
    memcpy(margin, unity.object_unbox(boxed), sizeof(margin));
    margin[1] -= 8.f;
    VersionLabelProperty(label, "set_margin", vector, margin);
}

static float SettingsNaturalHeight(Object *rect) {
    float h = SettingsHeight(rect);
    if (isfinite(h) && h > 0) return h;
    Object *delta = Get(rect, "get_sizeDelta");
    Object *element = SettingsComponent(rect, "LayoutElement", NO);
    h = delta ? ((const float *)unity.object_unbox(delta))[1] : 0;
    h = fmaxf(h, SettingsFloat(element, "get_minHeight"));
    h = fmaxf(h, SettingsFloat(element, "get_preferredHeight"));
    return isfinite(h) ? h : 0;
}

static float SettingsWidth(Object *target) {
    Object *rect = Get(target, "get_rect");
    return rect ? ((const float *)unity.object_unbox(rect))[2] : 0;
}

static float SettingsNaturalWidth(Object *rect) {
    float width = SettingsWidth(rect);
    if (width > 0) return width;
    Object *delta = Get(rect, "get_sizeDelta");
    Object *element = SettingsComponent(rect, "LayoutElement", NO);
    width = delta ? ((const float *)unity.object_unbox(delta))[0] : 0;
    width = fmaxf(width, SettingsFloat(element, "get_preferredWidth"));
    return fmaxf(width, SettingsFloat(element, "get_minWidth"));
}

typedef struct {
    float row, control, title;
    float controlWidth, sectionWidth;
    BOOL stacked;
} ChoiceGeometry;

static BOOL SetLayoutValue(Object *target, const char *setter, void *value) {
    BOOL ok = NO;
    Call(Method(unity.object_get_class(target), setter, 1), target, (void *[]){value}, &ok);
    return ok;
}

static BOOL CopyVerticalLayout(Object *source, Object *target) {
    if (!source || !target) return NO;
    static const char *const properties[][2] = {
        {"get_spacing", "set_spacing"},
        {"get_childControlHeight", "set_childControlHeight"},
        {"get_childForceExpandHeight", "set_childForceExpandHeight"},
        {"get_childScaleHeight", "set_childScaleHeight"},
        {"get_childControlWidth", "set_childControlWidth"},
        {"get_childForceExpandWidth", "set_childForceExpandWidth"}
    };
    BOOL copied = YES;
    for (size_t i = 0; i < sizeof(properties) / sizeof(properties[0]); i++) {
        Object *value = Get(source, properties[i][0]);
        if (!value || !SetLayoutValue(target, properties[i][1], unity.object_unbox(value))) copied = NO;
    }
    return copied;
}

static BOOL SetSettingsParent(Object *rect, Object *parent) {
    bool keepWorld = false;
    Call(Method(FindClass("UnityEngine", "Transform"), "SetParent", 2), rect,
        (void *[]){parent, &keepWorld}, NULL);
    return Get(rect, "get_parent") == parent;
}

static Object *NewSettingsRect(const char *name) {
    ClassInfo *type = FindClass("UnityEngine", "GameObject");
    ClassInfo *rectType = FindClass("UnityEngine", "RectTransform");
    if (!type || !rectType) return NULL;
    const MethodInfo *ctor = Overload(type, ".ctor", 1, 0, FindClass("System", "String"));
    const MethodInfo *add = Overload(type, "AddComponent", 1, 0, FindClass("System", "Type"));
    Object *key = unity.type_get_object(unity.class_get_type(rectType));
    if (!ctor || !add || !key) return NULL;
    Object *go = unity.object_new(type);
    if (!go) return NULL;
    BOOL ok = NO;
    Call(ctor, go, (void *[]){unity.string_new(name)}, &ok);
    Object *rect = ok ? Call(add, go, (void *[]){key}, NULL) : NULL;
    if (rect && Get(go, "get_transform") == rect) return rect;
    UnityDestroyImmediate(go);
    return NULL;
}

static BPPToggleHitCache SettingsToggleGeometry(Object *row, Object *control) {
    Object *rect = Get(row, "get_rect");
    Object *rowScale = Get(row, "get_lossyScale"), *controlScale = Get(control, "get_lossyScale");
    if (!rect || !rowScale || !controlScale) return (BPPToggleHitCache){0};
    const float *bounds = unity.object_unbox(rect);
    const float *rs = unity.object_unbox(rowScale), *cs = unity.object_unbox(controlScale);
    return (BPPToggleHitCache){bounds[0], bounds[1], bounds[2], bounds[3],
        BPPToggleHitSize(bounds[2], bounds[3], rs[0], rs[1], cs[0], cs[1])};
}

static BOOL SettingsToggleHitArea(Object *row, Object *control, BPPToggleHitCache geometry) {
    const char *name = "BPP_HitArea";
    Object *area = SettingsFindTransform(control, name);
    BPPSettingsSize size = geometry.hit;
    if (!size.width || !isfinite(geometry.x) || !isfinite(geometry.y)) goto failed;
    float center[] = {geometry.x + geometry.width * .5f, geometry.y + geometry.height * .5f, 0};
    Object *world = Call(Overload(FindClass("UnityEngine", "Transform"), "TransformPoint", 1, 0,
                                 FindClass("UnityEngine", "Vector3")), row, (void *[]){center}, NULL);
    if (!world) goto failed;
    float *position = unity.object_unbox(world);
    if (!isfinite(position[0]) || !isfinite(position[1]) || !isfinite(position[2])) goto failed;

    if (!area) area = NewSettingsRect(name);
    if (!area) return NO;
    // Exclude the transparent child from the Toggle's own layout group.
    Object *layout = SettingsComponent(area, "LayoutElement", NO) ?: SettingsComponent(area, "LayoutElement", YES);
    Object *image = SettingsComponent(area, "Image", NO) ?: SettingsComponent(area, "Image", YES);
    bool on = true, off = false;
    int32_t first = 0;
    float mid[] = {.5f, .5f};
    if (!image || !layout || !SetLayoutValue(layout, "set_ignoreLayout", &on) ||
        !SetLayoutValue(image, "set_color", (float[]){0, 0, 0, 0}) ||
        !SetLayoutValue(image, "set_raycastTarget", &on) ||
        (Get(area, "get_parent") != control && !SetSettingsParent(area, control)) ||
        !SetLayoutValue(area, "SetSiblingIndex", &first) ||
        !SetLayoutValue(area, "set_anchorMin", mid) || !SetLayoutValue(area, "set_anchorMax", mid) ||
        !SetLayoutValue(area, "set_pivot", mid) ||
        !SetLayoutValue(area, "set_sizeDelta", (float[]){size.width, size.height}) ||
        !SetLayoutValue(area, "set_position", position)) goto failed;

    for (NSValue *entry in UnityComponentsInChildren(row, FindClass("TMPro", "TMP_Text"))) {
        Object *label = entry.pointerValue, *transform = Get(label, "get_transform");
        if (!transform || transform == control || SettingsChildOf(control, transform)) continue;
        SetProperty(label, "set_raycastTarget", &off);
    }
    return YES;

failed:
    if (area) UnityDestroyImmediate(Get(area, "get_gameObject"));
    return NO;
}

static void GroupDropdownRows(Object *section, Object *choiceGroup, Object **rows, size_t count,
                              float width, float height) {
    if (count < 2 || height <= 0) return;
    int indices[count];
    for (size_t i = 0; i < count; i++) {
        NSNumber *index = BoxedInteger(Get(rows[i], "GetSiblingIndex"));
        if (!index || index.intValue < 0) return;
        indices[i] = index.intValue;
    }
    int firstIndex = indices[0];
    Object *container = NewSettingsRect("BPPDropdownGroup");
    if (!container) return;
    Object *go = Get(container, "get_gameObject");

    Object *group = SettingsComponent(container, "VerticalLayoutGroup", YES);
    Object *layout = SettingsComponent(container, "LayoutElement", YES);
    if (!layout || !CopyVerticalLayout(choiceGroup, group) ||
        !SetLayoutValue(container, "set_anchorMin", (float[]){0, 1}) ||
        !SetLayoutValue(container, "set_anchorMax", (float[]){1, 1}) ||
        !SetLayoutValue(container, "set_pivot", (float[]){.5f, 1}) ||
        !SetLayoutValue(container, "set_localScale", (float[]){1, 1, 1}) ||
        !SetLayoutValue(container, "set_sizeDelta", (float[]){width > 0 ? width : 0, height}) ||
        !SetLayoutValue(layout, "set_minHeight", &height) ||
        !SetLayoutValue(layout, "set_preferredHeight", &height)) goto failed;
    if (!SetSettingsParent(container, section) ||
        !SetLayoutValue(container, "SetSiblingIndex", &firstIndex)) goto failed;

    for (size_t i = 0; i < count; i++) {
        if (SetSettingsParent(rows[i], container)) continue;
        BOOL restored = YES;
        for (size_t j = 0; j < i; j++) {
            if (!SetSettingsParent(rows[j], section)) restored = NO;
        }
        if (!restored) return; // Never destroy a row still inside the container.
        // Remove the temporary sibling before restoring the original indices.
        UnityDestroyImmediate(go);
        for (size_t j = 0; j < i; j++) SetProperty(rows[j], "SetSiblingIndex", &indices[j]);
        return;
    }
    return;

failed:
    UnityDestroyImmediate(go);
}

static float SettingsLayout(Object *donor, Object *donorSection, Object *choiceDonor, Object *choiceSection,
                            Object *section, Object **rows, size_t count, ChoiceGeometry geometry,
                            Object *versionRow, Object *exportRow, float buttonHeight) {
    Object *source = SettingsComponent(Get(donor, "get_parent"), "VerticalLayoutGroup", NO) ?:
        SettingsComponent(donorSection, "VerticalLayoutGroup", NO);
    Object *group = SettingsComponent(section, "VerticalLayoutGroup", NO);
    CopyVerticalLayout(source, group);
    Object *choiceGroup =
        (choiceDonor ? SettingsComponent(Get(choiceDonor, "get_parent"), "VerticalLayoutGroup", NO) : NULL) ?:
        (choiceSection ? SettingsComponent(choiceSection, "VerticalLayoutGroup", NO) : NULL);
    Object *delta = Get(donor, "get_sizeDelta");
    float donorH = SettingsHeight(donor);
    float height = fmaxf(donorH, delta ? ((const float *)unity.object_unbox(delta))[1] : 0);
    if (!isfinite(height) || height < 16) height = 44;
    Object *element = SettingsComponent(donor, "LayoutElement", NO);
    float minimum = fmaxf(height, SettingsFloat(element, "get_minHeight"));
    float preferred = fmaxf(minimum, SettingsFloat(element, "get_preferredHeight"));
    float choiceHeight = BPPDropdownRowHeight(height, geometry.row, geometry.control, geometry.stacked);
    if (!geometry.stacked || geometry.control <= 0 || geometry.row < fmaxf(geometry.control * 1.25f, 40.f)) {
        choiceHeight = fmaxf(choiceHeight, geometry.control + geometry.title + 14.f);
        choiceHeight = fmaxf(choiceHeight, geometry.control / BPPDropdownLayout().choiceMaxY);
    }
    Object *dropdownRows[count];
    size_t dropdownCount = 0;
    BOOL controlsHeight = BoxedTrue(Get(group, "get_childControlHeight"));
    for (size_t i = 0; i < count; i++) {
        if (!rows[i]) continue;
        BOOL dropdown = UnityComponentsInChildren(rows[i], FindClass("TMPro", "TMP_Dropdown")).count > 0;
        if (dropdown) dropdownRows[dropdownCount++] = rows[i];
        float rowMin = dropdown ? choiceHeight : minimum;
        float rowPreferred = dropdown ? choiceHeight : preferred;
        if (rows[i] == versionRow) {
            rowMin = rowPreferred = fmaxf(minimum * 1.10f, 52.f);
        } else if (rows[i] == exportRow) {
            // Keep the support button's intrinsic size, independent of checkbox hit areas.
            rowMin = rowPreferred = buttonHeight > 0 ? buttonHeight : 44.f;
        }
        Object *size = Get(rows[i], "get_sizeDelta");
        if (size) {
            float dimensions[] = {((const float *)unity.object_unbox(size))[0], rowMin};
            SetProperty(rows[i], "set_sizeDelta", dimensions);
        }
        Object *layout = SettingsComponent(rows[i], "LayoutElement", NO);
        if (!layout && controlsHeight) layout = SettingsComponent(rows[i], "LayoutElement", YES);
        SetProperty(layout, "set_minHeight", &rowMin);
        SetProperty(layout, "set_preferredHeight", &rowPreferred);
    }
    if (dropdownCount >= 2 && group && choiceGroup) {
        float choiceSpacing = SettingsFloat(choiceGroup, "get_spacing");
        float currentSpacing = SettingsFloat(group, "get_spacing");
        if (choiceSpacing >= 0 && choiceSpacing < currentSpacing) {
            float groupHeight = BPPDropdownGroupHeight(choiceHeight, choiceSpacing, dropdownCount);
            float width = fmaxf(SettingsWidth(section), SettingsNaturalWidth(dropdownRows[0]));
            GroupDropdownRows(section, choiceGroup, dropdownRows, dropdownCount, width, groupHeight);
        }
    }
    return donorH;
}

static Object *SettingsButtonDonor(Object *supportSection) {
    ClassInfo *buttons = FindClass("UnityEngine.UI", "Button");
    ClassInfo *selectable = FindClass("UnityEngine.UI", "Selectable");
    ClassInfo *text = FindClass("TMPro", "TextMeshProUGUI");
    Object *fallback = NULL;
    for (NSValue *candidate in UnityComponentsInChildren(supportSection, buttons)) {
        Object *button = candidate.pointerValue;
        Object *root = Get(button, "get_transform");
        if (!root || root == supportSection) continue;
        // Support can group multiple buttons under one wrapper. Never copy its siblings.
        for (Object *parent = Get(root, "get_parent"); parent && parent != supportSection;
             parent = Get(parent, "get_parent")) {
            if (!BoxedTrue(Get(Get(root, "get_gameObject"), "get_activeSelf")) ||
                UnityComponentsInChildren(parent, selectable).count != 1) break;
            root = parent;
        }
        if (UnityComponentsInChildren(root, selectable).count != 1 ||
            UnityComponentsInChildren(root, FindClass("UnityEngine.UI", "Toggle")).count ||
            UnityComponentsInChildren(root, FindClass("TMPro", "TMP_Dropdown")).count ||
            !UnityComponentsInChildren(root, text).count) continue;
        if (UnityIsActiveInHierarchy(button)) return root;
        if (!fallback) fallback = root;
    }
    return fallback;
}

static void ExportButtonClicked(void *target, const MethodInfo *method) {
    BPPDiagnosticTriggerExport();
}

static Object *BindExportButton(Object *row) {
    Object *button = [UnityComponentsInChildren(row, FindClass("UnityEngine.UI", "Button")) firstObject].pointerValue;
    if (!button) return NULL;
    Object *original = Get(button, "get_onClick") ?: Field(button, "m_OnClick");
    if (!original) return NULL;
    // A fresh ButtonClickedEvent drops serialized support actions as well as runtime listeners.
    ClassInfo *type = unity.object_get_class(original);
    Object *event = unity.object_new(type);
    BOOL ready = NO;
    if (event) Call(Method(type, ".ctor", 0), event, NULL, &ready);
    if (!ready) return NULL;
    SetProperty(button, "set_onClick", event);
    if (Get(button, "get_onClick") != event &&
        !SettingsSetObjectField(button, "m_OnClick", event)) return NULL;

    // UnityEvent takes UnityAction, not System.Action. Use the actual AddListener parameter
    // and the same zero-argument Invoke ABI check as GameFrameCoordinator.
    const MethodInfo *add = Method(type, "AddListener", 1);
    if (!add) return NULL;
    ClassInfo *listener = unity.class_from_type(unity.method_get_param(add, 0));
    static const uint32_t expected[] = {0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040};
    Object *action = UnityCreateInvokeDelegate(listener, 0, expected, (void *)ExportButtonClicked);
    if (!action) return NULL;
    BOOL bound = NO;
    Call(add, event, (void *[]){action}, &bound);
    if (!bound) return NULL;
    bool enabled = true;
    SetProperty(button, "set_enabled", &enabled);
    // The button's event owns the delegate for the lifetime of the clone.
    return button;
}

static NSString *ExportButtonTitle(BPPDiagnosticPhase phase, NSString *sha8, NSString *language) {
    BOOL traditional = [language hasPrefix:@"zh-t"] || [language hasPrefix:@"zh-hant"] || [language hasPrefix:@"zh-hk"];
    BOOL chinese = !language.length || [language hasPrefix:@"zh"];
    switch (phase) {
        case BPPDiagnosticPacking:
            return chinese ? @"正在打包…" : @"Packaging…";
        case BPPDiagnosticSharing:
        case BPPDiagnosticExported:
            return [(traditional ? @"已匯出 " : chinese ? @"已导出 " : @"Exported ") stringByAppendingString:(sha8 ?: @"")];
        case BPPDiagnosticFailed:
            return traditional ? @"匯出失敗，請重試" : chinese ? @"导出失败，请重试" : @"Export failed, retry";
        default:
            return traditional ? @"匯出診斷包" : chinese ? @"导出诊断包" : @"Export diagnostics";
    }
}

@interface PreviewSettings : NSObject
- (void)updateWithSnapshot:(GameFrameSnapshot *)snapshot coordinator:(GameFrameCoordinator *)coordinator;
@end

static int ChoiceIndex(int row) {
    if (row == BPPModeRow) return BPPFramePreference(NSUserDefaults.standardUserDefaults);
    if (row == BPPSizeRow) return BPPChoiceIndex(row, BPPPreviewPercent(NSUserDefaults.standardUserDefaults));
    if (row == 4) return BPPRankPreference(NSUserDefaults.standardUserDefaults);
    return BPPChoiceIndex(row, row == 2 ? [NSUserDefaults.standardUserDefaults integerForKey:BPPScale] :
        (NSInteger)BPPTooltipPreset());
}

static NSString *ExtraLabel(int index, BOOL dropdown) {
    NSString *lang = PreviewLanguage().lowercaseString;
    BOOL traditional = [lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"];
    BOOL chinese = !lang.length || [lang hasPrefix:@"zh"];
    NSArray *labels = traditional ? @[@"雙語物品名", @"幀率優先", @"渲染比例", @"卡牌資訊位置", @"排位顯示", @"幀率模式", @"預覽字號"] :
        chinese ? @[@"双语物品名", @"帧率优先", @"渲染比例", @"卡牌信息位置", @"排位显示", @"帧率模式", @"预览字号"] :
        @[@"Bilingual item names", @"Frame rate priority", @"Render scale", @"Card info position", @"Rank Display", @"Frame rate mode", @"Preview text size"];
    if (index < 2 || dropdown) return labels[index];
    return [NSString stringWithFormat:@"%@%@%@", labels[index], chinese ? @"：" : @": ",
        BPPChoiceOptions(index, lang)[ChoiceIndex(index)]];
}

static Object *ChoiceDonor(Object *content, ChoiceGeometry *geometry) {
    ClassInfo *type = FindClass("TMPro", "TMP_Dropdown");
    if (!type) return NULL;
    NSArray *candidates = UnityComponentsInChildren(content, type);
    Object *mobile = SettingsFindTransform(content, "Sec_Mobile");
    Object *best = NULL;
    float bestScore = -1;
    Object *fallback = NULL, *standalone = NULL;
    for (NSValue *entry in candidates) {
        Object *choice = entry.pointerValue;
        if (!BoxedTrue(Get(Get(choice, "get_gameObject"), "get_activeInHierarchy")) ||
            !Get(choice, "get_itemText") || !Get(choice, "get_captionText")) continue;
        Object *root = Get(choice, "get_transform"), *section = SettingsChildOf(content, root);
        if (!section || root == section) continue;
        Object *template = Get(choice, "get_template"), *caption = Get(choice, "get_captionText");
        if (!template || !SettingsChildOf(root, template)) continue;
        Object *choiceTransform = root;
        if (!standalone) standalone = choiceTransform;
        // Stop before climbing into a group of unrelated settings.
        ClassInfo *selectable = FindClass("UnityEngine.UI", "Selectable");
        NSUInteger controls = UnityComponentsInChildren(root, selectable).count;
        for (root = Get(root, "get_parent"); root && root != section; root = Get(root, "get_parent")) {
            if (UnityComponentsInChildren(root, selectable).count != controls ||
                UnityComponentsInChildren(root, type).count != 1) break;
            if (!fallback) fallback = root;
            BOOL found = NO;
            for (NSValue *label in UnityComponentsInChildren(root, FindClass("TMPro", "TMP_Text"))) {
                Object *transform = Get(label.pointerValue, "get_transform");
                if (transform == choiceTransform || SettingsChildOf(choiceTransform, transform) ||
                    label.pointerValue == caption || !BoxedTrue(Get(Get(transform, "get_gameObject"), "get_activeInHierarchy"))) continue;
                Object *top = SettingsChildOf(root, transform), *bottom = SettingsChildOf(root, choiceTransform);
                if (!top || top == bottom) continue;
                Object *a = Get(top, "get_localPosition"), *b = Get(bottom, "get_localPosition");
                BOOL stacked = section == mobile || SettingsComponent(root, "VerticalLayoutGroup", NO) ||
                    (a && b && ((float *)unity.object_unbox(a))[1] > ((float *)unity.object_unbox(b))[1] + 1.f);
                float width = SettingsWidth(root), controlWidth = SettingsNaturalWidth(choiceTransform);
                float ratio = width > 0 && controlWidth > 0 ? controlWidth / width : 1;
                float score = (section == mobile ? 4 : 0) + (stacked ? 2 : 0) + 1 - fminf(1, ratio);
                if (score > bestScore) {
                    best = root;
                    bestScore = score;
                    float sectionWidth = SettingsWidth(section);
                    *geometry = (ChoiceGeometry){SettingsNaturalHeight(root), SettingsNaturalHeight(choiceTransform),
                        SettingsNaturalHeight(transform), controlWidth,
                        sectionWidth > 0 ? sectionWidth : SettingsWidth(content), stacked};
                }
                found = YES;
                break;
            }
            if (found) break;
        }
    }
    if (best) return best;
    Object *row = fallback ?: standalone;
    Object *control = [UnityComponentsInChildren(row, type) firstObject].pointerValue;
    if (row) {
        Object *rect = Get(control, "get_transform");
        float sectionWidth = SettingsWidth(SettingsChildOf(content, row));
        *geometry = (ChoiceGeometry){SettingsNaturalHeight(row), SettingsNaturalHeight(rect), 0,
            SettingsNaturalWidth(rect), sectionWidth > 0 ? sectionWidth : SettingsWidth(content), NO};
    }
    return row;
}

static Object *CloneChoiceRow(Object *donor, Object *toggleRow, Object *section) {
    if (!donor) return NULL;
    Object *choice = [UnityComponentsInChildren(donor, FindClass("TMPro", "TMP_Dropdown")) firstObject].pointerValue;
    if (Get(choice, "get_transform") != donor) return UnityCloneInactiveTransform(donor, section);

    // A standalone dropdown needs a separate row for its title and anchors.
    Object *root = UnityCloneInactiveTransform(toggleRow, section);
    if (!root) return NULL;
    for (NSValue *entry in UnityComponentsInChildren(root, FindClass("UnityEngine.UI", "Toggle")))
        UnityDestroyImmediate(entry.pointerValue);
    if (UnityCloneInactiveTransform(donor, root)) return root;
    UnityDestroyImmediate(Get(root, "get_gameObject"));
    return NULL;
}

static BOOL SelectChoice(Object *choice, int index) {
    BOOL ok = NO;
    ClassInfo *type = unity.object_get_class(choice);
    Call(Method(type, "SetValueWithoutNotify", 1), choice, (void *[]){&index}, &ok);
    if (ok) Call(Method(type, "RefreshShownValue", 0), choice, NULL, &ok);
    return ok;
}

static Object *ChoiceTitle(Object *root, Object *choiceTransform) {
    ClassInfo *text = FindClass("TMPro", "TMP_Text");
    for (NSValue *entry in UnityComponentsInChildren(root, text)) {
        Object *transform = Get(entry.pointerValue, "get_transform");
        if (transform == choiceTransform || SettingsChildOf(choiceTransform, transform)) continue;
        if (SettingsChildOf(root, transform) && !SettingsChildOf(transform, choiceTransform) &&
            BoxedTrue(Get(Get(transform, "get_gameObject"), "get_activeSelf"))) return entry.pointerValue;
    }
    return NULL;
}

static BOOL PositionStackedControl(Object *root, Object *rect, BOOL title) {
    bool keepWorld = false, active = true;
    if (Get(rect, "get_parent") != root) {
        Call(Method(FindClass("UnityEngine", "Transform"), "SetParent", 2), rect,
            (void *[]){root, &keepWorld}, NULL);
        if (Get(rect, "get_parent") != root) return NO;
    }
    BPPDropdownRowLayout r = BPPDropdownLayout();
    SetProperty(rect, "set_pivot", (float[]){title ? 0 : .5f, .5f});
    SetProperty(rect, "set_anchorMin", (float[]){title ? 0 : r.choiceMinX, title ? r.labelMinY : r.choiceMinY});
    SetProperty(rect, "set_anchorMax", (float[]){title ? 1 : r.choiceMaxX, title ? r.labelMaxY : r.choiceMaxY});
    SetProperty(rect, "set_offsetMin", (float[]){0, 0});
    SetProperty(rect, "set_offsetMax", (float[]){0, 0});
    SetProperty(Get(rect, "get_gameObject"), "SetActive", &active);
    return YES;
}

// Restrict only X. Keep the native vertical anchors, offsets and template intact.
static void PreserveChoiceWidth(Object *rect, float targetWidth) {
    if (targetWidth <= 0) return;
    Object *parent = Get(rect, "get_parent");
    Object *group = SettingsComponent(parent, "VerticalLayoutGroup", NO);
    if (group) {
        bool off = false;
        SetProperty(group, "set_childForceExpandWidth", &off);
        float zero = 0;
        Object *layout = SettingsComponent(rect, "LayoutElement", NO) ?: SettingsComponent(rect, "LayoutElement", YES);
        SetProperty(layout, "set_minWidth", &targetWidth);
        SetProperty(layout, "set_preferredWidth", &targetWidth);
        SetProperty(layout, "set_flexibleWidth", &zero);
        if (!BoxedTrue(Get(group, "get_childControlWidth"))) {
            Object *size = Get(rect, "get_sizeDelta");
            if (size) SetProperty(rect, "set_sizeDelta", (float[]){targetWidth, ((float *)unity.object_unbox(size))[1]});
        }
        return;
    }
    Object *min = Get(rect, "get_anchorMin"), *max = Get(rect, "get_anchorMax");
    Object *size = Get(rect, "get_sizeDelta");
    if (!min || !max || !size) return;
    const float *a = unity.object_unbox(min), *b = unity.object_unbox(max), *delta = unity.object_unbox(size);
    if (fabsf(b[0] - a[0]) < .01f) {
        if (delta[0] > targetWidth + 4.f || delta[0] <= 1.f)
            SetProperty(rect, "set_sizeDelta", (float[]){targetWidth, delta[1]});
        return;
    }
    if (b[0] <= a[0] + .01f) return;
    Object *offset = Get(rect, "get_offsetMin"), *pivot = Get(rect, "get_pivot");
    Object *position = Get(rect, "get_anchoredPosition");
    if (!offset || !pivot || !position) return;
    float left = ((float *)unity.object_unbox(offset))[0];
    SetProperty(rect, "set_anchorMin", (float[]){0, a[1]});
    SetProperty(rect, "set_anchorMax", (float[]){0, b[1]});
    SetProperty(rect, "set_pivot", (float[]){0, ((float *)unity.object_unbox(pivot))[1]});
    SetProperty(rect, "set_anchoredPosition", (float[]){left, ((float *)unity.object_unbox(position))[1]});
    SetProperty(rect, "set_sizeDelta", (float[]){targetWidth, delta[1]});
}

static void FitChoiceText(Object *text) {
    bool off = false;
    SetProperty(text, "set_enableWordWrapping", &off);
    Object *ellipsis = UnityNamedEnum(FindClass("TMPro", "TextOverflowModes"), "Ellipsis");
    if (ellipsis) SetProperty(text, "set_overflowMode", unity.object_unbox(ellipsis));
    float fontSize = SettingsFloat(text, "get_fontSize");
    if (fontSize > 10.f) {
        bool on = true;
        float minimum = fontSize * .72f;
        SetProperty(text, "set_enableAutoSizing", &on);
        SetProperty(text, "set_fontSizeMax", &fontSize);
        SetProperty(text, "set_fontSizeMin", &minimum);
    }
}

static Object *ConfigureChoice(Object *root, Object *donorRoot, int row, int index, ChoiceGeometry geometry) {
    Object *choice = [UnityComponentsInChildren(root, FindClass("TMPro", "TMP_Dropdown")) firstObject].pointerValue;
    Object *caption = Get(choice, "get_captionText"), *item = Get(choice, "get_itemText");
    Object *template = Get(choice, "get_template"), *old = Get(choice, "get_onValueChanged");
    if (!caption || !item || !template || !old || !SettingsChildOf(root, template) ||
        !SettingsChildOf(root, Get(caption, "get_transform")) ||
        !SettingsChildOf(template, Get(item, "get_transform"))) return NULL;
    StripSettingsLocalization(root);
    Object *choiceTransform = Get(choice, "get_transform");
    if (!SettingsChildOf(root, choiceTransform)) return NULL;
    ClassInfo *text = FindClass("TMPro", "TMP_Text");
    Object *source = [UnityComponentsInChildren(donorRoot, text) firstObject].pointerValue;
    Object *label = ChoiceTitle(root, choiceTransform);
    if (!label) {
        Object *original = Get(source, "get_transform");
        if (!original || original == donorRoot) return NULL;
        Object *copy = UnityCloneInactiveTransform(original, root);
        if (!copy) return NULL;
        StripSettingsLocalization(copy);
        label = [UnityComponentsInChildren(copy, text) firstObject].pointerValue;
    }
    Object *title = Get(label, "get_transform");
    Object *font = Get(source, "get_font") ?: Get(label, "get_font");
    if (!title || !font) return NULL;
    if (geometry.stacked) {
        float targetWidth = BPPDropdownWidth(geometry.controlWidth, geometry.sectionWidth);
        PreserveChoiceWidth(choiceTransform, targetWidth);
        SetProperty(label, "set_text", unity.string_new(ExtraLabel(row, YES).UTF8String));
        Object *style = Get(label, "get_fontStyle");
        if (style) {
            uint32_t flags = *(const uint32_t *)unity.object_unbox(style) & ~16u;
            SetProperty(label, "set_fontStyle", &flags);
        }
    } else {
        UnityDestroyImmediate(SettingsComponent(root, "ContentSizeFitter", NO));
        UnityDestroyImmediate(SettingsComponent(root, "HorizontalLayoutGroup", NO));
        UnityDestroyImmediate(SettingsComponent(root, "VerticalLayoutGroup", NO));

        if (!PositionStackedControl(root, title, YES) ||
            !PositionStackedControl(root, choiceTransform, NO)) return NULL;

        // Hide leftover wrappers and duplicate titles without touching the dropdown template.
        bool off = false;
        int count = BoxedInteger(Get(root, "get_childCount")).intValue;
        for (int i = 0; i < count; ++i) {
            Object *child = Call(Method(unity.object_get_class(root), "GetChild", 1), root, (void *[]){&i}, NULL);
            if (child != title && child != choiceTransform)
                SetProperty(Get(child, "get_gameObject"), "SetActive", &off);
        }
        SettingsLabels(title, ExtraLabel(row, YES));
        int alignment = 4097, overflow = 0;
        SetProperty(label, "set_alignment", &alignment);
        SetProperty(label, "set_enableWordWrapping", &off);
        SetProperty(label, "set_overflowMode", &overflow);
        SetProperty(label, "set_font", font);
    }
    SetProperty(caption, "set_font", font);
    SetProperty(item, "set_font", font);
    if (Get(caption, "get_font") != font || Get(item, "get_font") != font) return NULL;
    FitChoiceText(caption);
    FitChoiceText(item);
    bool enabled = true;
    SetProperty(choice, "set_interactable", &enabled);
    if (!UnityDropdownOptions(choice, BPPChoiceOptions(row, PreviewLanguage()))) return NULL;
    if (!SelectChoice(choice, index)) return NULL;
    return choice;
}

@implementation PreviewSettings {
    GCHandle _section;
    GCHandle _versionRow;
    NSString *_versionText;
    GCHandle _navigation;
    GCHandle _setting;
    GCHandle _combatSetting;
    GCHandle _perfHudSetting;
    GCHandle _extra[BPPExtraCount], _modeRow, _sizeRow, _rankRow, _dockRow, _scaleRow;
    BOOL _extraState[BPPExtraCount], _dropdown[BPPExtraCount];
    int _choiceIndex[BPPExtraCount];
    GCHandle _hapticsSetting;
    BOOL _previousHapticsSetting;
    GCHandle _latencySetting;
    BOOL _previousLatencySetting;
    GCHandle _skillSetting;
    BOOL _previousSkillSetting;
    GCHandle _debugSetting;
    GCHandle _exportButton, _exportRow;
    BPPDiagnosticPhase _exportPhase;
    BOOL _previousDebugSetting;
    BOOL _sectionVisible;
    BPPToggleHitCache _hitRows[8 + BPPExtraCount];
    float _donorHeight;
    GCHandle _replayRecordingSetting;
    GCHandle _scroll;
    GCHandle _navigationBackground;
    BOOL _selected;
    BOOL _nativeNavigation;
    BOOL _previousSetting;
    BOOL _previousCombatSetting;
    BOOL _previousPerfHudSetting;
    BOOL _previousReplayRecordingSetting;
    BOOL _reportedStatus;
}

- (void)record:(NSString *)status {
    if (!BPPDebugLogIsEnabled()) return;
    _reportedStatus = YES;
    BPPDebugLog(@"settings", status);
}

- (void)clearHandles {
    GCHandle *handles[] = {&_versionRow, &_extra[0], &_extra[1], &_extra[2], &_extra[3], &_extra[4], &_extra[BPPModeRow], &_extra[BPPSizeRow], &_modeRow, &_sizeRow, &_rankRow, &_dockRow, &_scaleRow, &_section, &_navigation, &_setting, &_combatSetting, &_perfHudSetting, &_replayRecordingSetting, &_debugSetting, &_exportButton, &_exportRow, &_skillSetting, &_hapticsSetting, &_latencySetting, &_scroll, &_navigationBackground};
    for (size_t i = 0; i < sizeof(handles) / sizeof(handles[0]); i++) {
        if (*handles[i]) unity.gchandle_free(*handles[i]);
        *handles[i] = 0;
    }
    memset(_hitRows, 0, sizeof(_hitRows));
    _versionText = nil;
    _selected = NO;
    _sectionVisible = NO;
    _nativeNavigation = NO;
}

- (void)dealloc { [self clearHandles]; }

- (void)prepareManualNavigation:(Object *)nav toggle:(Object *)toggle {
    Object *background = [UnityComponentsInChildren(SettingsFindTransform(nav, "Btn_Bg"), FindClass("UnityEngine.UI", "Image")) firstObject].pointerValue;
    Object *label = [UnityComponentsInChildren(SettingsFindTransform(nav, "Btn_Label"), FindClass("TMPro", "TextMeshProUGUI")) firstObject].pointerValue;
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

- (void)syncToggleHitAreas:(Object *)section force:(BOOL)force {
    GCHandle toggles[] = {_setting, _combatSetting, _perfHudSetting, _replayRecordingSetting,
                          _debugSetting, _skillSetting, _hapticsSetting, _latencySetting};
    _Static_assert(sizeof(_hitRows) / sizeof(_hitRows[0]) == sizeof(toggles) / sizeof(toggles[0]) + BPPExtraCount,
                   "Each settings row needs a geometry cache slot");
    const size_t fixed = sizeof(toggles) / sizeof(toggles[0]);
    for (size_t i = 0; i < fixed + BPPExtraCount; i++) {
        if (i >= fixed && _dropdown[i - fixed]) continue;
        GCHandle handle = i < fixed ? toggles[i] : _extra[i - fixed];
        Object *control = handle ? Get(unity.gchandle_get_target(handle), "get_transform") : NULL;
        Object *row = SettingsChildOf(section, control);
        if (!row) continue;
        BPPToggleHitCache current = SettingsToggleGeometry(row, control);
        if (!force && BPPToggleHitMatches(_hitRows[i], current)) continue;
        _hitRows[i] = SettingsToggleHitArea(row, control, current) ? current : (BPPToggleHitCache){0};
    }
}

- (void)rebuildSection:(Object *)section content:(Object *)content {
    const MethodInfo *rebuild = Method(FindClass("UnityEngine.UI", "LayoutRebuilder"), "ForceRebuildLayoutImmediate", 1);
    Call(rebuild, NULL, (void *[]){section}, NULL);
    if (content) Call(rebuild, NULL, (void *[]){content}, NULL);
    [self syncToggleHitAreas:section force:YES];
    if (!BPPDebugLogIsEnabled()) return;
    Object *group = SettingsComponent(section, "VerticalLayoutGroup", NO);
    Object *row = SettingsChildOf(section, Get(unity.gchandle_get_target(_setting), "get_transform"));
    [self record:[NSString stringWithFormat:@"mounted=1 native=%d spacing=%.1f donorH=%.1f rowH=%.1f sectionH=%.1f",
        _nativeNavigation, SettingsFloat(group, "get_spacing"), _donorHeight, SettingsHeight(row), SettingsHeight(section)]];
}

// Unity frame thread only. The delegate and UIKit completions only change session state.
- (void)syncExportButton:(BOOL)reopened {
    if (!_exportButton) return;
    NSString *sha8 = nil;
    BPPDiagnosticPhase phase = BPPDiagnosticProgress(reopened, &sha8);
    if (!reopened && _exportPhase == phase) return;
    _exportPhase = phase;
    bool enabled = phase != BPPDiagnosticPacking && phase != BPPDiagnosticSharing;
    SetProperty(unity.gchandle_get_target(_exportButton), "set_interactable", &enabled);
    NSString *title = ExportButtonTitle(phase, sha8, PreviewLanguage().lowercaseString);
    SettingsLabels(unity.gchandle_get_target(_exportRow), title);
}

- (void)syncVersionRow {
    if (!_versionRow) return;
    NSString *text = BPPVersionCheckSettingsSummary(PreviewLanguage());
    if ([_versionText isEqualToString:text]) return;
    Object *versionRow = unity.gchandle_get_target(_versionRow);
    if (!versionRow) return;
    SettingsLabels(versionRow, text);
    _versionText = text;
}

- (void)installInDialog:(Object *)dialog {
    ClassInfo *toggleType = FindClass("UnityEngine.UI", "Toggle");
    ClassInfo *spyType = FindClass("TheBazaar.UI.Components", "ScrollSpyController");
    Object *spy = [UnityComponentsInChildren(dialog, spyType) firstObject].pointerValue;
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
        if (BPPDebugLogIsEnabled()) [self record:[NSString stringWithFormat:@"settings-donor-missing section=%d nav=%d row=%d",
            supportSection != NULL, navigation != NULL, donorSection != NULL && donorSection != donorRoot]];
        return;
    }
    while (Get(donorRoot, "get_parent") != donorSection) {
        Object *parent = Get(donorRoot, "get_parent");
        if (UnityComponentsInChildren(parent, FindClass("UnityEngine.UI", "Selectable")).count != 1) break;
        donorRoot = parent;
    }
    Object *buttonDonor = SettingsButtonDonor(supportSection);
    Object *section = UnityCloneInactiveTransform(supportSection, content);
    Object *nav = UnityCloneInactiveTransform(navigation, Get(navigation, "get_parent"));
    Object *navToggle = [UnityComponentsInChildren(nav, toggleType) firstObject].pointerValue;
    Object *header = SettingsFindTransform(section, "Label_Support");
    if (section && header) {
        int32_t count = BoxedInteger(Get(section, "get_childCount")).intValue;
        for (int32_t i = count - 1; i >= 0; i--) {
            void *args[] = {&i};
            Object *child = Call(Method(unity.object_get_class(section), "GetChild", 1), section, args, NULL);
            if (child != header) UnityDestroyImmediate(Get(child, "get_gameObject"));
        }
    }
    Object *row = header && navToggle ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *versionRow = header && row ? UnityCloneInactiveTransform(header, section) : NULL;
    Object *toggle = [UnityComponentsInChildren(row, toggleType) firstObject].pointerValue;
    Object *combatRow = row ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *combatToggle = [UnityComponentsInChildren(combatRow, toggleType) firstObject].pointerValue;
    Object *perfHudRow = combatRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *perfHudToggle = [UnityComponentsInChildren(perfHudRow, toggleType) firstObject].pointerValue;
    Object *replayRow = perfHudRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *replayToggle = [UnityComponentsInChildren(replayRow, toggleType) firstObject].pointerValue;
    Object *debugRow = replayRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *debugToggle = [UnityComponentsInChildren(debugRow, toggleType) firstObject].pointerValue;
    Object *exportRow = debugRow && buttonDonor ? UnityCloneInactiveTransform(buttonDonor, section) : NULL;
    Object *skillRow = debugRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *skillToggle = [UnityComponentsInChildren(skillRow, toggleType) firstObject].pointerValue;
    Object *latencyRow = skillRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *latencyToggle = [UnityComponentsInChildren(latencyRow, toggleType) firstObject].pointerValue;
    Object *hapticsRow = latencyRow ? UnityCloneInactiveTransform(donorRoot, section) : NULL;
    Object *hapticsToggle = [UnityComponentsInChildren(hapticsRow, toggleType) firstObject].pointerValue;
    _previousHapticsSetting = BPPHapticsPreference(NSUserDefaults.standardUserDefaults);
    _previousLatencySetting = BPPLatencyPreference(NSUserDefaults.standardUserDefaults);
    _previousSkillSetting = BPPRunSkillPreference(NSUserDefaults.standardUserDefaults);
    _previousDebugSetting = BPPDebugLogIsEnabled();
    _previousReplayRecordingSetting = NRIsRecordingEnabled();
    _previousSetting = EnchantAlways();
    _previousCombatSetting = BPPCombatStatusIsEnabled();
    _previousPerfHudSetting = BPPDebugPerfHUDIsEnabled();
    NSString *navigationFailure = SettingsResetToggle(navToggle, false);
    NSString *settingFailure = SettingsResetToggle(toggle, _previousSetting);
    NSString *combatFailure = SettingsResetToggle(combatToggle, _previousCombatSetting);
    NSString *perfHudFailure = SettingsResetToggle(perfHudToggle, _previousPerfHudSetting);
    NSString *replayFailure = SettingsResetToggle(replayToggle, _previousReplayRecordingSetting);
    NSString *debugFailure = SettingsResetToggle(debugToggle, _previousDebugSetting);
    if (!settingFailure) settingFailure = SettingsResetToggle(skillToggle, _previousSkillSetting);
    if (!settingFailure) settingFailure = SettingsResetToggle(hapticsToggle, _previousHapticsSetting);
    if (!settingFailure) settingFailure = SettingsResetToggle(latencyToggle, _previousLatencySetting);
    Object *extraRows[BPPExtraCount] = {}, *extraControls[BPPExtraCount] = {};
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    _extraState[BPPModeRow] = ChoiceIndex(BPPModeRow) != 0;
    _extraState[BPPSizeRow] = ChoiceIndex(BPPSizeRow) != 0;
    _extraState[4] = ChoiceIndex(4) != 0;
    _extraState[3] = BPPTooltipPreset() != BPPTooltipAuto;
    _extraState[0] = [defaults boolForKey:BPPNames];
    _extraState[1] = BPPFramesPreference(defaults);
    _extraState[2] = ScalePercent([defaults integerForKey:BPPScale]) != 100;
    ChoiceGeometry geometry = {0};
    Object *choiceDonor = ChoiceDonor(content, &geometry);
    for (int i = 0; i < BPPExtraCount && !settingFailure; i++) {
        if (i >= 2) {
            _choiceIndex[i] = ChoiceIndex(i);
            Object *clone = CloneChoiceRow(choiceDonor, donorRoot, section);
            Object *choice = clone ? ConfigureChoice(clone, donorRoot, i, _choiceIndex[i], geometry) : NULL;
            _dropdown[i] = choice != NULL;
            if (choice) {
                extraRows[i] = clone;
                extraControls[i] = choice;
                continue;
            }
            if (clone) UnityDestroyImmediate(Get(clone, "get_gameObject"));
            if (BPPDebugLogIsEnabled()) BPPDebugLog(@"settings", choiceDonor ? @"dropdown=setup-fallback" : @"dropdown=no-donor");
        }
        extraRows[i] = UnityCloneInactiveTransform(donorRoot, section);
        extraControls[i] = [UnityComponentsInChildren(extraRows[i], toggleType) firstObject].pointerValue;
        settingFailure = SettingsResetToggle(extraControls[i], _extraState[i]);
        if (!settingFailure) SettingsLabels(extraRows[i], ExtraLabel(i, NO));
    }
    if (navigationFailure || settingFailure || combatFailure || perfHudFailure || replayFailure || debugFailure) {
        if (BPPDebugLogIsEnabled()) [self record:[NSString stringWithFormat:
            @"toggle-failure nav=%d row=%d combat=%d perf=%d replay=%d debug=%d", navigationFailure != nil,
            settingFailure != nil, combatFailure != nil, perfHudFailure != nil, replayFailure != nil, debugFailure != nil]];
        UnityDestroyImmediate(Get(nav, "get_gameObject"));
        UnityDestroyImmediate(Get(section, "get_gameObject"));
        return;
    }
    SettingsLabels(header, @"BazaarPlusPlus");
    if (versionRow) {
        ClassInfo *tmp = FindClass("TMPro", "TextMeshProUGUI");
        NSArray<NSValue *> *labels = UnityComponentsInChildren(versionRow, tmp);
        if (labels.count) _versionRow = unity.gchandle_new(versionRow, false);
        if (_versionRow) {
            SettingsMoveBefore(versionRow, row);
            [self syncVersionRow];
            ClassInfo *alignment = FindClass("TMPro", "VerticalAlignmentOptions");
            int32_t top = 256;
            Object *title = [UnityComponentsInChildren(header, tmp) firstObject].pointerValue;
            float headerFontSize = SettingsFloat(title, "get_fontSize");
            float compact = fmaxf(headerFontSize * 1.15f, 36.f);
            if (isfinite(headerFontSize) && headerFontSize > 0 && SettingsNaturalHeight(header) > compact) {
                Object *delta = Get(header, "get_sizeDelta");
                if (delta) {
                    float dimensions[] = {((const float *)unity.object_unbox(delta))[0], compact};
                    SetProperty(header, "set_sizeDelta", dimensions);
                }
                Object *layout = SettingsComponent(header, "LayoutElement", NO) ?:
                    SettingsComponent(header, "LayoutElement", YES);
                SetProperty(layout, "set_minHeight", &compact);
                SetProperty(layout, "set_preferredHeight", &compact);
                VersionLabelProperty(title, "set_verticalAlignment", alignment, &top);
            }
            Object *rowLabel = [UnityComponentsInChildren(row, tmp) firstObject].pointerValue;
            float rowFontSize = SettingsFloat(rowLabel, "get_fontSize");
            float size = fmaxf(rowFontSize * 0.88f, 14.f);
            bool wrap = true;
            for (NSValue *entry in labels) {
                if (isfinite(rowFontSize) && rowFontSize > 0)
                    VersionLabelProperty(entry.pointerValue, "set_fontSize", FindClass("System", "Single"), &size);
                VersionLabelProperty(entry.pointerValue, "set_enableWordWrapping", FindClass("System", "Boolean"), &wrap);
                VersionLabelProperty(entry.pointerValue, "set_verticalAlignment", alignment, &top);
                TightenVersionMargin(entry.pointerValue);
            }
        } else {
            UnityDestroyImmediate(Get(versionRow, "get_gameObject"));
            versionRow = NULL;
        }
    }
    SettingsLabels(nav, @"BazaarPlusPlus");
    NSString *language = PreviewLanguage().lowercaseString;
    SettingsLabels(row, [language hasPrefix:@"zh-t"] ? @"物品詳情預設展開附魔預覽" :
        !language.length || [language hasPrefix:@"zh"] ? @"物品详情默认展开附魔预览" : @"Show enchant previews by default");
    SettingsLabels(combatRow, [language hasPrefix:@"zh-t"] ? @"戰鬥計時與變速欄（暫停/減速）" :
        !language.length || [language hasPrefix:@"zh"] ? @"战斗计时与变速栏（暂停/减速）" : @"Combat status");
    SettingsLabels(perfHudRow, [language hasPrefix:@"zh-t"] ? @"顯示幀率與記憶體監控浮窗" :
        !language.length || [language hasPrefix:@"zh"] ? @"显示帧率与内存监控浮窗" : @"Performance overlay");
    SettingsLabels(replayRow, [language hasPrefix:@"zh-t"] ? @"自動儲存 PvP 戰鬥回放" :
        !language.length || [language hasPrefix:@"zh"] ? @"自动保存 PvP 战斗回放" : @"Record combat replays");
    SettingsLabels(debugRow, [language hasPrefix:@"zh-t"] ? @"診斷除錯日誌" :
        !language.length || [language hasPrefix:@"zh"] ? @"诊断调试日志" : @"Diagnostic debug log");
    SettingsLabels(skillRow, [language hasPrefix:@"zh-t"] ? @"技能本局收益" :
        !language.length || [language hasPrefix:@"zh"] ? @"技能本局收益" : @"Skill gains this run");
    SettingsLabels(latencyRow, [language hasPrefix:@"zh-t"] || [language hasPrefix:@"zh-hant"] ||
        [language hasPrefix:@"zh-hk"] ? @"網路延遲" :
        !language.length || [language hasPrefix:@"zh"] ? @"网络延迟" : @"Network latency");
    SettingsLabels(hapticsRow, [language hasPrefix:@"zh-t"] || [language hasPrefix:@"zh-hant"] ||
        [language hasPrefix:@"zh-hk"] ? @"觸覺震動" :
        !language.length || [language hasPrefix:@"zh"] ? @"触觉震动" : @"Haptic feedback");
    _hapticsSetting = unity.gchandle_new(hapticsToggle, false);
    _latencySetting = unity.gchandle_new(latencyToggle, false);
    _skillSetting = unity.gchandle_new(skillToggle, false);
    _debugSetting = unity.gchandle_new(debugToggle, false);
    Object *exportButton = exportRow ? BindExportButton(exportRow) : NULL;
    if (exportButton) {
        _exportButton = unity.gchandle_new(exportButton, false);
        _exportRow = unity.gchandle_new(exportRow, false);
        [self syncExportButton:YES]; // Also strips localization before activation.
    } else {
        BPPDebugLog(@"settings", buttonDonor ? @"export=bind-failed" : @"export=no-button-donor");
        if (exportRow) UnityDestroyImmediate(Get(exportRow, "get_gameObject"));
        exportRow = NULL;
    }
    Object *rows[] = {versionRow, row, combatRow, perfHudRow, replayRow, debugRow, exportRow, skillRow, latencyRow, hapticsRow, extraRows[0], extraRows[1], extraRows[2], extraRows[3], extraRows[4],
                      extraRows[BPPModeRow], extraRows[BPPSizeRow]};
    _modeRow = unity.gchandle_new(extraRows[BPPModeRow], false);
    _sizeRow = unity.gchandle_new(extraRows[BPPSizeRow], false);
    _rankRow = unity.gchandle_new(extraRows[4], false);
    for (int i = 0; i < BPPExtraCount; i++) _extra[i] = unity.gchandle_new(extraControls[i], false);
    _dockRow = unity.gchandle_new(extraRows[3], false);
    _scaleRow = unity.gchandle_new(extraRows[2], false);
    Object *choiceSection = choiceDonor ? SettingsChildOf(content, choiceDonor) : NULL;
    _donorHeight = SettingsLayout(donorRoot, donorSection, choiceDonor, choiceSection, section, rows,
                                  sizeof(rows) / sizeof(rows[0]), geometry, versionRow, exportRow,
                                  exportRow ? SettingsNaturalHeight(buttonDonor) : 0);
    _replayRecordingSetting = unity.gchandle_new(replayToggle, false);
    _section = unity.gchandle_new(section, false);
    _navigation = unity.gchandle_new(navToggle, false);
    _setting = unity.gchandle_new(toggle, false);
    _combatSetting = unity.gchandle_new(combatToggle, false);
    _perfHudSetting = unity.gchandle_new(perfHudToggle, false);
    _scroll = unity.gchandle_new(scroll, false);
    Object *mobileSection = SettingsFindTransform(content, "Sec_Mobile");
    Object *mobileNavigation = SettingsFindTransform(Get(nav, "get_parent"), "Btn_Mobile");
    SettingsMoveBefore(nav, mobileNavigation);
    SettingsMoveBefore(section, mobileSection);
    bool active = true;
    Object *divider = UnityCloneInactiveTransform(SettingsFindTransform(content, "Divider_3"), content);
    if (divider) {
        SettingsMoveBefore(divider, mobileSection);
        SetProperty(Get(divider, "get_gameObject"), "SetActive", &active);
    }
    SetProperty(Get(section, "get_gameObject"), "SetActive", &active);
    SetProperty(Get(nav, "get_gameObject"), "SetActive", &active);
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++)
        if (rows[i]) SetProperty(Get(rows[i], "get_gameObject"), "SetActive", &active);

    NSString *navigationIssue = SettingsInsertSection(spy, nav, section, mobileSection);
    _nativeNavigation = !navigationIssue;
    if (navigationIssue) [self prepareManualNavigation:nav toggle:navToggle];
    [self rebuildSection:section content:content];
    if (!BPPDebugLogIsEnabled()) return;
    for (int i = 2; i < BPPExtraCount; ++i) {
        if (!_dropdown[i]) continue;
        Object *rect = Get(extraControls[i], "get_transform");
        BPPDebugLog(@"settings", [NSString stringWithFormat:@"dropdown=ready row=%d donorH=%.1f rowH=%.1f choiceH=%.1f donorW=%.1f sectionW=%.1f choiceW=%.1f spacing=%.1f groupSpacing=%.1f",
            i, geometry.row, SettingsHeight(extraRows[i]), SettingsHeight(rect),
            geometry.controlWidth, geometry.sectionWidth, SettingsWidth(rect),
            SettingsFloat(SettingsComponent(section, "VerticalLayoutGroup", NO), "get_spacing"),
            SettingsFloat(SettingsComponent(Get(extraRows[i], "get_parent"), "VerticalLayoutGroup", NO), "get_spacing")]);
    }
}

- (void)pollExtras {
    if (!_sectionVisible) return;
    [self syncExportButton:NO];
    for (int i = 0; i < BPPExtraCount; i++) {
        Object *control = _extra[i] ? unity.gchandle_get_target(_extra[i]) : NULL;
        if (_dropdown[i]) {
            NSNumber *selected = BoxedInteger(Get(control, "get_value"));
            if (!selected) continue;
            int index = selected.intValue, stored = ChoiceIndex(i);
            int value = BPPChoiceValue(i, index);
            if (value < 0 || (index == _choiceIndex[i] && stored != index)) {
                if (SelectChoice(control, stored)) _choiceIndex[i] = stored;
            } else if (index != _choiceIndex[i]) {
                if (i == 2) [NSUserDefaults.standardUserDefaults setInteger:value forKey:BPPScale];
                else if (i == 4) BPPRankDisplaySetMode(value);
                else if (i == BPPModeRow || i == BPPSizeRow)
                    [NSUserDefaults.standardUserDefaults setInteger:value forKey:i == BPPModeRow ? BPPFrameMode : BPPPreviewSize];
                else BPPSetTooltipPreset((BPPTooltipPositionPreset)value);
                _choiceIndex[i] = index;
            }
            continue;
        }
        Object *value = Get(control, "get_isOn");
        if (!value || BoxedTrue(value) == _extraState[i]) continue;
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if (i >= 4) {
            int next = (ChoiceIndex(i) + 1) % BPPChoiceOptions(i, PreviewLanguage()).count;
            GCHandle row = i == 4 ? _rankRow : i == BPPModeRow ? _modeRow : _sizeRow;
            if (i == 4) BPPRankDisplaySetMode(next);
            else [defaults setInteger:BPPChoiceValue(i, next) forKey:i == BPPModeRow ? BPPFrameMode : BPPPreviewSize];
            bool on = next != 0;
            SetProperty(control, "SetIsOnWithoutNotify", &on);
            SettingsLabels(unity.gchandle_get_target(row), ExtraLabel(i, NO));
            _extraState[i] = on;
        } else if (i == 3) {
            bool on = BPPCycleTooltipPreset() != BPPTooltipAuto;
            SetProperty(control, "SetIsOnWithoutNotify", &on);
            SettingsLabels(unity.gchandle_get_target(_dockRow), ExtraLabel(i, NO));
            _extraState[i] = on;
        } else if (i == 2) {
            int percent = NextScale([defaults integerForKey:BPPScale]);
            [defaults setInteger:percent forKey:BPPScale];
            bool on = percent != 100;
            SetProperty(control, "SetIsOnWithoutNotify", &on);
            SettingsLabels(unity.gchandle_get_target(_scaleRow), ExtraLabel(i, NO));
            _extraState[i] = on;
        } else {
            _extraState[i] = BoxedTrue(value);
            [defaults setBool:_extraState[i] forKey:i ? BPPFrames : BPPNames];
        }
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"settings", [NSString stringWithFormat:@"extra=%d enabled=%d", i, _extraState[i]]);
    }
}

- (void)updateWithSnapshot:(GameFrameSnapshot *)snapshot coordinator:(GameFrameCoordinator *)coordinator {
    Object *section = _section ? unity.gchandle_get_target(_section) : NULL;
    Object *sectionObject = Get(section, "get_gameObject");
    if (!sectionObject) {
        [self clearHandles];
        if (![coordinator shouldScanSettingsWithMounted:NO now:snapshot.now
                                       hasPopupManager:snapshot.hasPopupManager
                                        isSettingsOpen:snapshot.isSettingsOpen]) {
            return;
        }
        if (!_reportedStatus && BPPDebugLogIsEnabled()) [self record:@"waiting-for-native-settings"];
        ClassInfo *dialogType = FindClassIn3("", "TheBazaar", "TheBazaar.UIScripts", "OptionsDialogController");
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
    if (!BoxedTrue(Get(sectionObject, "get_activeInHierarchy"))) {
        _sectionVisible = NO;
        return;
    }
    Object *debugToggle = _debugSetting ? unity.gchandle_get_target(_debugSetting) : NULL;
    [self syncVersionRow]; // Visible low-frequency pass, including reopen and async lookup completion.
    if (!_sectionVisible) {
        _sectionVisible = YES;
        [self syncExportButton:YES];
        _previousDebugSetting = BPPDebugLogIsEnabled();
        bool debugOn = _previousDebugSetting;
        SetProperty(debugToggle, "SetIsOnWithoutNotify", &debugOn);
        [self rebuildSection:section content:Get(section, "get_parent")];
    } else {
        [self syncToggleHitAreas:section force:NO];
    }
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
    Object *perfHudToggle = _perfHudSetting ? unity.gchandle_get_target(_perfHudSetting) : NULL;
    if (perfHudToggle) {
        BOOL perfHudOn = BoxedTrue(Get(perfHudToggle, "get_isOn"));
        if (perfHudOn != _previousPerfHudSetting) {
            _previousPerfHudSetting = perfHudOn;
            BPPDebugPerfHUDSetEnabled(perfHudOn);
        }
    }
    Object *hapticsToggle = _hapticsSetting ? unity.gchandle_get_target(_hapticsSetting) : NULL;
    Object *hapticsValue = Get(hapticsToggle, "get_isOn");
    if (UnityIsClass(hapticsValue, "Boolean") && BoxedTrue(hapticsValue) != _previousHapticsSetting) {
        _previousHapticsSetting = BoxedTrue(hapticsValue);
        [NSUserDefaults.standardUserDefaults setBool:_previousHapticsSetting forKey:BPPHapticsKey];
        BPPHapticsSetEnabled(_previousHapticsSetting);
    }
    Object *latencyToggle = _latencySetting ? unity.gchandle_get_target(_latencySetting) : NULL;
    Object *latencyValue = latencyToggle ? Get(latencyToggle, "get_isOn") : NULL;
    if (UnityIsClass(latencyValue, "Boolean") && BoxedTrue(latencyValue) != _previousLatencySetting) {
        _previousLatencySetting = BoxedTrue(latencyValue);
        [NSUserDefaults.standardUserDefaults setBool:_previousLatencySetting forKey:BPPNetworkLatencyKey];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPNetworkLatencyKey object:nil];
    }
    Object *skillToggle = _skillSetting ? unity.gchandle_get_target(_skillSetting) : NULL;
    if (skillToggle) {
        BOOL enabled = BoxedTrue(Get(skillToggle, "get_isOn"));
        if (enabled != _previousSkillSetting) {
            _previousSkillSetting = enabled;
            [NSUserDefaults.standardUserDefaults setBool:enabled forKey:EnableRunSkillImpact];
        }
    }
    if (debugToggle) {
        BOOL enabled = BoxedTrue(Get(debugToggle, "get_isOn"));
        if (enabled != _previousDebugSetting) {
            _previousDebugSetting = enabled;
            BPPDebugLogSetEnabled(enabled);
        }
    }
    Object *replayToggle = _replayRecordingSetting ? unity.gchandle_get_target(_replayRecordingSetting) : NULL;
    if (replayToggle) {
        BOOL enabled = BoxedTrue(Get(replayToggle, "get_isOn"));
        if (enabled != _previousReplayRecordingSetting) {
            _previousReplayRecordingSetting = enabled;
            NRSetRecordingEnabled(enabled);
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
            int32_t version = 0;
            UnityFieldInt32(attributes, "_version", &version);
            [cards addObject:@[
                ItemInstanceID(card) ?: [NSString stringWithFormat:@"%p", card],
                EnumName(Get(card, "get_Tier")) ?: @"",
                EnumName(Get(card, "get_Enchantment")) ?: @"",
                ManagedString(socket) ?: TemplateID(socket) ?: BoxedInteger(socket) ?: @"",
                @((uintptr_t)attributes), @(version)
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
@property(nonatomic) BOOL enchantmentBackground;
@property(nonatomic) NSArray *enchantmentInventory;
@property(nonatomic) NSTimeInterval inventoryCheckedAt;
- (void)updateWithSnapshot:(GameFrameSnapshot *)snapshot
               coordinator:(GameFrameCoordinator *)coordinator
                controller:(Object *)controller
                    worker:(WKWebView *)worker;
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
    self.enchantmentBackground = NO;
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
    NSDictionary *colors = [self.scene[@"colors"] copy];
    BOOL hasCandidates = self.enchantmentNames != nil;
    NSUInteger generation = self.enchantmentGeneration;
    [self.enchantmentTimer invalidate];
    self.enchantmentTimer = nil;
    dispatch_async(self.enchantmentQueue, ^{
        NSString *text = hasCandidates ? FormatEnchantmentRows(rows, colors) : @"暂时无法读取附魔效果";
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
    NSArray *allowed = ownItem ? (self.scene[@"enchantments"] ?: @[]) : @[];
    return @{@"card": EnchantmentSnapshot(card), @"enchantments": allowed};
}

- (void)prepareEnchantment:(NSDictionary *)key card:(Object *)card template:(Object *)template background:(BOOL)background {
    if (!card || !template || [self.enchantmentJob isEqual:key]) return;
    [self cancelEnchantmentJob];
    self.enchantmentCard = unity.gchandle_new(card, false);
    if (!self.enchantmentCard) return;
    self.enchantmentJob = key;
    self.enchantmentBackground = background;
    self.enchantmentNames = EnchantmentCandidates(card, template);
    NSArray<NSString *> *allowed = key[@"enchantments"];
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
    NSTimeInterval interval = background ? (1.0 / 15.0) : (1.0 / 30.0);
    self.enchantmentTimer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
        [previews advanceEnchantmentJob];
    }];
}

- (void)prepareInventoryEnchantments:(Object *)player data:(ClassInfo *)data currentState:(Object *)currentState {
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
            [self prepareEnchantment:key card:card template:ItemTemplate(data, card) background:YES];
            if (self.enchantmentJob) return;
        }
    }
    ClassInfo *stringType = FindClass("System", "String");
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (!lookup || !(unity.method_get_flags(lookup, NULL) & 0x10)) return;
    Object *selection = Get(currentState, "get_SelectionSet");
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
        [self prepareEnchantment:key card:card template:ItemTemplate(data, card) background:YES];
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
    Object *cardController = LookupCardController(data, card);
    BOOL active = NO;
    if (!cardController || !UnityFieldBool(cardController, "_isInUpgradePreview", &active)) {
        self.upgradeText = @"暂时无法显示升级效果";
        return;
    }
    self.previewCardController = unity.gchandle_new(cardController, false);
    if (!self.previewCardController) return;
    if (!active) {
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

- (void)updateWithSnapshot:(GameFrameSnapshot *)snapshot
               coordinator:(GameFrameCoordinator *)coordinator
                controller:(Object *)controller
                    worker:(WKWebView *)worker {
    ClassInfo *data = snapshot.dataClass;
    NSString *role = snapshot.combat ? nil : snapshot.role;
    Object *run = snapshot.run;
    Object *player = snapshot.player;
    NSTimeInterval now = snapshot.now;
    self.intendedController = 0;
    [self resolveScene:ItemPedestalInput(data, role, snapshot.currentState, snapshot.appState) worker:worker run:run];
    BOOL always = EnchantAlways();
    if (self.enchantAlways != always) {
        [self storeSwitches];
        self.enchantAlways = always;
        [self applySceneDefaults];
    }
    BOOL allowBackgroundPrewarm = [coordinator shouldPrewarmEnchantmentsForSnapshot:snapshot
        enchantAlways:always sceneEnchantDefault:[self.scene[@"enchantDefault"] boolValue]];
    BOOL allowUpgradePrewarm = !snapshot.combat && !snapshot.hasPopup && !snapshot.changing;
    if (self.enchantmentBackground && !allowBackgroundPrewarm) [self cancelEnchantmentJob];

    BOOL ready = role && run && player;
    BOOL needsInventoryScan = controller != NULL || allowBackgroundPrewarm ||
        (allowUpgradePrewarm && [self.scene[@"upgradeDefault"] boolValue]);
    if (!ready) self.enchantmentInventory = nil;
    if (ready && needsInventoryScan && (!self.enchantmentInventory || now - self.inventoryCheckedAt >= .5)) {
        self.enchantmentInventory = ItemPreviewInventoryState(player);
        self.inventoryCheckedAt = now;
    }
    NSDictionary *context = ready ? @{@"run": @((uintptr_t)run),
        @"state": @((uintptr_t)snapshot.currentState), @"role": role,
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
            if (allowBackgroundPrewarm) [self prepareInventoryEnchantments:player data:data currentState:snapshot.currentState];
            if (allowUpgradePrewarm) [self prepareInventoryUpgrades:player data:data worker:worker];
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
        if (!self.enchantmentText && (self.enchantShown || (allowBackgroundPrewarm && !self.enchantmentJob)))
            [self prepareEnchantment:key card:card template:template background:!self.enchantShown];
    }
    if (allowBackgroundPrewarm && (!self.enchantShown || self.enchantmentText)) {
        [self prepareInventoryEnchantments:player data:data currentState:snapshot.currentState];
    }
    if (allowUpgradePrewarm) [self prepareInventoryUpgrades:player data:data worker:worker];
    [self present];
    [self.view syncLayoutWithContent];
}
@end

static BOOL IsEventCard(Object *card) {
    if (!card) return NO;
    const char *name = unity.class_get_name(unity.object_get_class(card)) ?: "";
    NSString *type = EnumName(Get(card, "get_Type"));
    return !strcmp(name, "EventEncounterCard") || !strcmp(name, "EncounterStepCard") ||
        [type isEqual:@"EventEncounter"] || [type isEqual:@"EncounterStep"];
}

static NSArray<NSString *> *EventCandidates(ClassInfo *data, Object *state) {
    ClassInfo *stringType = FindClass("System", "String");
    NSArray *entries = CardsIn(Get(state, "get_SelectionSet"), stringType);
    const MethodInfo *lookup = Overload(data, "GetCard", 1, 0, stringType);
    if (lookup && !(unity.method_get_flags(lookup, NULL) & 0x10)) lookup = NULL;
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
@property(nonatomic) NSTimeInterval deadline;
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
@property(nonatomic) BOOL dockHidden;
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
- (void)setDockHidden:(BOOL)hidden {
    if (_dockHidden == hidden) return;
    _dockHidden = hidden;
    float value = hidden ? 0 : _alpha;
    for (NSNumber *mask in _masks)
        SetProperty(unity.gchandle_get_target(mask.unsignedLongLongValue), "set_alpha", &value);
}
- (void)showWithAlpha:(float)alpha {
    if (_alpha == alpha) return;
    _alpha = alpha;
    if (_dockHidden) return;
    for (NSNumber *stored in _masks) {
        SetProperty(unity.gchandle_get_target(stored.unsignedLongLongValue), "set_alpha", &alpha);
    }
}
- (void)dealloc {
    _dockHidden = NO;
    [self showWithAlpha:1];
    for (NSNumber *stored in _masks) {
        GCHandle handle = stored.unsignedLongLongValue;
        UnityDestroyImmediate(unity.gchandle_get_target(handle));
        unity.gchandle_free(handle);
    }
    if (_controller) unity.gchandle_free(_controller);
}
@end

@interface TooltipPresentation : NSObject
@property(nonatomic) int previewPercent;
@property(nonatomic) GCHandle controller;
@property(nonatomic) uintptr_t subject;
@property(nonatomic) uintptr_t request;
@property(nonatomic) uint32_t openingMark;
@property(nonatomic) NSString *subjectIdentity;
@property(nonatomic) NSString *itemIdentity;
@property(nonatomic) BOOL sharesPrimaryItem;
@property(nonatomic) NSTimeInterval waitDeadline;
@property(nonatomic) BOOL nativeOnly;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL level;
@property(nonatomic) uintptr_t passiveSlot;
@property(nonatomic) BOOL slotVisible;
@property(nonatomic) BOOL questBorder;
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
@property(nonatomic) BOOL observedNativeDismissal;
@property(nonatomic) NSTimeInterval deselectUntil;
@property(nonatomic) uintptr_t selectionAppState;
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
        if (BPPTooltipStageEntrance(unity.gchandle_get_target(_controller), rect, -width, offset)) {
            _entranceOffset = offset;
            _lastEntranceX = point[0];
            return;
        }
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
    float value = 0.0f;
    uint32_t bits = 0;
    if (UnityFieldFloat(controller, "_lastNewTooltipShownTime", &value)) {
        memcpy(&bits, &value, sizeof(bits));
    }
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
    int32_t raw = 0;
    if (UnityFieldInt32(source, "_cardState", &raw)) return @(raw);
    Object *value = Field(source, "_cardState");
    NSNumber *number = BoxedInteger(value);
    if (number || !EnumName(value)) return number;
    uint32_t alignment = 0;
    return unity.class_value_size(unity.object_get_class(value), &alignment) == sizeof(int32_t)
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

@interface EncounterTooltip : NSObject
@property(nonatomic) PreviewSettings *previewSettings;
@property(nonatomic) ItemPreviews *itemPreviews;
@property(nonatomic) BOOL hasCanvas;
@property(nonatomic) BOOL reportedNativeFadeHook;
@property(nonatomic) BOOL presenting;
@property(nonatomic) uintptr_t itemController;
@property(nonatomic) uintptr_t itemCard;
@property(nonatomic) uintptr_t lastTooltipParent;
@property(nonatomic) NSTimeInterval retryAt;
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
- (void)onFrame:(GameFrameSnapshot *)snapshot;
- (BOOL)deferFade:(Object *)controller method:(const MethodInfo *)method start:(NativeTooltipFade)start;
@end

static EncounterTooltip *encounterTooltip;

// Read the presentation's requested alpha, independent of dockHidden. Otherwise
// each mask could end up waiting for the other one to release first.
BOOL BPPTooltipWaitingForReveal(Object *controller) {
    NSNumber *key = @((uintptr_t)controller);
    TooltipCanvasGate *gate = encounterTooltip.canvasGates[key];
    return gate.masks.count && !gate.dismissing &&
        (encounterTooltip.presentations[key].waitDeadline || gate.alpha <= .01f);
}

void BPPConcealDockTransition(Object *controller, BOOL hidden) {
    TooltipCanvasGate *gate = encounterTooltip.canvasGates[@((uintptr_t)controller)];
    gate.dockHidden = hidden;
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
            // Replay skips the encounter layout pass, so let Unity present long-press details directly.
            if (NativeReplayPlaybackActive() || ![encounterTooltip deferFade:controller method:method start:start])
                start(controller, method);
        }
        return;
    }
}

static _Atomic(const char *) health = "pending";

const char *BPPTooltipFadeHealthStatus(void) {
    return health;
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
    if (!method || !(unity.method_get_flags(method, NULL) & 0x40)) return NO;
    uint32_t branch = 0;
    const uint8_t *lookup = (const uint8_t *)unity.object_get_virtual_method;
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
    if (entry->method != unity.object_get_virtual_method(controller, method) || !entry->start) return NO;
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

static NSArray<NSNumber *> *CreateTooltipMasks(Object *controller) {
    ClassInfo *canvas = FindClass("UnityEngine", "Canvas");
    ClassInfo *groupType = FindClass("UnityEngine", "CanvasGroup");
    if (!groupType) return @[];
    Object *hider = Get(controller, "get_CanvasHiderComponent");
    NSMutableOrderedSet<NSValue *> *roots = [NSMutableOrderedSet orderedSet];
    [roots addObjectsFromArray:CardsIn(Field(hider, "_canvasReferences"), canvas) ?: @[]];
    [roots addObjectsFromArray:UnityComponentsInChildren(controller, canvas)];
    Object *positioning = Get(controller, "get_PositioningCanvasGroup");
    Object *locked = Get(controller, "get_LockModeCanvasGroup");
    Object *mobileScroll = Get(controller, "get_MobileSecondaryTooltipScrollRect");
    if (positioning) [roots addObject:[NSValue valueWithPointer:positioning]];
    if (locked) [roots addObject:[NSValue valueWithPointer:locked]];
    if (mobileScroll) [roots addObject:[NSValue valueWithPointer:mobileScroll]];
    for (NSValue *entry in UnityComponentsInChildren(controller, groupType)) {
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
        else UnityDestroyImmediate(mask);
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
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(hostDidReset:)
                                                   name:BPPWebHostDidResetNotification
                                                 object:nil];
    }
    return self;
}

- (void)hostDidReset:(NSNotification *)notification {
    [self.inFlight removeAllObjects];
    self.warmQuery = nil;
    self.retryAt = NSProcessInfo.processInfo.systemUptime + 1;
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
        [self record:gate.masks.count ? @"tooltip-mask-primed" : @"tooltip-mask-prime-unavailable"];
    }
    return gate;
}

- (void)record:(NSString *)action {
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"encounter", action);
}

- (void)request:(NSDictionary *)query warm:(BOOL)warm {
    WKWebView *worker = [CoreWebHost sharedHost].encounterWebView;
    if (!worker || [self.inFlight containsObject:query] || [self.previews objectForKey:query] ||
        (warm && (self.warmQuery || self.inFlight.count)) || self.inFlight.count >= 4 ||
        NSProcessInfo.processInfo.systemUptime < self.retryAt) return;
    [self.inFlight addObject:query];
    if (warm) self.warmQuery = query;
    [worker callAsyncJavaScript:@"return await globalThis.encounterTooltipTemplates(query);"
        arguments:@{@"query": query} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id ids, NSError *error) {
            if (worker != [CoreWebHost sharedHost].encounterWebView) return;
            if (error) {
                [self.inFlight removeObject:query];
                if ([self.warmQuery isEqual:query]) self.warmQuery = nil;
                self.retryAt = NSProcessInfo.processInfo.systemUptime + 1;
                [[CoreWebHost sharedHost] reportEncounterBridgeErrorForWebView:worker];
                return;
            }
            NSMutableDictionary *payload = [query mutableCopy];
            if ([ids isKindOfClass:NSArray.class] && [ids count] && [ids count] <= 96)
                payload[@"nativeDescriptions"] = NativeDescriptions(ids);
            [worker callAsyncJavaScript:@"return await globalThis.describeEncounterTooltip(payload);"
                arguments:@{@"payload": payload} inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id text, NSError *failure) {
                    if (worker != [CoreWebHost sharedHost].encounterWebView) return;
                    [self.inFlight removeObject:query];
                    if ([self.warmQuery isEqual:query]) self.warmQuery = nil;
                    if ([text isKindOfClass:NSString.class]) {
                        [self.previews setObject:text forKey:query];
                    } else if (failure) {
                        self.retryAt = NSProcessInfo.processInfo.systemUptime + 1;
                        [[CoreWebHost sharedHost] reportEncounterBridgeErrorForWebView:worker];
                    } else {
                        self.retryAt = NSProcessInfo.processInfo.systemUptime + .8;
                        [self record:@"data-unavailable"];
                    }
                }];
        }];
}

- (void)refreshContextWithSnapshot:(GameFrameSnapshot *)snapshot tooltipActive:(BOOL)tooltipActive force:(BOOL)force {
    if (!snapshot.run || !snapshot.player) {
        self.contextRun = 0;
        self.contextState = 0;
        self.context = nil;
        return;
    }
    if (!force && ![[GameFrameCoordinator sharedCoordinator] shouldRefreshEncounterInventoryForSnapshot:snapshot
                                                                                              tooltipActive:tooltipActive]) {
        return;
    }
    self.contextRun = (uintptr_t)snapshot.run;
    self.contextState = (uintptr_t)snapshot.currentState;
    self.context = @{
        @"day": BoxedInteger(Get(snapshot.run, "get_Day")) ?: NSNull.null,
        @"hero": EnumName(Get(snapshot.player, "get_Hero")) ?: NSNull.null,
        @"mode": TemplateID(Get(snapshot.run, "get_GameModeId")) ?: NSNull.null,
        @"inventory": EncounterInventory(snapshot.player) ?: NSNull.null,
        @"language": PreviewLanguage()
    };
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

- (void)prepareDetails:(ClassInfo *)data currentState:(Object *)currentState player:(Object *)player role:(NSString *)role {
    if (![CoreWebHost sharedHost].encounterWebView || !self.context || self.inFlight.count || self.warmQuery) return;
    NSNumber *level = PlayerLevel(player);
    if (level.intValue > 0) {
        NSDictionary *query = [self queryFor:nil nativeText:nil level:level player:player includeInventory:NO];
        if (![self.previews objectForKey:query]) { [self request:query warm:YES]; return; }
    }
    if (![role isEqual:@"choice"] && ![role isEqual:@"current"]) return;
    for (NSString *identifier in EventCandidates(data, currentState)) {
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

- (void)restoreSlot:(Object *)effect state:(TooltipPresentation *)state {
    bool visible = state.slotVisible, border = state.questBorder;
    SetProperty(effect, "SetVisible", &visible);
    SetProperty(effect, "ShowQuestBorder", &border);
}

- (void)restoreText:(TooltipPresentation *)state {
    if (!state.rendered) return;
    Object *controller = unity.gchandle_get_target(state.controller);
    Object *effect = PassiveEffect(controller);
    if (!effect || (uintptr_t)effect != state.passiveSlot) return;
    Object *label = PassiveText(effect);
    BOOL ownsText = [ManagedString(Get(label, "get_text")) isEqual:state.rendered];
    if (state.level && ownsText) {
        RestoreLevelRewardStrip(controller, state.stripIndex);
        SetLevelVisibility(controller, state.passiveVisible, state.dividerVisible);
    }
    if (ownsText) {
        WriteText(controller, effect, state.original);
        if (state.level) [self restoreSlot:effect state:state];
    }
}

- (void)keepRenderedText:(TooltipPresentation *)state on:(Object *)controller {
    if (!state.rendered.length) return;
    Object *effect = PassiveEffect(controller);
    if (!effect || (uintptr_t)effect != state.passiveSlot) return;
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
        [self record:@"tooltip-keeping-content-through-exit"];
    }
    // Once the game has hidden the tooltip, or the player starts another press,
    // the old preview must relinquish the shared panel before its next layout.
    if (state.subjectIdentity && (state.observedNativeDismissal || state.gate.dismissalTouch != itemTouchNumber)) return NO;
    if (now >= state.keepUntil) return NO;
    [self keepRenderedText:state on:controller];
    return YES;
}

- (BOOL)composePreview:(NSString *)preview on:(Object *)controller state:(TooltipPresentation *)state
                  text:(NSString *)original level:(BOOL)level event:(BOOL)event {
    if (!preview.length || preview.length > 8192) return YES;
    NSString *selection = nil;
    Object *effect = SelectPassiveEffect(controller, BPPDebugLogIsEnabled() ? &selection : NULL);
    if (!effect) return YES;
    NSString *native = ManagedString(Get(PassiveText(effect), "get_text")) ?: @"";
    if (!level && (!native.length || ![native isEqual:original])) return NO;
    NSString *formatted = [[preview stringByReplacingOccurrencesOfString:@"<line-height=1.4em>" withString:@"<line-height=1.55em>"]
        stringByReplacingOccurrencesOfString:@"<line-height=1.9em>" withString:@"<line-height=1.85em>"];
    int percent = BPPPreviewPercent(NSUserDefaults.standardUserDefaults);
    NSString *combined = [NSString stringWithFormat:@"%@<size=%d%%><line-height=1.55em>%@</line-height></size>",
        level ? @"" : [original stringByAppendingString:@"\n"], percent, BPPScaleInnerSizes(formatted, percent)];
    if (level) {
        state.passiveVisible = BoxedTrue(Get(Field(controller, "passiveEffectParentVisibilityControl"), "IsVisible"));
        state.dividerVisible = BoxedTrue(Get(Field(controller, "dividerParent"), "get_activeSelf"));
        ClearLevelQuestRows(controller);
        state.stripIndex = PlaceLevelRewardStrip(controller);
        Object *visibility = Get(Field(effect, "_uiVisibilityControl"), "IsVisible");
        state.slotVisible = visibility ? BoxedTrue(visibility) : BoxedTrue(Get(PassiveText(effect), "get_isActiveAndEnabled"));
        state.questBorder = BoxedTrue(Get(Field(effect, "_questBorderGameObject"), "get_activeSelf"));
        bool show = true, border = false;
        SetLevelVisibility(controller, YES, YES);
        SetProperty(effect, "SetVisible", &show);
        SetProperty(effect, "ShowQuestBorder", &border);
    }
    if (!WriteText(controller, effect, combined)) {
        if (level) {
            [self restoreSlot:effect state:state];
            SetLevelVisibility(controller, state.passiveVisible, state.dividerVisible);
            RestoreLevelRewardStrip(controller, state.stripIndex);
        }
        return NO;
    }
    state.level = level;
    state.previewPercent = percent;
    if (selection) {
        Object *textObject = PassiveText(effect);
        Object *sizing = Get(textObject, "get_enableAutoSizing");
        int automatic = UnityIsClass(sizing, "Boolean") ? UnityUnboxBool(sizing) : -1;
        float fontSize = -1;
        UnityUnboxFloat(Get(textObject, "get_fontSize"), &fontSize);
        BPPDebugLog(@"tooltip", [NSString stringWithFormat:@"%@ %@ length=%lu size=%d%% auto=%d fs=%.1f",
            level ? @"level" : event ? @"event" : @"package", selection, (unsigned long)combined.length,
            percent, automatic, fontSize]);
    }
    state.passiveSlot = (uintptr_t)effect;
    state.original = native;
    state.rendered = ManagedString(Get(PassiveText(effect), "get_text")) ?: combined;
    return YES;
}

- (void)startDeferredFade:(Object *)controller {
    NSNumber *key = @((uintptr_t)controller);
    TooltipDeferredFade *deferred = self.deferredFades[key];
    if (!deferred) return;
    [self.deferredFades removeObjectForKey:key];
    deferred.start(controller, deferred.method);
}

- (void)showNativeTooltip:(Object *)controller state:(TooltipPresentation *)state {
    state.waitDeadline = 0;
    state.ready = YES;
    state.nativeOnly = YES;
    [state.gate showWithAlpha:1];
    [self startDeferredFade:controller];
}

- (void)presentController:(Object *)controller state:(TooltipPresentation *)state ready:(BOOL)ready {
    NSNumber *key = @((uintptr_t)controller);
    TooltipDeferredFade *deferred = self.deferredFades[key];
    if (!ready) {
        if (!state.waitDeadline) {
            [self record:deferred ? @"tooltip-native-fade-deferred" :
                state.gate.masks.count ? @"tooltip-waiting-behind-primed-mask" : @"tooltip-mask-unavailable"];
            state.waitDeadline = BPPTooltipWaitDeadline(deferred.deadline, NSProcessInfo.processInfo.systemUptime);
        }
        [state.gate showWithAlpha:0];
        return;
    }
    state.ready = YES;
    BOOL concealed = state.gate.masks.count && state.gate.alpha == 0;
    if (deferred) [self startDeferredFade:controller];
    if (state.subjectIdentity && state.gate.masks.count && FinishItemTooltipFadeIn(controller)) {
        [self record:@"tooltip-native-fade-completed-before-reveal"];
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
            deferred ? @"tooltip-native-entrance-after-layout" : @"tooltip-fade-after-layout"];
    } else {
        [state.gate showWithAlpha:1];
    }
    state.waitDeadline = 0;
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
    BOOL event = IsEventCard(card);
    BOOL eligible = level || event;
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
    if (event && BPPTooltipNeedsNative(event, level,
            ManagedString(Get(PassiveText(PassiveEffect(controller)), "get_text")).length > 0)) {
        // The mask is primed even before the first layout. Let Unity animate Active effects.
        [self.deferredFades removeObjectForKey:key];
        [self.canvasGates[key] showWithAlpha:1];
        return NO;
    }
    if (state.ready && !state.keepUntil) {
        if (subjectIdentity && [state.subjectIdentity isEqual:subjectIdentity]) return !state.nativeOnly;
        if (state.subject == (uintptr_t)tooltip || state.subject == (uintptr_t)card) return NO;
    }
    TooltipDeferredFade *pending = self.deferredFades[key];
    if (pending && pending.tooltip == (uintptr_t)tooltip) return YES;
    NSTimeInterval deadline = [state.subjectIdentity isEqual:subjectIdentity] ? state.waitDeadline : 0;
    pending = [TooltipDeferredFade new];
    pending.deadline = BPPTooltipWaitDeadline(deadline, NSProcessInfo.processInfo.systemUptime);
    pending.controller = unity.gchandle_new(controller, false);
    if (!pending.controller) return NO;
    pending.tooltip = (uintptr_t)tooltip;
    pending.method = method;
    pending.start = start;
    self.deferredFades[key] = pending;
    return YES;
}

- (void)presentDetailsWithSnapshot:(GameFrameSnapshot *)snapshot {
    Object *parent = snapshot.tooltipParent;
    Object *player = snapshot.player;
    BOOL combat = snapshot.combat;
    BOOL primaryVisible = snapshot.primaryVisible;
    Object *primaryController = snapshot.primaryController;
    const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};

    if (!self.presentations.count && !self.deferredFades.count && parent &&
        (uintptr_t)parent == self.lastTooltipParent) {
        BOOL canSkip = YES;
        NSUInteger activeControllers = 0;
        for (size_t index = 0; index < sizeof(getters) / sizeof(*getters); index++) {
            Object *controller = index == 0 ? primaryController : Get(parent, getters[index]);
            if (!controller) continue;
            activeControllers++;
            NSNumber *key = @((uintptr_t)controller);
            TooltipCanvasGate *gate = self.canvasGates[key];
            if (self.hasCanvas && (!gate || !gate.masks.count)) {
                canSkip = NO;
                break;
            }
            if (index == 0) {
                if (primaryVisible && (snapshot.primaryCurrentCard || Get(controller, "get_CurrentTooltipData"))) {
                    canSkip = NO;
                    break;
                }
            } else {
                Object *hider = Get(controller, "get_CanvasHiderComponent");
                BOOL visible = hider
                    ? BoxedTrue(Get(hider, "IsVisible"))
                    : (BoxedTrue(Get(PassiveText(PassiveEffect(controller)), "get_isActiveAndEnabled")) ||
                       BoxedTrue(Get(LevelRewardStrip(controller), "get_activeInHierarchy")));
                if (visible && (Get(controller, "get_CurrentCard") || Get(controller, "get_CurrentTooltipData"))) {
                    canSkip = NO;
                    break;
                }
            }
            if (gate) {
                gate.suppressedRequest = 0;
                [gate showWithAlpha:0];
            }
        }
        if (canSkip && (!self.hasCanvas || self.canvasGates.count == activeControllers)) return;
    }
    self.lastTooltipParent = (uintptr_t)parent;

    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    NSMutableSet<NSNumber *> *controllers = [NSMutableSet set];
    ClassInfo *heroType = FindClass("TheBazaar.Tooltips", "HeroLevelTooltipData");
    ClassInfo *hiddenTag = FindClass("BazaarGameShared.Domain.Core.Types", "EHiddenTag");
    ClassInfo *itemType = FindClass("BazaarGameClient.Domain.Models.Cards", "ItemCard");
    ClassInfo *cardTooltipType = FindClass("TheBazaar.UI.Tooltips", "CardTooltipController");
    Object *primaryTooltipData = Get(primaryController, "get_CurrentTooltipData");
    Object *primaryCard = snapshot.primaryCurrentCard ?: Get(primaryTooltipData, "get_CardInstance");
    NSString *primaryIdentity = TooltipItemIdentity(primaryCard, itemType);
    NSString *primarySubject = TooltipSubjectIdentity(primaryCard, primaryTooltipData, itemType, heroType);
    for (size_t index = 0; parent && index < sizeof(getters) / sizeof(*getters); index++) {
        Object *controller = index == 0 ? primaryController : Get(parent, getters[index]);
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
            // Keep the original source handle through finger-up even after Unity clears both fields.
            if (state.subjectIdentity && state.keepUntil && (nativeTooltip || nativeCard || state.deselectUntil)) {
                [self restoreText:state];
                state.rendered = nil;
                [seen addObject:key];
            }
            continue;
        }
        void *args[] = {controller};
        Object *tooltip = UnityIsKind(controller, cardTooltipType)
            ? Call(Method(unity.object_get_class(parent), "GetCurrentTooltipDataFromCardTooltipController", 1),
                parent, args, NULL)
            : NULL;
        if (!tooltip) tooltip = nativeTooltip;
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
                [self record:@"tooltip-reopen-from-dismissal-touch"];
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
        if (state.rendered && !state.keepUntil && !deferred &&
            state.previewPercent != BPPPreviewPercent(NSUserDefaults.standardUserDefaults)) {
            // Recompose from the native text, never from the previous scaled preview.
            [self restoreText:state];
            state.rendered = nil;
            state.ready = NO;
        }
        if (state.ready && (sameRequest || sameSubject) && !state.keepUntil && !deferred) {
            [seen addObject:key];
            if (sameSubject && state.request != (uintptr_t)tooltip) {
                state.request = (uintptr_t)tooltip;
                state.subject = (uintptr_t)((state.level || IsEventCard(card)) && tooltip ? tooltip : card);
                [self record:@"tooltip-refresh-kept-entrance"];
            }
            state.openingMark = openingMark;
            if (!state.nativeOnly && subjectIdentity && state.gate.masks.count && FinishItemTooltipFadeIn(controller)) {
                [self record:@"tooltip-native-fade-completed-after-reveal"];
            }
            [self keepRenderedText:state on:controller];
            if (state.usesMobilePosition && !state.revealAt) {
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
            if (combat || tooltip || card || deferred) {
                gate.dismissing = NO;
                gate.dismissedItem = nil;
                [gate showWithAlpha:1];
                if (deferred) [self startDeferredFade:controller];
            }
            continue;
        }
        uintptr_t subject = (uintptr_t)((levelPlayer || event) && tooltip ? tooltip : card);
        if (!subject) continue;
        [seen addObject:key];
        if (!state || (state.ready && deferred) ||
            (!sameSubject && (state.subject != subject || state.request != (uintptr_t)tooltip)) ||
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
            if ((itemIdentity || event) && index == 0 && !combat) {
                // 13629: GetCardController(Card) also returns EncounterController : CardController.
                Object *source = LookupCardController(snapshot.dataClass, card);
                if (UnityIsKind(source, FindClass("", "CardController"))) {
                    state.selectionAppState = (uintptr_t)snapshot.appState;
                    state.selectionSource = unity.gchandle_new(source, false);
                }
            }
            state.sharesPrimaryItem = (itemInScope || (event && [subjectIdentity isEqual:primarySubject])) && index != 0;
            state.controller = unity.gchandle_new(controller, false);
            state.gate = gate;
            self.presentations[key] = state;
        }
        if (state.ready) continue;
        if (BPPTooltipWaitExpired(state.waitDeadline ?: deferred.deadline, snapshot.now)) {
            [self showNativeTooltip:controller state:state];
            continue;
        }
        if (itemWaiting) {
            [self presentController:controller state:state ready:NO];
            continue;
        }
        NSString *native = !level && (event || package) ? ManagedString(Get(label, "get_text")) : @"";
        if (BPPTooltipNeedsNative(event, level != nil, native.length > 0)) {
            [self showNativeTooltip:controller state:state];
            continue;
        }
        if (!label || (!level && !event && !package)) {
            [self presentController:controller state:state ready:YES];
            continue;
        }
        NSString *identifier = level ? nil : TemplateID(Get(card, "get_TemplateId"));
        if ((!level && (!identifier || !native.length || (!labelActive && !deferred))) ||
            (level && !stripActive && !deferred)) {
            [self presentController:controller state:state ready:NO];
            continue;
        }
        if ((level || event) && !self.context) {
            [self refreshContextWithSnapshot:snapshot tooltipActive:YES force:YES];
        }
        NSDictionary *query = [self queryFor:identifier nativeText:native level:level
            player:levelPlayer ?: player includeInventory:event];
        NSString *preview = [self.previews objectForKey:query];
        if (!preview) [self request:query warm:NO];
        BOOL ready = preview && [self composePreview:preview on:controller state:state text:native level:level != nil event:event];
        if (ready && preview.length) [self record:@"ready-before-fade"];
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

- (void)retryDismissal:(TooltipPresentation *)state snapshot:(GameFrameSnapshot *)snapshot
             sameTarget:(BOOL)sameTarget itemType:(ClassInfo *)itemType {
    Object *source = unity.gchandle_get_target(state.selectionSource);
    Object *card = Get(source, "get_CardData");
    sameTarget = sameTarget && source && card && Get(source, "get_gameObject") &&
        state.selectionAppState == (uintptr_t)snapshot.appState &&
        [state.subjectIdentity isEqual:TooltipSubjectIdentity(card, NULL, itemType, NULL)] &&
        LookupCardController(snapshot.dataClass, card) == source;
    ClassInfo *base = FindClass("", "CardController");
    Object *dragging = Call(Method(base, "get_IsAnyCardDragging", 0), NULL, NULL, NULL);
    NSNumber *selection = ItemSelectionState(source);
    Object *screen = Call(Method(FindClass("UnityEngine.InputSystem", "Touchscreen"), "get_current", 0), NULL, NULL, NULL);
    Object *pressed = Get(Get(Get(screen, "get_primaryTouch"), "get_press"), "get_isPressed");
    NSNumber *touches = IsClass(pressed, "Boolean") ? @(BoxedTrue(pressed)) :
        BoxedInteger(Call(Method(FindClass("UnityEngine", "Input"), "get_touchCount", 0), NULL, NULL, NULL));
    // Select writes 1. Unknown input or drag state cannot authorize a dismissal.
    BPPDismissAction action = BPPTooltipDismissStep(snapshot.now, state.deselectUntil,
        state.gate.dismissalTouch, itemTouchNumber, sameTarget, selection.intValue == 1,
        !IsClass(dragging, "Boolean") || BoxedTrue(dragging), touches ? touches.intValue : -1);
    if (action == BPPDismissWait) return;
    state.deselectUntil = 0;
    if (action == BPPDismissSend)
        Call(Method(base, "ChangeStateAndDeselect", 0), source, NULL, NULL);
    [self record:state.itemIdentity ? @"tooltip-item-dismissed" : @"tooltip-subject-dismissed"];
    unity.gchandle_free(state.selectionSource);
    state.selectionSource = 0;
}

- (void)onFrame:(GameFrameSnapshot *)snapshot {
    if (self.presenting) return;
    self.presenting = YES;
    BOOL lobby = !snapshot.inGameScene && !snapshot.changing && !snapshot.combat &&
        !snapshot.isReplay && !snapshot.endOfRun && !snapshot.clockInRun && !snapshot.role &&
        !snapshot.settingsInRun && NRLobbyName(snapshot.activeScene) && !NativeReplayPlaybackActive() &&
        ![CoreWebHost sharedHost].isAnyPanelVisible;
    if (lobby && snapshot.isSettingsOpen) {
        // The settings popup can hide its own lobby anchor.
        BPPVersionCheckOnSettingsOpened(NO);
    } else if (lobby && snapshot.settingsAnchorAvailable && !snapshot.hasPopup && !snapshot.inspecting) {
        if (snapshot.isLowFreq) BPPVersionCheckOnLobbyIdle();
    } else {
        BPPVersionCheckDismissBanner();
    }

    GameFrameCoordinator *coordinator = [GameFrameCoordinator sharedCoordinator];
    ClassInfo *data = snapshot.dataClass;
    NSString *role = snapshot.role;
    Object *parent = snapshot.tooltipParent;
    Object *player = snapshot.player;
    BOOL combat = snapshot.combat;
    NSTimeInterval now = snapshot.now;
    BPPHapticsTick(snapshot);
    BPPRunSkillTick(snapshot);
    PresentSkillOverlay(snapshot);
    [self.previewSettings pollExtras];
    BOOL background = snapshot.isLowFreq;
    if (background) {
        [self.previewSettings updateWithSnapshot:snapshot coordinator:coordinator];
        if (role && !combat && now >= self.retryAt) [[CoreWebHost sharedHost] ensureHostForRun];
        if (coordinator.hasCanvasCallback && parent) {
            const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};
            BOOL attempted = NO, installed = NO, rejected = NO;
            for (size_t i = 0; i < sizeof(getters) / sizeof(getters[0]); i++) {
                Object *candidate = i == 0 ? snapshot.primaryController : Get(parent, getters[i]);
                if (!candidate) continue;
                attempted = YES;
                if (InstallNativeTooltipFade(candidate)) installed = YES;
                else rejected = YES;
                [self gateForController:candidate];
            }
            if (attempted) health = rejected ? "degraded-guard" : "ok";
            if (attempted && !self.reportedNativeFadeHook) {
                self.reportedNativeFadeHook = YES;
                [self record:installed ? @"tooltip-native-fade-hook-ready" : @"tooltip-native-fade-hook-unavailable"];
            }
        }
    }
    BOOL tooltipActive = snapshot.primaryVisible || self.presentations.count > 0 || self.deferredFades.count > 0;
    [self refreshContextWithSnapshot:snapshot tooltipActive:tooltipActive force:NO];
    Object *primary = snapshot.primaryController;
    NSNumber *primaryKey = @((uintptr_t)primary);
    BOOL primaryVisible = snapshot.primaryVisible;
    BOOL deferred = self.deferredFades[primaryKey] != nil;
    Object *primaryData = Get(primary, "get_CurrentTooltipData");
    Object *currentCard = snapshot.primaryCurrentCard;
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
    if (primaryState.subjectIdentity && primaryState.keepUntil &&
        (!primaryState.observedNativeDismissal || primaryState.deselectUntil)) {
        BOOL sameClosing = closePending && !currentCard && !deferred && !combat &&
            primaryState.openingMark == TooltipOpeningMark(primary) &&
            (!primaryData || primaryState.request == (uintptr_t)primaryData) && (!primaryCard || sameSubject);
        Object *displayed = sameClosing ? Get(parent, "get_IsPrimaryTooltipDisplayed") : NULL;
        BOOL stillHidden = IsClass(displayed, "Boolean") && !BoxedTrue(displayed);
        if (stillHidden) {
            if (!primaryState.observedNativeDismissal && primaryState.selectionSource)
                primaryState.deselectUntil = now + 1.5;
            primaryState.observedNativeDismissal = YES;
            keepsItem = NO;
            if (!primaryState.selectionSource) {
                [self record:@"tooltip-subject-dismissed"];
            }
        }
        if (primaryState.deselectUntil) {
            [self retryDismissal:primaryState snapshot:snapshot
                sameTarget:stillHidden && !snapshot.changing && !snapshot.endOfRun itemType:itemType];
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
        [self.itemPreviews updateWithSnapshot:snapshot coordinator:coordinator controller:primary
                                       worker:[CoreWebHost sharedHost].encounterWebView];
    }
    BOOL needsLayout = !snapshot.isFallbackTick || !coordinator.hasCanvasCallback || self.deferredFades.count;
    if (!needsLayout) {
        for (TooltipPresentation *state in self.presentations.allValues) {
            if (state.waitDeadline) { needsLayout = YES; break; }
        }
    }
    if (needsLayout) {
        [self presentDetailsWithSnapshot:snapshot];
    }
    if (background && !combat) {
        [self prepareDetails:data currentState:snapshot.currentState player:player role:role];
    }
    Object *visibleCard = primaryVisible ? primaryCard : NULL;
    static double nextExtras;
    static Object *lastCard;
    static BOOL lastNames;
    BOOL names = visibleCard && [NSUserDefaults.standardUserDefaults boolForKey:BPPNames];
    if (visibleCard != lastCard || names != lastNames || (visibleCard && now >= nextExtras)) {
        lastNames = names;
        lastCard = visibleCard;
        nextExtras = now + .2;
        Object *model = visibleCard ? ItemTemplate(data, visibleCard) : NULL;
        Object *enchant = model ? EnumDictionaryValue(Get(model, "get_Enchantments"), Get(visibleCard, "get_Enchantment")) : NULL;
        BPPTooltipExtras(primary, visibleCard, primaryData, model, enchant, player,
            visibleCard ? PassiveEffect(primary) : NULL, PreviewLanguage().lowercaseString, TagNames);
        PresentSkill(snapshot, primary, visibleCard);
    }
    self.presenting = NO;
}
@end

void InstallEncounterTooltips(void) {
    if (encounterTooltip) return;
    encounterTooltip = [EncounterTooltip new];
    GameFrameCoordinator *coordinator = [GameFrameCoordinator sharedCoordinator];
    coordinator.inspectingProvider = ^BOOL {
        return encounterTooltip.itemPreviews.view != nil;
    };
    coordinator.onCanvasCallbackStatus = ^(BOOL ready) {
        encounterTooltip.hasCanvas = ready;
        [encounterTooltip record:ready ? @"canvas-callback-ready" : @"canvas-callback-unavailable"];
    };
    coordinator.onFrame = ^(GameFrameSnapshot *snapshot) {
        [encounterTooltip onFrame:snapshot];
    };
    [coordinator start];
}
