#import "RankDisplay.h"
#import "RankDisplayMath.h"
#import "QoL.h"

static GCHandle displayOwner, plaque, bannerHandle, texts[2], icons[2], tasks[2];
static NSString *artKeys[2];
static double nextUpdate;
static bool dirty = true;

static Object *Target(GCHandle h) { return h ? unity.gchandle_get_target(h) : NULL; }

static void Hold(GCHandle *slot, Object *obj) {
    if (*slot) unity.gchandle_free(*slot);
    *slot = obj ? unity.gchandle_new(obj, false) : 0;
}

static void Active(Object *component, bool active) {
    Object *go = Get(component, "get_gameObject");
    if (go && UnityUnboxBool(Get(go, "get_activeSelf")) != active)
        UnitySetProperty(go, "SetActive", &active);
}

static void Text(Object *label, NSString *value) {
    if (label && ![UnityManagedString(Get(label, "get_text")) isEqual:value])
        UnitySetProperty(label, "set_text", unity.string_new(value.UTF8String));
}

static void DestroyPlaque(void) {
    UnityDestroyImmediate(Get(Target(plaque), "get_gameObject"));
    Hold(&plaque, NULL);
    Hold(&bannerHandle, NULL);
    for (int i = 0; i < 2; ++i) {
        Hold(&tasks[i], NULL);
        Hold(&texts[i], NULL);
        Hold(&icons[i], NULL);
        artKeys[i] = nil;
    }
}

static Object *Add(Object *go, ClassInfo *type) {
    if (!go || !type) return NULL;
    return Call(Overload(FindClass("UnityEngine", "GameObject"), "AddComponent", 1, 0,
                         FindClass("System", "Type")), go,
                (void *[]){unity.type_get_object(unity.class_get_type(type))}, NULL);
}

static Object *UI(Object *rect, const char *type) {
    return Add(Get(rect, "get_gameObject"), FindClass("UnityEngine.UI", type));
}

static Object *PlaqueRect(Object *parent, const char *name) {
    ClassInfo *type = FindClass("UnityEngine", "GameObject");
    const MethodInfo *ctor = Overload(type, ".ctor", 1, 0, FindClass("System", "String"));
    Object *go = ctor && parent ? unity.object_new(type) : NULL;
    BOOL ok = NO;
    if (go) Call(ctor, go, (void *[]){unity.string_new(name)}, &ok);
    if (!ok) return NULL;
    Object *rect = Add(go, FindClass("UnityEngine", "RectTransform"));
    bool world = false;
    if (rect) Call(Method(unity.object_get_class(rect), "SetParent", 2), rect, (void *[]){parent, &world}, &ok);
    if (!rect || !ok) {
        UnityDestroyImmediate(go);
        return NULL;
    }
    UnitySetProperty(rect, "set_localScale", (float[]){1,1,1});
    return rect;
}

static Object *Graphic(Object *rect, float w, float h, float *color) {
    Object *image = UI(rect, "Image");
    UnitySetProperty(image, "set_raycastTarget", &(bool){false});
    UnitySetProperty(image, "set_color", color);
    if (w > 0) {
        Object *layout = UI(rect, "LayoutElement");
        UnitySetProperty(layout, "set_preferredWidth", &w);
        UnitySetProperty(layout, "set_preferredHeight", &h);
        UnitySetProperty(image, "set_preserveAspect", &(bool){true});
    }
    return image;
}

static BOOL Build(Object *banner) {
    Object *root = PlaqueRect(Get(banner, "get_transform"), "BPP_DualEmblemRankPlaque");
    if (!root) return NO;
    Hold(&plaque, root);
    Hold(&bannerHandle, banner);
    Object *layout = UI(root, "LayoutElement");
    UnitySetProperty(layout, "set_ignoreLayout", &(bool){true});
    UnitySetProperty(root, "set_anchorMin", (float[]){0,1});
    UnitySetProperty(root, "set_anchorMax", (float[]){0,1});
    UnitySetProperty(root, "set_pivot", (float[]){0,1});
    UnitySetProperty(root, "set_anchoredPosition", (float[]){256,-254});
    UnitySetProperty(root, "set_sizeDelta", (float[]){0,72});
    Graphic(root, 0, 0, (float[]){.11f,.07f,.06f,.92f});
    Object *group = UI(root, "HorizontalLayoutGroup"), *fit = UI(root, "ContentSizeFitter");
    if (!group || !fit || !layout) return NO;
    Object *padding = Get(group, "get_padding");
    UnitySetProperty(padding, "set_left", &(int){22});
    UnitySetProperty(padding, "set_right", &(int){24});
    UnitySetProperty(group, "set_spacing", &(float){14});
    UnitySetProperty(group, "set_childAlignment", &(int){3});
    UnitySetProperty(group, "set_childControlWidth", &(bool){true});
    UnitySetProperty(group, "set_childControlHeight", &(bool){true});
    UnitySetProperty(group, "set_childForceExpandWidth", &(bool){false});
    UnitySetProperty(group, "set_childForceExpandHeight", &(bool){false});
    UnitySetProperty(fit, "set_horizontalFit", &(int){2});
    Object *font = Get(UnityFieldObject(banner, "_rankDivisionLabel"), "get_font") ?:
                   Get(UnityFieldObject(banner, "_leaderboardPositionLabel"), "get_font");
    for (int i = 0; i < 2; i++) {
        if (i) Graphic(PlaqueRect(root, "Divider"), 2, 40, (float[]){1,.8f,.5f,.55f});
        Object *icon = Graphic(PlaqueRect(root, i ? "HeroEmblem" : "RankBadge"), 46, 46, (float[]){1,1,1,1});
        Active(icon, false);
        Hold(&icons[i], icon);
        Object *label = Add(Get(PlaqueRect(root, i ? "HeroText" : "OverallText"), "get_gameObject"),
                            FindClass("TMPro", "TextMeshProUGUI"));
        if (!label) return NO;
        Hold(&texts[i], label);
        UnitySetProperty(label, "set_font", font);
        UnitySetProperty(label, "set_fontSize", &(float){36});
        UnitySetProperty(label, "set_raycastTarget", &(bool){false});
        UnitySetProperty(label, "set_enableWordWrapping", &(bool){false});
        UnitySetProperty(label, "set_color", (float[]){1,.87f,.65f,1});
    }
    return YES;
}

// The native banner already holds Assets/ScriptableObjects/Rank/RankBadge.asset.
static Object *SpriteTask(Object *banner, NSString *rank, Object *hero) {
    Object *reference = NULL;
    if (hero) {
        Object *manager = UnityService("TheBazaar", "HeroManager");
        const MethodInfo *metal = Overload(FindClass("TheBazaar", "HeroManager"), "GetHeroMetalImage",
                                           2, 0, unity.object_get_class(hero));
        if (!manager || !UnityUnboxBool(Call(metal, manager, (void *[]){unity.object_unbox(hero), &reference}, NULL)))
            return NULL;
    } else {
        Object *source = UnityFieldObject(banner, "_rankBadgeSO");
        ClassInfo *type = FindClass("BazaarGameShared.TempoNet.Enums", "ERank");
        Object *value = UnityNamedEnum(type, rank.UTF8String);
        if (source && value) reference = Call(Overload(FindClass("TheBazaar", "RankBadgeSO"),
            "GetRankBadge", 1, 0, type), source, (void *[]){unity.object_unbox(value)}, NULL);
    }
    Object *loader = UnityService("", "AssetLoader");
    Object *scope = UnityNamedEnum(FindClass("", "AssetScope"), "Global");
    if (!loader || !reference || !scope) return NULL;
    Object *method = UnityReflectedPair(unity.object_get_class(loader), "LoadSpriteAsyncByReference", false);
    return UnityInvokePair(method, loader, reference, scope);
}

static void Art(int i, Object *banner, NSString *key, Object *hero) {
    Object *icon = Target(icons[i]);
    if (!icon) return;
    if (![key isEqual:artKeys[i]] && (key || artKeys[i])) {
        Active(icon, false);
        artKeys[i] = [key copy];
        Hold(&tasks[i], key ? SpriteTask(banner, key, hero) : NULL);
        if (key && !tasks[i]) BPPDebugLog(@"rank", @"art=unavailable");
    }
    Object *task = Target(tasks[i]);
    if (!task || !UnityUnboxBool(Get(task, "get_IsCompleted"))) return;
    if (!UnityUnboxBool(Get(task, "get_IsCanceled")) && !UnityUnboxBool(Get(task, "get_IsFaulted"))) {
        Object *sprite = Get(task, "get_Result");
        if (UnityIsKind(sprite, FindClass("UnityEngine", "Sprite"))) {
            UnitySetProperty(icon, "set_sprite", sprite);
            Active(icon, true);
        }
    }
    Hold(&tasks[i], NULL);
}

static NSString *Canonical(NSString *name) {
    if ([name isEqual:@"Pygmalion"]) return @"Pygmalien";
    if ([name isEqual:@"Hero8"]) return @"TheDragons";
    return [name isEqual:@"Common"] ? nil : name;
}

static int Position(Object *ranking) {
    Object *value = Get(ranking, "get_Position");
    return (UnityBoxedInt(value) ?: UnityBoxedInt(UnityFieldObject(value, "value"))).intValue;
}

static BPPRankData ReadRank(NSString *selected, bool random, NSString **rank) {
    Object *session = UnityService("TheBazaar.Auth", "AccountSessionCoordinator");
    Object *rating = Get(session, "get_RatingRanking");
    Object *standing = Get(session, "get_RankStanding") ?: Get(rating, "get_Standing");
    *rank = UnityEnumName(Get(standing, "get_Rank"));
    if ([*rank isEqual:@"Unknown"]) *rank = nil;
    BPPRankData data = {.legendary = [*rank isEqual:@"Legendary"], .random = random,
        .division = UnityBoxedInt(Get(Get(standing, "get_Progress"), "get_Division")).intValue,
        .peak = UnityBoxedInt(Get(rating, "get_Score")).intValue, .position = Position(rating)};
    if (!selected.length || random) return data;
    Object *sdk = UnityFieldObject(session, "_sdk"), *ranking = NULL;
    Object *list = Get(sdk, "ListRankings");
    for (NSValue *entry in UnityObjectsInList(list, FindClass("Bazaar", "Ranking"))) {
        Object *item = entry.pointerValue;
        if (UnityIsKind(item, FindClass("Bazaar", "HeroRanking")) &&
            [Canonical(UnityEnumName(Get(item, "get_Hero"))) isEqual:selected]) {
            ranking = item;
            break;
        }
    }
    if (sdk && !ranking) {
        ClassInfo *type = FindClass("Bazaar", "Hero");
        Object *value = UnityNamedEnum(type, selected.UTF8String);
        if (value) ranking = Call(Overload(unity.object_get_class(sdk), "GetHeroRanking", 1, 0, type),
                                  sdk, (void *[]){unity.object_unbox(value)}, NULL);
    }
    data.hero = (BPPRankHeroRow){NULL, UnityBoxedInt(Get(ranking, "get_Score")).intValue,
                                 Position(ranking), true};
    return data;
}

// Save both sides of the last write. A later native refresh replaces the baseline.
@interface BPPRankOverride : NSObject {
@public
    GCHandle handle;
    NSString *original, *written;
    bool hidden, seen;
}
@end
@implementation BPPRankOverride
- (void)dealloc { Hold(&handle, NULL); }
@end
static NSMutableArray<BPPRankOverride *> *overrides;

static void RestoreUnused(void) {
    for (NSUInteger i = overrides.count; i > 0; --i) {
        BPPRankOverride *entry = overrides[i - 1];
        if (entry->seen) continue;
        Object *label = Target(entry->handle);
        if (Get(label, "get_gameObject") && [UnityManagedString(Get(label, "get_text")) isEqual:entry->written]) {
            Text(label, entry->original);
            if (entry->hidden) Active(label, true);
        }
        [overrides removeObjectAtIndex:i - 1];
    }
}

static void Override(Object *label, BPPRankMode mode, const BPPRankData *data, bool end,
                     bool legendary, int position, int division) {
    Object *go = Get(label, "get_gameObject");
    if (!go) return;
    BPPRankOverride *entry = nil;
    for (BPPRankOverride *item in overrides)
        if (Target(item->handle) == label) { entry = item; break; }
    if (!end && !UnityUnboxBool(Get(go, "get_activeSelf")) && !(entry && entry->hidden)) return;
    if (!entry) {
        entry = [BPPRankOverride new];
        Hold(&entry->handle, label);
        if (!overrides) overrides = [NSMutableArray array];
        [overrides addObject:entry];
    }
    NSString *current = UnityManagedString(Get(label, "get_text")) ?: @"";
    if (![current isEqual:entry->written]) entry->original = current;
    char out[64];
    const char *value = BPPRankLabel(out, mode, end, data, entry->original.UTF8String,
                                      legendary, position, division);
    entry->written = [NSString stringWithUTF8String:value];
    entry->seen = true;
    Text(label, entry->written);
    if (!end) {
        entry->hidden = !BPPRankVisible(mode, value);
        Active(label, !entry->hidden);
    }
}

void BPPRankDisplaySetMode(int mode) {
    if (mode < 0 || mode > BPPRankFixed) return;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:BPPRankDisplayMode];
    dirty = true;
    if (mode != BPPRankDual && plaque) DestroyPlaque();
    for (BPPRankOverride *item in overrides) item->seen = false;
    RestoreUnused();
}

void BPPRankDisplayTick(bool lobby, bool end, bool low, double now, Object *player) {
    if (!lobby && plaque) DestroyPlaque();
    if (!lobby && !end && displayOwner) Hold(&displayOwner, NULL);
    if (lobby || end) {
        if (!dirty && (!low || now < nextUpdate)) return;
        dirty = false;
        nextUpdate = now + .35;
    } else if (!overrides.count) return;
    for (BPPRankOverride *item in overrides) item->seen = false;
    BPPRankMode mode = BPPRankPreference(NSUserDefaults.standardUserDefaults);
    ClassInfo *type = mode && (lobby || end) ? (end ?
        FindClass("TheBazaar.UI.EndOfRun", "EndOfRunRankController") :
        FindClass("TheBazaar.UI.MainMenu", "MainMenuBaseView")) : NULL;
    Object *owner = Target(displayOwner);
    if (!UnityIsKind(owner, type) || !UnityUnboxBool(Get(owner, "get_isActiveAndEnabled"))) {
        owner = UnityActiveInstance(type);
        Hold(&displayOwner, owner);
    }
    // Only follow player-owned references. Never enumerate opponent transition banners.
    Object *banner = UnityFieldObject(owner, end ? "heroBannerController" : "_heroBanner");
    if (!UnityIsActiveInHierarchy(banner)) banner = NULL;
    if (plaque && (mode != BPPRankDual || !banner || banner != Target(bannerHandle) ||
                   !Get(Target(plaque), "get_gameObject"))) DestroyPlaque();
    if (owner && (banner || end)) {
        ClassInfo *data = FindClass("TheBazaar", "Data");
        bool active = end || UnityUnboxBool(UnityStaticProperty(data, "HasActiveRun"));
        Object *prefs = UnityStaticProperty(FindClassIn2("", "TheBazaar", "PlayerPreferences"), "Data");
        bool random = !active && UnityUnboxBool(Get(prefs, "get_RandomHeroEnabled"));
        Object *hero = (active ? Get(player, "get_Hero") : NULL) ?: UnityStaticProperty(data, "SelectedHero");
        NSString *rank = nil;
        NSString *selected = Canonical(UnityEnumName(hero));
        BPPRankData d = ReadRank(selected, random, &rank);
        d.hero.id = selected.UTF8String;
        if (lobby && mode == BPPRankDual && (rank || d.peak || d.hero.score || d.position)) {
            if (!plaque && !Build(banner)) DestroyPlaque();
            if (plaque) {
                BPPRankPlaque p = BPPRankCompact(d);
                Text(Target(texts[0]), [NSString stringWithUTF8String:p.overall]);
                Text(Target(texts[1]), [NSString stringWithUTF8String:p.hero]);
                Art(0, banner, rank, NULL);
                Art(1, banner, p.emblem ? UnityEnumName(hero) : nil, hero);
            }
        } else if (plaque) DestroyPlaque();
        if (banner && mode != BPPRankDual) {
            Override(UnityFieldObject(banner, "_leaderboardPositionLabel"), mode, &d, false, true, d.position, 0);
            Override(UnityFieldObject(banner, "_rankDivisionLabel"), mode, &d, false, false, 0, d.division);
        }
        if (end) {
            bool current = [UnityEnumName(UnityFieldObject(owner, "currentRank")) isEqual:@"Legendary"];
            bool legendary = current || [UnityEnumName(UnityFieldObject(owner, "postRunRank")) isEqual:@"Legendary"];
            int pos = UnityBoxedInt(UnityFieldObject(owner, current ? "currentLeaderboardPosition" :
                                                      "postRunLeaderboardPosition")).intValue;
            int div = UnityBoxedInt(UnityFieldObject(owner, "postRunRankDivision")).intValue;
            if (div <= 0) div = UnityBoxedInt(UnityFieldObject(owner, "currentRankDivision")).intValue;
            const char *fields[] = {"bigDisplay", "currentDisplay", "nextDisplay", "bigDisplaySwap"};
            for (int i = 0; i < (legendary ? 4 : 2); i++)
                Override(UnityFieldObject(UnityFieldObject(owner, fields[i]), "rankLabel"), mode, &d,
                         true, legendary, pos, div);
        }
    }
    RestoreUnused();
}
