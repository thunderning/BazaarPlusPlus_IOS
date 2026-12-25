#import "CollectionFilter.h"
#import "CollectionFilterMath.h"
#include <string.h>

static GCHandle controller, dropdown, countLabel, source, shelves, originalItems;
static double nextCheck;
static NSString *language;
static struct {
    int index, choice, version, refresh, shelfVersion, length;
    BPPOwnership mode;
    NSString *__strong hero;
} last;

static Object *Target(GCHandle handle) {
    return handle ? unity.gchandle_get_target(handle) : NULL;
}

static void Keep(GCHandle *slot, Object *value) {
    if (*slot) unity.gchandle_free(*slot);
    *slot = value ? unity.gchandle_new(value, false) : 0;
}

static void Visible(Object *component, bool show) {
    Object *go = Get(component, "get_gameObject");
    if (go && UnityUnboxBool(Get(go, "get_activeSelf")) != show)
        UnitySetProperty(go, "SetActive", &show);
}

static BOOL Setup(Object *screen, Object *items);
static int Version(Object *list);

static void Reset(void) {
    // A persistent screen may be reused on return. Restore only our own unchanged shelf.
    Object *owner = Target(controller);
    Object *screen = UnityFieldObject(owner, "collectionsController");
    Object *data = UnityFieldObject(screen, "shelfSaleItems");
    int refresh = 0;
    UnityFieldInt32(owner, "_refreshVersion", &refresh);
    if (originalItems && data && data == Target(shelves) && Version(data) == last.shelfVersion &&
        refresh == last.refresh && UnityFieldObject(owner, "_allItems") == Target(source) &&
        Version(Target(source)) == last.version && UnityIsActiveInHierarchy(screen))
        Setup(screen, Target(originalItems));
    Keep(&originalItems, NULL);
    UnityDestroyImmediate(Get(Target(dropdown), "get_gameObject"));
    Keep(&controller, NULL);
    Keep(&dropdown, NULL);
    Keep(&countLabel, NULL);
    Keep(&source, NULL);
    Keep(&shelves, NULL);
    language = nil;
    last.hero = nil;
    last.mode = BPPAll;
    nextCheck = 0;
}

static BOOL Vector(Object *box, float *out, size_t count) {
    uint32_t alignment;
    if (!box || unity.class_value_size(unity.object_get_class(box), &alignment) != (int)(count * sizeof(float)))
        return NO;
    memcpy(out, unity.object_unbox(box), count * sizeof(float));
    return YES;
}

static void Layout(Object *owner, Object *screen, Object *choice) {
    Object *hero = UnityFieldObject(owner, "_heroFilterRect");
    Object *right = UnityFieldObject(owner, "rightAnchor");
    Object *rect = Get(choice, "get_transform");
    float r[4], gems[4], pivot[2], pos[2], scale[3], edge[3], local[3];
    if (!Get(screen, "get_Details") || UnityUnboxBool(Get(screen, "get_DetailsOpened")) ||
        !Vector(Get(hero, "get_rect"), r, 4) || !Vector(Get(right, "get_rect"), gems, 4) ||
        !Vector(Get(hero, "get_pivot"), pivot, 2) || !Vector(Get(hero, "get_anchoredPosition"), pos, 2) ||
        !Vector(Get(hero, "get_localScale"), scale, 3)) {
        Visible(choice, false);
        return;
    }
    ClassInfo *transform = FindClass("UnityEngine", "Transform");
    if (!Vector(Call(Method(transform, "TransformPoint", 1), right,
                     (void *[]){(float[]){gems[0],0,0}}, NULL), edge, 3) ||
        !Vector(Call(Method(transform, "InverseTransformPoint", 1), hero, (void *[]){edge}, NULL), local, 3)) {
        Visible(choice, false);
        return;
    }
    bool active = UnityUnboxBool(Get(Get(hero, "get_gameObject"), "get_activeSelf"));
    BPPCollectionLayout layout = BPPCollectionPlacement(active, r[2], pivot[0], local[0]);
    if (layout.scale > 0) {
        pos[0] += layout.offset * scale[0];
        if (layout.below) pos[1] -= (r[3] + 22) * scale[1];
        for (int i = 0; i < 3; i++) scale[i] *= layout.scale;
        UnitySetProperty(rect, "set_anchoredPosition", pos);
        UnitySetProperty(rect, "set_localScale", scale);
    }
    Visible(choice, layout.scale > 0);
}

static Object *CloneCount(Object *count, Object *hero, Object *clone) {
    Object *original = Get(count, "get_transform"), *part = original;
    if (!part || !clone) return NULL;
    int path[32], depth = 0;
    while (part && part != hero) {
        if (depth == 32 || !UnityUnboxInt32(Get(part, "GetSiblingIndex"), &path[depth])) return NULL;
        depth++;
        part = Get(part, "get_parent");
    }
    if (part == hero) {
        while (depth && clone) {
            int index = path[--depth];
            clone = Call(Method(unity.object_get_class(clone), "GetChild", 1), clone, (void *[]){&index}, NULL);
        }
    } else {
        clone = UnityCloneInactiveTransform(original, clone);
        UnitySetProperty(clone, "set_anchorMin", (float[]){1,.5f});
        UnitySetProperty(clone, "set_anchorMax", (float[]){1,.5f});
        UnitySetProperty(clone, "set_pivot", (float[]){1,.5f});
        UnitySetProperty(clone, "set_anchoredPosition", (float[]){-44,0});
    }
    Object *label = [UnityComponentsInChildren(clone, FindClass("TMPro", "TMP_Text")) firstObject].pointerValue;
    Visible(label, true);
    return label;
}

static void Select(Object *choice, int index) {
    UnitySetProperty(choice, "SetValueWithoutNotify", &index);
    Get(choice, "RefreshShownValue");
    UnitySetProperty(Get(choice, "get_captionImage"), "set_enabled", &(bool){false});
}

static BOOL Localize(Object *choice, int mode) {
    Object *prefs = UnityStaticProperty(FindClassIn2("", "TheBazaar", "PlayerPreferences"), "Data");
    NSString *lang = UnityManagedString(Get(prefs, "get_LanguageCode")).lowercaseString ?: @"";
    if ([lang isEqual:language]) return YES;
    BOOL traditional = [lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"];
    NSArray *options = traditional ? @[@"全部", @"未擁有", @"已擁有"] :
        (!lang.length || [lang hasPrefix:@"zh"]) ? @[@"全部", @"未拥有", @"已拥有"] : @[@"All", @"Unowned", @"Owned"];
    if (!UnityDropdownOptions(choice, options)) return NO;
    Select(choice, mode);
    language = lang;
    return YES;
}

static BOOL Attach(Object *owner, Object *hero) {
    Object *original = Get(hero, "get_transform");
    Object *clone = UnityCloneInactiveTransform(original, Get(original, "get_parent"));
    Object *choice = [UnityComponentsInChildren(clone, FindClass("TMPro", "TMP_Dropdown")) firstObject].pointerValue;
    Object *count = CloneCount(UnityFieldObject(owner, "heroFilterCount"), original, clone);
    if (!choice || !count || !Localize(choice, BPPAll)) {
        UnityDestroyImmediate(Get(clone, "get_gameObject"));
        return NO;
    }
    UnitySetProperty(choice, "set_name", unity.string_new("BPP_CollectionOwnershipFilter"));
    UnitySetProperty(choice, "set_interactable", &(bool){true});
    const char *getters[] = {"get_captionText", "get_itemText"};
    for (int i = 0; i < 2; i++) {
        Object *rect = Get(Get(choice, getters[i]), "get_rectTransform");
        float offset[2];
        if (Vector(Get(rect, "get_offsetMin"), offset, 2))
            UnitySetProperty(rect, "set_offsetMin", (float[]){44,offset[1]});
    }
    Keep(&controller, owner);
    Keep(&dropdown, choice);
    Keep(&countLabel, count);
    return YES;
}

static Object *TabType(Object *owner, int index) {
    Object *map = UnityFieldObject(owner, "collectionIcons");
    Object *pairs = Get(map, "get_IconPairs") ?: UnityFieldObject(map, "iconPairs");
    if (!pairs || index < 0) return NULL;
    ClassInfo *type = unity.object_get_class(pairs);
    const MethodInfo *at = unity.class_get_rank(type) == 1 ?
        Overload(FindClass("System", "Array"), "GetValue", 1, 0, FindClass("System", "Int32")) :
        Method(type, "get_Item", 1);
    return UnityFieldObject(Call(at, pairs, (void *[]){&index}, NULL), "collectionType");
}

// Keep native list order and copy the boxed structs only through List<T>.GetRange.
// Group consecutive rejected indices so each RemoveRange shifts the tail just once.
static Object *Filtered(Object *items, int n, const uint8_t *keep, uint8_t flag) {
    ClassInfo *type = unity.object_get_class(items);
    int zero = 0, end = n;
    Object *copy = Call(Method(type, "GetRange", 2), items, (void *[]){&zero,&n}, NULL);
    if (!copy || copy == items) return NULL;
    const MethodInfo *remove = Method(type, "RemoveRange", 2);
    for (int i = n - 1; i >= -1; --i) {
        if (i >= 0 && !(keep[i] & flag)) continue;
        int start = i + 1, length = end - start;
        if (length > 0) {
            BOOL ok = NO;
            Call(remove, copy, (void *[]){&start,&length}, &ok);
            if (!ok) return NULL;
        }
        end = i;
    }
    return copy;
}

static BOOL Setup(Object *screen, Object *items) {
    if (!items) return NO;
    BOOL ok = NO;
    Call(Method(unity.object_get_class(screen), "SetupShelfData", 1), screen, (void *[]){items}, &ok);
    return ok;
}

static BOOL Refresh(Object *owner, Object *screen, Object *items, Object *hero, int n, int index,
                    BPPOwnership *mode) {
    Object *tab = TabType(owner, index);
    Object *fits = UnityReflectedPair(FindClass("TheBazaar", "CollectionManager"), "FitsHero", true);
    if (!tab || !fits) return NO;
    const MethodInfo *at = Method(unity.object_get_class(items), "get_Item", 1);
    NSString *type = UnityEnumName(tab);
    if (!type || !at) return NO;
    NSMutableData *flags = [NSMutableData dataWithLength:n];
    NSMutableData *prices = [NSMutableData dataWithLength:n * sizeof(int)];
    uint8_t *keep = flags.mutableBytes;
    int *costs = prices.mutableBytes, count = 0;
    for (int i = 0; i < n; i++) {
        Object *item = Call(at, items, (void *[]){&i}, NULL);
        if (!UnityIsKind(item, FindClass("", "BazaarSaleItem"))) return NO;
        Object *match = UnityInvokePair(fits, NULL, item, hero);
        if (!UnityIsClass(match, "Boolean")) return NO;
        if (!UnityUnboxBool(match)) continue;
        int cost;
        if (!UnityFieldInt32(item, "Cost", &cost)) return NO;
        keep[i] = 1 | (BPPCollectionMatches(cost, *mode) ? 2 : 0);
        if ([UnityEnumName(UnityFieldObject(item, "CollectionType")) isEqual:type]) costs[count++] = cost;
    }
    if (*mode != BPPAll || last.mode != BPPAll) {
        Object *original = Filtered(items, n, keep, 1);
        if (!original) return NO;
        Object *filtered = *mode == BPPAll ? original : Filtered(items, n, keep, 2);
        if (!Setup(screen, filtered)) return NO;
        int first = -1;
        UnityUnboxInt32(Get(owner, "GetFirstActiveCollectionIndex"), &first);
        if (*mode != BPPCollectionResolveMode(*mode, first >= 0)) {
            Select(Target(dropdown), BPPAll);
            *mode = BPPAll;
            if (!Setup(screen, original)) return NO;
            UnityUnboxInt32(Get(owner, "GetFirstActiveCollectionIndex"), &first);
        }
        Keep(&originalItems, *mode == BPPAll ? NULL : original);
        if (first >= 0) {
            Object *has = Call(Method(unity.object_get_class(screen), "HasCollection", 1),
                               screen, (void *[]){unity.object_unbox(tab)}, NULL);
            if (has && !UnityUnboxBool(has)) index = first;
            UnitySetProperty(owner, "UpdateCollectionTabButtons", &(bool){false});
            UnitySetProperty(owner, "UpdateCollection", &index);
        }
    }
    int total = BPPCollectionCountForMode(BPPCollectionCount(costs, count), *mode);
    UnitySetProperty(Target(countLabel), "set_text", unity.string_new(@(total).stringValue.UTF8String));
    return YES;
}

static int Version(Object *list) {
    int value = 0;
    UnityFieldInt32(list, "_version", &value);
    return value;
}

void BPPCollectionFilterTick(bool eligible, bool low, double now) {
    if (!eligible) {
        if (controller) Reset();
        return;
    }
    if (!low || now < nextCheck) return;
    nextCheck = now + .15;
    Object *owner = Target(controller);
    if (!owner) owner = UnityActiveInstance(FindClass("TheBazaar.UI", "CollectionUIController"));
    Object *screen = UnityFieldObject(owner, "collectionsController");
    Object *heroFilter = UnityFieldObject(owner, "heroFilter");
    Object *items = UnityFieldObject(owner, "_allItems");
    int index, n;
    if (!UnityIsActiveInHierarchy(owner) || !UnityIsActiveInHierarchy(screen) || !heroFilter ||
        !UnityFieldInt32(owner, "_currentCollectionIndex", &index) || index < 0 ||
        !UnityUnboxInt32(Get(items, "get_Count"), &n) || n < 0 || n > 100000) {
        if (controller) Reset();
        return;
    }
    if (controller && (!Get(Target(dropdown), "get_gameObject") || !Get(Target(countLabel), "get_gameObject")))
        Reset();
    if (!controller && !Attach(owner, heroFilter)) return;
    Object *choice = Target(dropdown);
    Layout(owner, screen, choice);
    int value, selected, refresh = 0;
    if (!UnityUnboxInt32(Get(choice, "get_value"), &value) || value < 0 || value > 2 ||
        !UnityUnboxInt32(Get(heroFilter, "get_value"), &selected) || !Localize(choice, value)) return;
    BOOL busy = NO;
    if ((UnityFieldBool(owner, "_isLoading", &busy) && busy) ||
        (UnityFieldBool(owner, "_changingCollection", &busy) && busy)) return;
    BOOL read = NO;
    Object *hero = Call(Method(unity.object_get_class(owner), "get_FilterHero", 0), owner, NULL, &read);
    if (!read) return;
    if (hero && !strcmp(unity.class_get_name(unity.object_get_class(hero)), "Nullable`1")) {
        BOOL has = NO;
        if (!UnityFieldBool(hero, "hasValue", &has)) return;
        hero = has ? UnityFieldObject(hero, "value") : NULL;
    }
    NSString *name = UnityEnumName(hero) ?: @"";
    Object *data = UnityFieldObject(screen, "shelfSaleItems");
    UnityFieldInt32(owner, "_refreshVersion", &refresh);
    int version = Version(items);
    BPPOwnership mode = (BPPOwnership)value;
    if (items == Target(source) && mode == last.mode && index == last.index && selected == last.choice &&
        [name isEqual:last.hero] && n == last.length && version == last.version && refresh == last.refresh &&
        data == Target(shelves) && Version(data) == last.shelfVersion) return;
    if (!Refresh(owner, screen, items, hero, n, index, &mode)) {
        Visible(choice, false);
        BPPDebugLog(@"collection", @"filter=unavailable");
        nextCheck = now + 1;
        return;
    }
    Keep(&source, items);
    data = UnityFieldObject(screen, "shelfSaleItems");
    Keep(&shelves, data);
    last.mode = mode;
    last.index = index;
    last.choice = selected;
    last.hero = name;
    last.length = n;
    last.version = version;
    last.refresh = refresh;
    last.shelfVersion = Version(data);
}
