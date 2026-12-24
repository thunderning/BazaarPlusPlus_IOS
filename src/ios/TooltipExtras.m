#import "TooltipExtras.h"
#import "QoL.h"
#import <dlfcn.h>

#define Field UnityFieldObject

static BOOL Named(Object *value, const char *name) {
    return value && !strcmp(unity.class_get_name(unity.object_get_class(value)), name);
}

static NSString *Source(Object *model, BOOL *exclude) {
    if (!model) return nil;
    NSString *section = nil;
    for (int i = 0; i < 2; i++) {
        Object *values = Get(Get(model, i ? "get_Abilities" : "get_Auras"), "get_Values");
        ClassInfo *type = FindClass("BazaarGameShared.Domain.Effect", i ? "TCardAbility" : "TCardAura");
        for (NSValue *entry in UnityObjectsInList(values, type)) {
            Object *action = Get(entry.pointerValue, "get_Action");
            if (Named(action, i ? "TActionCardAddTagsBySource" : "TAuraActionCardAddTagsBySource")) {
                *exclude = NO;
                return @"Self";
            }
            if (section || i || !Named(action, "TAuraActionCardModifyAttribute")) continue;
            Object *value = Get(action, "get_Value");
            if (!Named(value, "TReferenceValueCardTagCount") || !UnityUnboxBool(Get(value, "get_Distinct"))) continue;
            Object *target = Get(value, "get_Target");
            if (!Named(target, "TTargetCardSection")) continue;
            section = UnityEnumName(Get(target, "get_TargetSection"));
            *exclude = UnityUnboxBool(Get(target, "get_ExcludeSelf"));
        }
    }
    return section;
}

static NSString *Missing(Object *card, Object *model, Object *enchant, Object *player,
                         NSString *language, BPPReadTags readTags) {
    BOOL exclude = NO;
    NSString *section = Source(model, &exclude) ?: Source(enchant, &exclude);
    if (!section) return nil;
    ClassInfo *tag = FindClass("BazaarGameShared.Domain.Core.Types", "ECardTag");
    NSMutableSet *present = [NSMutableSet set];
    if ([section isEqual:@"Self"]) {
        NSArray *tags = readTags(Get(card, "get_Tags"), tag);
        if (!tags) return nil;
        [present addObjectsFromArray:tags];
    } else {
        BOOL both = [section isEqual:@"SelfHandAndStash"];
        BOOL hand = both || [section isEqual:@"SelfHand"], stash = both || [section isEqual:@"SelfStash"];
        if (!player || (!hand && !stash)) return nil;
        for (int i = 0; i < 2; i++) {
            if (!(i ? stash : hand)) continue;
            Object *items = Get(Get(player, i ? "get_Stash" : "get_Hand"), "GetItems");
            NSArray *cards = UnityObjectsInList(items, FindClass("BazaarGameClient.Domain.Models.Cards", "Card"));
            if (!cards) return nil;
            for (NSValue *v in cards) {
                Object *owned = v.pointerValue;
                if (exclude && owned == card) continue;
                NSArray *tags = readTags(Get(owned, "get_Tags"), tag);
                if (!tags) return nil;
                [present addObjectsFromArray:tags];
            }
        }
    }
    return QoLMissing(present, language);
}

typedef struct { float left, top, right, bottom; } Margins;
@interface BPPLabelEdit : NSObject {
@public
    GCHandle label, group, activated;
    NSString *original, *written;
    Margins margin;
    float spacing;
    BOOL styled;
}
@end
@implementation BPPLabelEdit
- (void)dealloc {
    if (label) unity.gchandle_free(label);
    if (group) unity.gchandle_free(group);
    if (activated) unity.gchandle_free(activated);
}
@end

static NSMutableDictionary<NSValue *, BPPLabelEdit *> *edits;
static NSString *Current(Object *label) {
    return UnityManagedString(Get(label, "get_text"));
}

static void Restore(BPPLabelEdit *edit) {
    Object *label = unity.gchandle_get_target(edit->label);
    NSString *current = Current(label);
    if (!current) return;
    if ([current isEqual:edit->written]) {
        UnitySetArg(label, "set_text", unity.string_new(edit->original.UTF8String));
        if (edit->activated) {
            bool off = false;
            UnitySetArg(unity.gchandle_get_target(edit->activated), "SetActive", &off);
        }
    }
    if (edit->styled) {
        UnitySetArg(label, "set_margin", &edit->margin);
        UnitySetArg(label, "set_lineSpacing", &edit->spacing);
    }
    if (edit->group) Get(unity.gchandle_get_target(edit->group), "ForceRebuildLayout");
}

static void Present(Object *label, Object *group, NSMutableSet *seen, NSString *(^format)(NSString *)) {
    NSString *current = Current(label);
    if (!current) return;
    NSValue *key = [NSValue valueWithPointer:label];
    BPPLabelEdit *edit = edits[key];
    NSString *base = edit ? QoLBase(current, edit->original, edit->written) : current;
    NSString *next = format(base);
    if (!next.length || [next isEqual:base]) return;
    [seen addObject:key];
    if (edit && [current isEqual:next] && [edit->written isEqual:next]) return;
    if (edit) Restore(edit);
    edit = [BPPLabelEdit new];
    edit->label = unity.gchandle_new(label, false);
    if (!edit->label) { [edits removeObjectForKey:key]; return; }
    edit->original = base;
    edit->written = next;
    edits[key] = edit;
    UnitySetArg(label, "set_text", unity.string_new(next.UTF8String));
    if (group) {
        edit->group = unity.gchandle_new(group, false);
        Object *box = Get(label, "get_margin");
        if (Named(box, "Vector4") && UnityUnboxFloat(Get(label, "get_lineSpacing"), &edit->spacing)) {
            edit->styled = YES;
            Margins m = edit->margin = *(Margins *)unity.object_unbox(box);
            m.top *= .5f;
            m.bottom *= .5f;
            UnitySetArg(label, "set_margin", &m);
            if (![next.lowercaseString containsString:@"<sprite"]) {
                float spacing = edit->spacing + 12;
                UnitySetArg(label, "set_lineSpacing", &spacing);
            }
        }
        Get(group, "ForceRebuildLayout");
    }
    BPPDebugLog(@"tooltip", group ? @"reward applied" : @"label applied");
}

// 13629 CardTooltipData.RenderQuestTooltips(ref tooltips, ETooltipType).
static NSString *Reward(Object *data, Object *tooltips, const char *kind) {
    if (!data || !tooltips || !Named(data, "CardTooltipData")) return nil;
    ClassInfo *type = FindClass("BazaarGameShared.Domain.Tooltips", "ETooltipType");
    const MethodInfo *method = Overload(unity.object_get_class(data), "RenderQuestTooltips", 2, 1, type);
    bool (*byref)(const Type *) = dlsym(RTLD_DEFAULT, "il2cpp_type_is_byref");
    if (!method || !type || !byref || !byref(unity.method_get_param(method, 0)) ||
        byref(unity.method_get_param(method, 1)) ||
        unity.class_from_type(unity.method_get_return_type(method)) != FindClass("System", "String")) return nil;
    ClassInfo *list = unity.class_from_type(unity.method_get_param(method, 0));
    if (!list || unity.class_is_valuetype(list) || !UnityIsKind(tooltips, list)) return nil;
    Object *mode = UnityNamedEnum(type, kind);
    if (!mode) return nil;
    void *args[] = {&tooltips, unity.object_unbox(mode)};
    return UnityManagedString(Call(method, data, args, NULL));
}

static void Quests(Object *controller, Object *data, NSMutableSet *seen) {
    NSArray *groups = UnityObjectsInList(Field(controller, "_questGroups"), FindClass("TheBazaar.UI.Tooltips", "TooltipQuestGroup"));
    if (!groups.count) return;
    NSArray *models = UnityObjectsInList(Field(controller, "_questData"), FindClass("TheBazaar", "CardQuestGroupData"));
    for (NSUInteger i = 0; i < MIN(groups.count, models.count); i++) {
        Object *group = [groups[i] pointerValue];
        if (!UnityIsActiveInHierarchy(group)) continue;
        NSArray *views = UnityObjectsInList(Field(group, "_entries"), FindClass("TheBazaar.UI.Tooltips", "TooltipQuestEntry"));
        NSArray *entries = UnityObjectsInList(Field([models[i] pointerValue], "Entries"), FindClass("TheBazaar", "CardQuestEntryData"));
        for (NSUInteger j = 0; j < MIN(views.count, entries.count); j++) {
            Object *view = [views[j] pointerValue];
            if (!UnityIsActiveInHierarchy(view)) continue;
            Object *entry = Get([entries[j] pointerValue], "get_QuestEntry");
            Object *tips = Get(Get(Get(entry, "get_Reward"), "get_Localization"), "get_Tooltips");
            if (!tips) continue;
            Present(Field(view, "_descriptionText"), group, seen, ^NSString *(NSString *base) {
                return QoLReward(base, Reward(data, tips, "Passive"), Reward(data, tips, "Active"));
            });
        }
    }
}

void BPPTooltipExtras(Object *controller, Object *card, Object *data, Object *model,
    Object *enchant, Object *player, Object *effect, NSString *language, BPPReadTags readTags) {
    if (!card && !edits.count) return;
    if (!edits) edits = [NSMutableDictionary dictionary];
    NSMutableSet *seen = [NSMutableSet set];
    if (card) {
        if ([NSUserDefaults.standardUserDefaults boolForKey:BPPNames]) {
            NSString *title = UnityManagedString(Get(Get(Get(model, "get_Localization"), "get_Title"), "get_Text"));
            Present(Field(controller, "headerText"), NULL, seen, ^NSString *(NSString *base) {
                return QoLTitle(base, title);
            });
        }
        Object *passive = Field(effect, "textObject");
        NSString *missing = passive ? Missing(card, model, enchant, player, language, readTags) : nil;
        if (missing) {
            Present(passive, NULL, seen, ^NSString *(NSString *base) {
                return QoLAppendMissing(base, missing);
            });
            NSValue *key = [NSValue valueWithPointer:passive];
            BPPLabelEdit *edit = edits[key];
            Object *go = Get(effect, "get_gameObject");
            Object *active = Get(go, "get_activeSelf");
            if (edit && [seen containsObject:key] && UnityIsClass(active, "Boolean") && !UnityUnboxBool(active)) {
                if (!edit->activated) edit->activated = unity.gchandle_new(go, false);
                bool on = true;
                if (edit->activated) UnitySetArg(go, "SetActive", &on);
            }
        }
        Quests(controller, data, seen);
    }
    for (NSValue *key in edits.allKeys) {
        if ([seen containsObject:key]) continue;
        Restore(edits[key]);
        [edits removeObjectForKey:key];
    }
}
