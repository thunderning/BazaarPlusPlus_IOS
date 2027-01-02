#import "NativePresentation.h"
#import "UnityRuntime.h"

static BOOL Alive(Object *asset) {
    ClassInfo *base = FindClass("UnityEngine", "Object");
    if (!UnityIsKind(asset, base)) return NO;
    const MethodInfo *op = Overload(base, "op_Implicit", 1, 0, base);
    return op && (unity.method_get_flags(op, NULL) & 0x10) &&
        UnityUnboxBool(Call(op, NULL, (void *[]){asset}, NULL));
}

static unsigned EnableChain(Object *chain, BOOL chineseRule) {
    unsigned changed = 0;
    ClassInfo *reference = FindClass("UnityEngine.AddressableAssets", "AssetReference");
    ClassInfo *fontType = FindClass("TMPro", "TMP_FontAsset");
    for (NSValue *entry in UnityObjectsInList(chain, reference)) {
        Object *font = Get(entry.pointerValue, "get_Asset");
        BOOL loaded = UnityIsKind(font, fontType) && Alive(font);
        if (!loaded) continue;
        Object *mode = Get(font, "get_atlasPopulationMode");
        Object *multi = Get(font, "get_isMultiAtlasTexturesEnabled");
        int32_t population;
        if (!UnityIsKind(mode, FindClass("TMPro", "AtlasPopulationMode")) ||
            !UnityReadInt32(mode, &population) || !UnityIsClass(multi, "Boolean") ||
            !BPPFontEligible(loaded, chineseRule, population, UnityUnboxBool(multi))) continue;
        const MethodInfo *setter = Overload(fontType, "set_isMultiAtlasTexturesEnabled", 1, 0,
                                            FindClass("System", "Boolean"));
        if (!setter || (unity.method_get_flags(setter, NULL) & 0x10)) continue;
        bool yes = true;
        BOOL ok = NO;
        Call(setter, font, (void *[]){&yes}, &ok);
        if (ok && UnityUnboxBool(Get(font, "get_isMultiAtlasTexturesEnabled"))) changed++;
    }
    return changed;
}

static unsigned EnableLoaded(void) {
    const char *ns = "TheBazaar.Localization";
    Object *cfg = UnityStaticFieldObject(FindClass(ns, "NotoFontFallbackRuntime"), "_configuration");
    ClassInfo *owner = FindClass(ns, "FontFallbackConfiguration");
    if (!UnityIsKind(cfg, owner) || !Alive(cfg)) return 0;
    const MethodInfo *lookup = Overload(owner, "TryGetRuleForLocale", 2, 0, FindClass("System", "String"));
    const Type *result = lookup ? unity.method_get_return_type(lookup) : NULL;
    if (!result || (unity.method_get_flags(lookup, NULL) & 0x10) ||
        unity.class_from_type(result) != FindClass("System", "Boolean")) return 0;
    const Type *outType = unity.method_get_param(lookup, 1);
    Object *type = outType ? unity.type_get_object(outType) : NULL;
    if (!UnityUnboxBool(Get(type, "get_IsByRef"))) return 0;
    ClassInfo *ruleType = unity.class_from_type(outType);
    if (!ruleType || unity.class_is_valuetype(ruleType) ||
        strcmp(unity.class_get_name(ruleType) ?: "", "LocaleFallbackRule")) return 0;
    Object *rule = NULL, *locale = unity.string_new("zh-CN");
    if (!locale || !UnityUnboxBool(Call(lookup, cfg, (void *[]){locale, &rule}, NULL)) ||
        !UnityIsKind(rule, ruleType)) return 0;
    // A default rule can be returned even if this locale was not configured.
    Object *fallback = Get(rule, "get_IsDefault");
    const MethodInfo *matches = Overload(ruleType, "MatchesLanguageCode", 1, 0, FindClass("System", "String"));
    if (!UnityIsClass(fallback, "Boolean") || UnityUnboxBool(fallback) || !matches ||
        (unity.method_get_flags(matches, NULL) & 0x10)) return 0;
    BOOL chineseRule = UnityUnboxBool(Call(matches, rule, (void *[]){locale}, NULL));
    if (!chineseRule) return 0;
    unsigned count = EnableChain(Get(rule, "get_NotoSansFallbacksOrdered"), chineseRule);
    return count + EnableChain(Get(rule, "get_NotoSerifFallbacksOrdered"), chineseRule);
}

// FastAction<bool,Object> has no verified Invoke trampoline here. Only revisit
// already loaded references during bounded windows after scene/locale changes.
void BPPFontTick(NSString *scene, double now) {
    static NSString *lastScene, *language;
    static FontRetry retry;
    static double poll;
    if (!NSThread.isMainThread) return;
    @try {
        BOOL reset = scene.length && ![scene isEqual:lastScene];
        if (reset) lastScene = [scene copy];
        if (reset || now >= poll) {
            poll = now + 1;
            Object *prefs = UnityStaticProperty(FindClassIn2("", "TheBazaar", "PlayerPreferences"), "Data");
            NSString *code = UnityManagedString(Get(prefs, "get_LanguageCode"));
            if (code.length && ![code isEqual:language]) {
                language = [code copy];
                reset = YES;
            }
        }
        if (!BPPFontAttempt(&retry, now, reset)) return;
        unsigned changed = EnableLoaded();
        if (changed || retry.attempts == 7)
            BPPDebugLog(@"fonts", [NSString stringWithFormat:@"attempt=%u enabled=%u", retry.attempts, changed]);
    } @catch (NSException *exception) { BPPDebugLog(@"fonts", @"fallback=failed"); }
}
