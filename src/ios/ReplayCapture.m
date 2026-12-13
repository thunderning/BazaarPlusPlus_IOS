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

NSData *BPPProjectSim(Object *sim, unsigned *frames, BOOL *won, NSString **reason) {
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
    int deaths = 0;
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
    }
    *reason = @"死亡事件数";
    return deaths==1 ? [data copy] : nil;
}
