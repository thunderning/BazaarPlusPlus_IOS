#import "ReplayCapture.h"
#import "ReplayTrace.h"
#include <string.h>

static const char *space = "BazaarGameShared.Infra.Messages.CombatSimEvents";

Object *BPPBoardSim(Object *board, BOOL *known) {
    *known = NO;
    if (!board || unity.object_get_class(board)!=FindClass("","BoardManager")) return NULL;
    FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(board),"_lastCombatSim");
    if (!field || (unity.field_get_flags(field) & 0x50)) return NULL;
    const Type *type = unity.field_get_type(field);
    ClassInfo *expected = FindClass(space,"CombatSim");
    if (!type || !expected || unity.class_from_type(type)!=expected || unity.class_is_valuetype(expected))
        return NULL;
    Object *sim = UnityFieldObject(board,"_lastCombatSim");
    *known = !sim || unity.object_get_class(sim)==expected;
    return *known ? sim : NULL;
}

// Similar to UnityObjectsInList, but strict about null elements, with no
// CopyTo fallback or per-item boxing. Only the three declared List<T> fields.
typedef struct { Object *const *items; int count; } RefList;
static BOOL ReadList(Object *list, ClassInfo *type, int limit, RefList *out) {
    if (!type || !list || strcmp(unity.class_get_name(unity.object_get_class(list)) ?: "", "List`1")) return NO;
    int32_t count;
    if (!UnityFieldInt32(list,"_size",&count) || count<0 || count>limit) return NO;
    Object *array = UnityFieldObject(list,"_items");
    ClassInfo *cls = array ? unity.object_get_class(array) : NULL;
    if (!cls || unity.class_get_rank(cls)!=1 || unity.class_get_element_class(cls)!=type ||
        unity.class_is_valuetype(type) || (uint32_t)count>unity.array_length(array)) return NO;
    out->items = (void *)((uint8_t *)array+unity.array_object_header_size());
    out->count = count;
    return YES;
}

static int Side(Object *value) {
    NSString *name = UnityEnumName(value);
    return [name isEqual:@"Player"] ? 0 : [name isEqual:@"Opponent"] ? 1 : -1;
}

static BOOL Append(NSMutableData *data, BPPTraceEvent row) {
    if (data.length >= BPPMaxEvents*sizeof row) return NO;
    [data appendBytes:&row length:sizeof row];
    return YES;
}

static NSString *CardID(Object *box) {
    if (!box || unity.object_get_class(box)!=FindClass("BazaarGameShared.Domain.Core","InstanceId")) return nil;
    NSString *key = UnityManagedString(UnityFieldObject(box,"<Value>k__BackingField"));
    return key.length && key.length<=128 ? key : nil;
}

static int DictionaryCount(Object *dict) {
    if (!dict || strcmp(unity.class_get_name(unity.object_get_class(dict)) ?: "", "Dictionary`2")) return -1;
    int32_t n;
    return UnityUnboxInt32(Get(dict,"get_Count"),&n) && n>=0 && n<=4096 ? n : -1;
}

// One reward-state sample. Never look through _sequence. A partial or
// ambiguous spawn index cannot establish ownership of a card.
static NSDictionary *SpawnSides(Object *replay, NSString **status) {
    *status = @"回放集合未知";
    if (!replay || unity.object_get_class(replay)!=FindClass("TheBazaar","ReplayState")) return nil;
    Object *collection = UnityFieldObject(replay,"_combatCollection");
    if (!collection || unity.object_get_class(collection)!=FindClass("TheBazaar","ReplayCardCollection")) return nil;
    Object *spawn = UnityFieldObject(collection,"SpawnEvents");
    Object *player = UnityFieldObject(collection,"Player");
    const char *ns = "BazaarGameShared.Infra.Messages.GameSimEvents";
    int count = DictionaryCount(spawn);
    int attrs = player && unity.object_get_class(player)==FindClass(ns,"SimUpdatePlayer")
        ? DictionaryCount(UnityFieldObject(player,"Attributes")) : -1;
    *status = [NSString stringWithFormat:@"生成 %d 移除 %d 卡更新 %d 玩家属性 %d",count,
        DictionaryCount(UnityFieldObject(collection,"DespawnEvents")),
        DictionaryCount(UnityFieldObject(collection,"CardUpdates")),attrs];
    if (count<=0 || count>128) return nil;
    ClassInfo *type = FindClass(ns,"GameSimEventCardSpawned");
    if (!type || unity.class_is_valuetype(type)) return nil;
    NSArray *values = UnityObjectsInList(Get(spawn,"get_Values"),type);
    if (values.count!=(NSUInteger)count) return nil;
    NSMutableDictionary *sides = [NSMutableDictionary dictionary];
    for (NSValue *entry in values) {
        Object *event = entry.pointerValue;
        if (!event || unity.object_get_class(event)!=type) return nil;
        NSString *key = UnityManagedString(UnityFieldObject(event,"<InstanceId>k__BackingField"));
        int side = Side(UnityFieldObject(event,"<CombatantId>k__BackingField"));
        if (!key.length || key.length>128 || side<0 || [sides objectForKey:key]) return nil;
        [sides setObject:@((side+1)*256) forKey:key];
    }
    return sides;
}

static unsigned Alias(NSMutableDictionary *aliases, NSDictionary *sides, NSString *key) {
    if (!key) return 0;
    NSNumber *number = [aliases objectForKey:key];
    if (number) return number.unsignedIntValue;
    if (aliases.count>=255) return 0;
    unsigned value = (unsigned)aliases.count+1 + [[sides objectForKey:key] unsignedIntValue];
    [aliases setObject:@(value) forKey:key];
    return value;
}

static BPPTraceEvent Effect(Object *event, int frame, NSMutableDictionary *aliases, NSDictionary *sides) {
    BPPTraceEvent row = {.frame=frame,.kind=BPPEffect};
    Object *action = UnityFieldObject(event,"<ActionType>k__BackingField");
    if (action && unity.object_get_class(action)==FindClass("BazaarGameShared.Domain.Effect","EActionCommandType")) {
        NSArray *names = @[@"CardCharge",@"CardDestroy",@"CardFreeze",@"CardHaste",@"CardReload",@"CardSlow",
            @"CardTransform",@"PlayerBurnApply",@"PlayerDamage",@"PlayerHeal",@"PlayerPoisonApply",
            @"PlayerRegenApply",@"PlayerShieldApply",@"PlayerRageApply",@"CardForceUse",@"CardEnchant",
            @"CardModifyAttribute",@"PlayerModifyAttribute"];
        NSString *name = UnityEnumName(action);
        NSUInteger index = name ? [names indexOfObject:name] : NSNotFound;
        if (index<BPPActionCount) row.flags = index+1;
    }
    unsigned from = Alias(aliases,sides,CardID(UnityFieldObject(event,"<Source>k__BackingField")));
    Object *target = UnityFieldObject(event,"<Target>k__BackingField");
    unsigned to = 0;
    const char *ns = "BazaarGameShared.Infra.Messages.Shared";
    if (target && unity.object_get_class(target)==FindClass(ns,"EffectTargetCard"))
        to = Alias(aliases,sides,CardID(UnityFieldObject(target,"Target")));
    else if (target && unity.object_get_class(target)==FindClass(ns,"EffectTargetPlayer")) {
        int side = Side(UnityFieldObject(target,"Target"));
        if (side>=0) to = BPPPlayerTarget+side;
    }
    row.amount = (int32_t)(from | (to<<16));
    return row;
}

// Optional diagnostics are bounded separately. Keep the base event sequence
// even if a dictionary cannot be copied or a long combat exhausts the budget.
typedef struct {
    int remaining, omitted, players, cards;
    NSTimeInterval deadline;
} UpdateBudget;

static NSArray *Updates(Object *dict, const char *name, UpdateBudget *budget) {
    if (!dict) return nil;
    if (budget->remaining && NSProcessInfo.processInfo.systemUptime>budget->deadline)
        budget->remaining = 0;
    if (!budget->remaining) { budget->omitted++; return nil; }
    budget->remaining--;
    int count = DictionaryCount(dict);
    if (!count) return nil;
    ClassInfo *type = FindClass(space,name);
    if (count>0 && count<=128 && type && !unity.class_is_valuetype(type)) {
        NSArray *items = UnityObjectsInList(Get(dict,"get_Values"),type);
        if (items.count==(NSUInteger)count) return items;
    }
    budget->omitted++;
    return nil;
}

static void Attributes(NSMutableData *data, Object *owner, unsigned frame, BOOL card,
                       unsigned actor, UpdateBudget *budget) {
    const char *name = card ? "CombatSimCardAttributeUpdate" : "CombatSimPlayerAttributeUpdate";
    NSArray *items = Updates(UnityFieldObject(owner,"Attributes"),name,budget);
    if (!items.count) return;
    NSArray *fields = card ? @[@"Ammo",@"Freeze",@"Haste",@"Slow",@"DamageAmount"]
                           : @[@"Health",@"HealthMax",@"Shield",@"Burn",@"Poison",@"HealthRegen",@"Rage"];
    ClassInfo *type = FindClass("BazaarGameShared.Domain.Core.Types",card ? "ECardAttributeType" : "EPlayerAttributeType");
    for (NSValue *entry in items) {
        Object *change = entry.pointerValue;
        if (!change || unity.object_get_class(change)!=FindClass(space,name)) continue;
        Object *attribute = UnityFieldObject(change,"AttributeType");
        if (!attribute || unity.object_get_class(attribute)!=type) continue;
        NSString *key = UnityEnumName(attribute);
        NSUInteger index = key ? [fields indexOfObject:key] : NSNotFound;
        if (index==NSNotFound) continue;
        BPPTraceEvent row = {.frame=frame, .kind=card ? BPPCardValue+index : BPPPlayerValue,
                             .flags=card ? actor & 255 : 2*index+actor};
        if (!UnityFieldInt32(change,"CurrentValue",&row.amount) || !Append(data,row)) {
            budget->omitted++;
            continue;
        }
        if (card) budget->cards++; else budget->players++;
    }
}

NSData *BPPProjectSim(Object *sim, Object *replay, unsigned *frames, BOOL *won, NSString **reason) {
    *reason = @"胜负字段";
    if (!sim || unity.object_get_class(sim)!=FindClass(space,"CombatSim")) return nil;
    int winner = Side(UnityFieldObject(sim,"Winner"));
    if (winner<0 || Side(UnityFieldObject(sim,"Loser"))!=1-winner) return nil;
    *won = winner==0;
    *reason = @"Frames";
    ClassInfo *frameType = FindClass(space,"CombatSimFrame");
    ClassInfo *eventType = FindClass(space,"ICombatSimEvent");
    ClassInfo *playerType = FindClass(space,"CombatSimPlayerUpdate");
    ClassInfo *healthType = FindClass(space,"CombatSimPlayerHealthAdjustment");
    RefList sequence;
    if (!ReadList(UnityFieldObject(sim,"Frames"),frameType,BPPMaxFrames,&sequence) || !sequence.count) return nil;
    *frames = sequence.count;
    // Stable v1 codes in T9634..9648 declaration order.
    static const char *names[] = {
        "CombatSimEventCardActionCostSpent", "CombatSimEventCardAttributeDeleted",
        "CombatSimEventCardQuestCompleted", "CombatSimEventCardQuestUpdated",
        "CombatSimEventCardTransformed", "CombatSimEventCardTransformReverted",
        "CombatSimEventEffectAuraExecuted", "CombatSimEventEffectExecuted",
        "CombatSimEventEffectTriggered", "CombatSimEventCombatantDied",
        "CombatSimEventSandstormCountdownStarted", "CombatSimEventSandstormStarted",
        "CombatSimEventMonsterGoldReceived", "CombatSimEventMonsterXpReceived", "CombatSimEventCardEnchanted"
    };
    ClassInfo *kinds[BPPHealth];
    for (int k=1;k<BPPHealth;k++) kinds[k]=FindClass(space,names[k-1]);
    NSMutableData *data = [NSMutableData data];
    NSString *status;
    NSDictionary *sides = SpawnSides(replay,&status);
    NSMutableDictionary *aliases = [NSMutableDictionary dictionary];
    UpdateBudget budget = {.remaining=2048, .deadline=NSProcessInfo.processInfo.systemUptime+0.020};
    NSMutableData *extra = [NSMutableData data];
    int deaths = 0, actions = 0, sources = 0, targets = 0;
    for (int i=0;i<sequence.count;i++) {
        Object *frame = sequence.items[i];
        *reason = @"帧类型";
        if (!frame || unity.object_get_class(frame)!=frameType) return nil;
        RefList events;
        *reason = @"Events";
        if (!ReadList(UnityFieldObject(frame,"Events"),eventType,BPPMaxEvents,&events)) return nil;
        for (int j=0;j<events.count;j++) {
            Object *event = events.items[j];
            if (!event) return nil;
            ClassInfo *cls = unity.object_get_class(event);
            int kind = 1;
            while (kind<BPPHealth && kinds[kind]!=cls) kind++;
            *reason = @"事件类型或数量";
            if (kind==BPPHealth) return nil;
            BPPTraceEvent row = {.frame=i,.kind=kind};
            if (kind==BPPEffect) {
                @autoreleasepool {
                    row = Effect(event,i,aliases,sides);
                    actions += row.flags!=0;
                    sources += (row.amount & 65535)!=0;
                    targets += (row.amount >> 16)!=0;
                }
            }
            if (kind==BPPDeath) {
                *reason = @"死亡方";
                if (Side(UnityFieldObject(event,"<CombatantId>k__BackingField"))!=1-winner) return nil;
                row.flags = 1-winner;
                deaths++;
            }
            if (!Append(data,row)) return nil;
        }
        for (int side=0;side<2;side++) {
            *reason = @"双方更新";
            Object *player = UnityFieldObject(frame,side ? "OpponentUpdates" : "PlayerUpdates");
            if (!player) continue;
            if (unity.object_get_class(player)!=playerType) return nil;
            @autoreleasepool { Attributes(extra,player,i,NO,side,&budget); }
            RefList health;
            *reason = @"HealthAdjustments";
            if (!ReadList(UnityFieldObject(player,"HealthAdjustments"),healthType,BPPMaxEvents,&health)) return nil;
            for (int j=0;j<health.count;j++) {
                Object *change = health.items[j];
                BPPTraceEvent row = {.frame=i,.kind=BPPHealth};
                BOOL crit, reduced;
                *reason = @"生命变化字段或数量";
                if (!change || unity.object_get_class(change)!=healthType ||
                    !UnityFieldInt32(change,"Amount",&row.amount) ||
                    !UnityFieldBool(change,"IsCrit",&crit) || !UnityFieldBool(change,"IsDamageReduced",&reduced))
                    return nil;
                row.flags = side | (crit<<1) | (reduced<<2);
                if (!Append(data,row)) return nil;
            }
        }
        @autoreleasepool {
            NSArray *cards = Updates(UnityFieldObject(frame,"CardUpdates"),"CombatSimCardUpdate",&budget);
            for (NSValue *entry in cards) {
                Object *update = entry.pointerValue;
                if (!update || unity.object_get_class(update)!=FindClass(space,"CombatSimCardUpdate")) continue;
                unsigned actor = Alias(aliases,sides,CardID(UnityFieldObject(update,"CardInstanceId")));
                if (actor) Attributes(extra,update,i,YES,actor,&budget);
            }
        }
    }
    if (extra.length && data.length+extra.length<=BPPMaxEvents*sizeof(BPPTraceEvent)) {
        const BPPTraceEvent *base = data.bytes, *values = extra.bytes;
        NSUInteger n = data.length/sizeof(*base), m = extra.length/sizeof(*values);
        NSMutableData *merged = [NSMutableData dataWithLength:data.length+extra.length];
        BPPTraceEvent *out = merged.mutableBytes;
        for (NSUInteger i=0,j=0; i<n || j<m;)
            *out++ = j==m || (i<n && base[i].frame<=values[j].frame) ? base[i++] : values[j++];
        data = merged;
    } else if (extra.length) {
        budget.omitted++;
        budget.players = budget.cards = 0;
    }
    status = [status stringByAppendingFormat:@" · 属性实录 玩家 %d 卡 %d%@",budget.players,budget.cards,
        budget.omitted ? @"（部分跳过）" : @""];
    *reason = deaths==1 ? [NSString stringWithFormat:@"%@ · 映射 %lu · 动作 %d 来源 %d 目标 %d",
        status,(unsigned long)sides.count,actions,sources,targets] : @"死亡事件数";
    return deaths==1 ? [data copy] : nil;
}
