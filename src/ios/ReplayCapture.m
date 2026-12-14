#import "ReplayCapture.h"
#import "ReplayTrace.h"
#include <string.h>
#include <time.h>

static const char *space = "BazaarGameShared.Infra.Messages.CombatSimEvents";

// Projection is main-thread only. Cache only IL2CPP metadata, never managed
// objects. Each expansion has a constant class name, even for generic lists
// the field cache is keyed by the exact closed owner class.
#define CachedClass(ns,name) ({ static ClassInfo *cls; static BOOL tried; if (!tried) { cls=FindClass(ns,name); tried=YES; } cls; })

typedef struct {
    ClassInfo *owner, *type;
    FieldInfo *field;
    size_t offset;
    const char *name;
} Slot;

static Slot *Resolve(ClassInfo *owner, const char *name) {
    static Slot table[256];
    if (!owner) return NULL;
    // All callers use literals with static storage. Compare their addresses.
    unsigned index = ((uintptr_t)owner/16 ^ (uintptr_t)name) & 255;
    for (unsigned i=0;i<256;i++) {
        Slot *slot = &table[(index+i)&255];
        if (!slot->owner) {
            slot->owner = owner;
            slot->name = name;
            FieldInfo *field = unity.class_get_field_from_name(owner,name);
            if (!field || (unity.field_get_flags(field)&0x50)) return NULL;
            const Type *type = unity.field_get_type(field);
            slot->type = type ? unity.class_from_type(type) : NULL;
            if (!slot->type) return NULL;
            slot->offset = unity.field_get_offset(field);
            slot->field = field;
        }
        if (slot->owner==owner && slot->name==name) return slot->field ? slot : NULL;
    }
    return NULL;
}

static Object *Reference(Object *o, const char *name) {
    Slot *s = o ? Resolve(unity.object_get_class(o),name) : NULL;
    if (!s) return NULL;
    if (unity.class_is_valuetype(s->type)) return unity.field_get_value_object(s->field,o);
    Object *value;
    if (s->offset<2*sizeof(void *)) return NULL;
    memcpy(&value,(uint8_t *)o+s->offset,sizeof value);
    return value;
}

static BOOL Scalar(Object *o, const char *name, ClassInfo *type, void *out, size_t size) {
    Slot *s = o ? Resolve(unity.object_get_class(o),name) : NULL;
    if (!s || s->type!=type || s->offset<2*sizeof(void *)) return NO;
    memcpy(out,(uint8_t *)o+s->offset,size);
    return YES;
}
static BOOL Integer(Object *o, const char *name, int32_t *out) {
    return Scalar(o,name,CachedClass("System","Int32"),out,4);
}
static BOOL BooleanField(Object *o, const char *name, BOOL *out) {
    uint8_t raw;
    if (!Scalar(o,name,CachedClass("System","Boolean"),&raw,1) || raw>1) return NO;
    *out = raw!=0;
    return YES;
}

static double NowSeconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC,&t);
    return t.tv_sec + t.tv_nsec*1e-9;
}

Object *BPPBoardSim(Object *board, BOOL *known) {
    *known = NO;
    if (!board || unity.object_get_class(board)!=CachedClass("","BoardManager")) return NULL;
    Slot *field = Resolve(unity.object_get_class(board),"_lastCombatSim");
    ClassInfo *expected = CachedClass(space,"CombatSim");
    if (!field || field->type!=expected || unity.class_is_valuetype(expected)) return NULL;
    Object *sim = Reference(board,"_lastCombatSim");
    *known = !sim || unity.object_get_class(sim)==expected;
    return *known ? sim : NULL;
}

// Similar to UnityObjectsInList, but strict about null elements, with no
// CopyTo fallback or per-item boxing. Only the three declared List<T> fields.
typedef struct { Object *const *items; int count; } RefList;
static BOOL ReadList(Object *list, ClassInfo *type, int limit, RefList *out) {
    if (!type || !list || strcmp(unity.class_get_name(unity.object_get_class(list)) ?: "", "List`1")) return NO;
    int32_t count;
    if (!Integer(list,"_size",&count) || count<0 || count>limit) return NO;
    Object *array = Reference(list,"_items");
    ClassInfo *cls = array ? unity.object_get_class(array) : NULL;
    if (!cls || unity.class_get_rank(cls)!=1 || unity.class_get_element_class(cls)!=type ||
        unity.class_is_valuetype(type) || (uint32_t)count>unity.array_length(array)) return NO;
    out->items = (void *)((uint8_t *)array+unity.array_object_header_size());
    out->count = count;
    return YES;
}

static BOOL EnumField(Object *o, const char *name, ClassInfo *expected, int32_t *out) {
    Slot *s = Resolve(unity.object_get_class(o),name);
    if (!s || !expected) return NO;
    if (s->type==expected) {
        uint32_t align;
        return unity.class_is_valuetype(expected) && unity.class_value_size(expected,&align)==4 &&
            Scalar(o,name,expected,out,sizeof *out);
    }
    Object *box = Reference(o,name);
    return box && unity.object_get_class(box)==expected && UnityReadInt32(box,out);
}

static int Side(Object *owner, const char *name) {
    int32_t raw;
    return EnumField(owner,name,CachedClass("BazaarGameShared.Domain.Core.Types","ECombatantId"),&raw)
        && (raw==0 || raw==1) ? raw : -1;
}

static BOOL Append(NSMutableData *data, BPPTraceEvent row) {
    if (data.length >= BPPMaxEvents*sizeof row) return NO;
    [data appendBytes:&row length:sizeof row];
    return YES;
}

// Fast path for inline InstanceId and Nullable<InstanceId>. IL2CPP field
// offsets include the boxed object header. Only subtract it for nested
// value fields, after checking each range against its declared value size.
static const uint8_t *Nested(const uint8_t *base, ClassInfo *outer, Slot *field, size_t bytes) {
    uint32_t align;
    int size = unity.class_value_size(outer,&align);
    size_t header = 2*sizeof(void *);
    if (!field || size<=0 || field->offset<header || bytes>(size_t)size ||
        field->offset-header>size-bytes) return NULL;
    return base + (field->offset-header);
}

static NSString *CardID(Object *owner, const char *field) {
    ClassInfo *instance = CachedClass("BazaarGameShared.Domain.Core","InstanceId");
    Slot *slot = Resolve(unity.object_get_class(owner),field);
    if (!slot || !instance || !unity.class_is_valuetype(instance)) return nil;
    if (unity.class_is_valuetype(slot->type) && slot->offset>=2*sizeof(void *)) {
        const uint8_t *base = (const uint8_t *)owner+slot->offset;
        if (slot->type!=instance) {
            if (strcmp(unity.class_get_name(slot->type) ?: "", "Nullable`1")) return nil;
            Slot *flag = Resolve(slot->type,"hasValue"), *value = Resolve(slot->type,"value");
            if (!flag || flag->type!=CachedClass("System","Boolean") || !value || value->type!=instance) return nil;
            const uint8_t *present = Nested(base,slot->type,flag,1);
            if (!present || *present!=1) return nil;
            uint32_t align;
            base = Nested(base,slot->type,value,unity.class_value_size(instance,&align));
            if (!base) return nil;
        }
        Slot *text = Resolve(instance,"<Value>k__BackingField");
        if (!text || text->type!=CachedClass("System","String")) return nil;
        const uint8_t *address = Nested(base,instance,text,sizeof(Object *));
        if (!address) return nil;
        Object *string;
        memcpy(&string,address,sizeof string);
        NSString *key = UnityManagedString(string);
        return key.length && key.length<=128 ? key : nil;
    }
    Object *box = Reference(owner,field);
    if (!box) return nil;
    // Source is optional. Accept a boxed T or a present Nullable<T> whose
    // payload itself has the exact InstanceId class. Never call struct getters.
    ClassInfo *type = unity.object_get_class(box);
    if (unity.class_is_valuetype(type) && !strcmp(unity.class_get_name(type) ?: "", "Nullable`1")) {
        BOOL present;
        if (!BooleanField(box,"hasValue",&present) || !present) return nil;
        box = Reference(box,"value");
    }
    if (!box || unity.object_get_class(box)!=instance) return nil;
    NSString *key = UnityManagedString(Reference(box,"<Value>k__BackingField"));
    return key.length && key.length<=128 ? key : nil;
}

static int DictionaryCount(Object *dict) {
    if (!dict || strcmp(unity.class_get_name(unity.object_get_class(dict)) ?: "", "Dictionary`2")) return -1;
    int32_t n, freeCount;
    return Integer(dict,"_count",&n) && Integer(dict,"_freeCount",&freeCount) &&
        freeCount>=0 && n>=freeCount && n<=4096 ? n-freeCount : -1;
}

// Exact, case-sensitive instance joins within one capture window. A collision
// never resolves by slot, card order, hero, or the first observed side.
static void Register(NSMutableDictionary *index, NSString *key, NSString *templateID, int side) {
    if (!key.length || key.length>128 || side<0) return;
    NSString *identifier = templateID.length==36 ?
        [[NSUUID alloc] initWithUUIDString:templateID].UUIDString.lowercaseString : nil;
    if ([identifier isEqual:@"00000000-0000-0000-0000-000000000000"]) identifier = nil;
    id previous = [index objectForKey:key];
    if (previous==NSNull.null) return;
    NSNumber *offset = @((side+1)*256);
    NSString *old = [previous objectForKey:@"id"];
    if (previous && (![[previous objectForKey:@"side"] isEqual:offset] ||
                     (old && identifier && ![old isEqual:identifier]))) {
        [index setObject:NSNull.null forKey:key];
        return;
    }
    identifier = identifier ?: old;
    [index setObject:identifier ? @{@"side":offset,@"id":identifier} : @{@"side":offset} forKey:key];
}

static void AddSnapshot(NSMutableDictionary *index, NSDictionary *sample, double deadline) {
    for (int side=0;side<2;side++) {
        NSDictionary *owner = side ? [sample objectForKey:@"opponent"] : sample;
        NSDictionary *cards = [owner objectForKey:@"cards"];
        for (NSString *zone in @[@"board",@"skills"]) {
            for (NSDictionary *card in [cards objectForKey:zone]) {
                if (NowSeconds()>=deadline) return;
                Register(index,[card objectForKey:@"instanceId"],[card objectForKey:@"id"],side);
            }
        }
    }
}

// 13334 Dictionary<TKey,TValue>.Entry is an inline value type. Query
// closed metadata for stride and boxed offsets, including TValue, before
// touching the array. Refuse unknown layouts and incomplete free lists.
typedef struct { Object *items[128]; int count; } Values;
static BOOL Entries(Object *dict, ClassInfo *type, Values *out, double deadline) {
    out->count = 0;
    int32_t n, freeCount;
    if (!dict || !type || unity.class_is_valuetype(type) ||
        strcmp(unity.class_get_name(unity.object_get_class(dict)) ?: "", "Dictionary`2") ||
        !Integer(dict,"_count",&n) || !Integer(dict,"_freeCount",&freeCount) ||
        n<0 || n>128 || freeCount<0 || freeCount>n) return NO;
    if (!n) return YES;
    Object *array = Reference(dict,"_entries");
    ClassInfo *cls = array ? unity.object_get_class(array) : NULL;
    if (!cls || unity.class_get_rank(cls)!=1 || unity.array_length(array)<(uint32_t)n) return NO;
    ClassInfo *entry = unity.class_get_element_class(cls);
    if (!entry || !unity.class_is_valuetype(entry) ||
        strcmp(unity.class_get_name(entry) ?: "", "Entry")) return NO;
    Slot *hash = Resolve(entry,"hashCode"), *value = Resolve(entry,"value");
    uint32_t align = 0;
    int stride = unity.class_value_size(entry,&align);
    size_t header = 2*sizeof(void *);
    if (!hash || !value || hash->type!=CachedClass("System","Int32") || value->type!=type ||
        stride<12 || stride>256 || hash->offset!=header || value->offset<header+8 ||
        value->offset-header>stride-sizeof(Object *)) return NO;
    uint8_t *p = (uint8_t *)array+unity.array_object_header_size();
    for (int i=0;i<n;i++,p+=stride) {
        if (!(i%16) && NowSeconds()>=deadline) return NO;
        int32_t code;
        memcpy(&code,p,sizeof code);
        if (code<0) continue;
        Object *item;
        memcpy(&item,p+value->offset-header,sizeof item);
        if (!item || unity.object_get_class(item)!=type) return NO;
        out->items[out->count++] = item;
    }
    return out->count==n-freeCount;
}

// One reward-state sample. Never look through _sequence. A partial or
// ambiguous spawn index cannot establish ownership of a card.
static void AddSpawns(NSMutableDictionary *index, Object *replay, NSString **status, double deadline) {
    *status = @"回放集合未知";
    if (!replay || unity.object_get_class(replay)!=CachedClass("TheBazaar","ReplayState")) return;
    Object *collection = Reference(replay,"_combatCollection");
    if (!collection || unity.object_get_class(collection)!=CachedClass("TheBazaar","ReplayCardCollection")) return;
    Object *spawn = Reference(collection,"SpawnEvents");
    Object *player = Reference(collection,"Player");
    const char *ns = "BazaarGameShared.Infra.Messages.GameSimEvents";
    int count = DictionaryCount(spawn);
    int attrs = player && unity.object_get_class(player)==CachedClass(ns,"SimUpdatePlayer")
        ? DictionaryCount(Reference(player,"Attributes")) : -1;
    *status = [NSString stringWithFormat:@"生成 %d 移除 %d 卡更新 %d 玩家属性 %d",count,
        DictionaryCount(Reference(collection,"DespawnEvents")),
        DictionaryCount(Reference(collection,"CardUpdates")),attrs];
    if (count<=0 || count>128) return;
    ClassInfo *type = CachedClass(ns,"GameSimEventCardSpawned");
    if (!type || unity.class_is_valuetype(type)) return;
    Values values;
    if (!Entries(spawn,type,&values,deadline) || values.count!=count) return;
    for (int i=0;i<count;i++) {
        if (NowSeconds()>=deadline) return;
        Object *event = values.items[i];
        NSString *key = UnityManagedString(Reference(event,"<InstanceId>k__BackingField"));
        int side = Side(event,"<CombatantId>k__BackingField");
        NSString *templateID = UnityManagedString(Reference(event,"<TemplateId>k__BackingField"));
        Register(index,key,templateID,side);
    }
}

static unsigned Alias(NSMutableDictionary *aliases, NSDictionary *sides, NSString *key) {
    if (!key) return 0;
    NSNumber *number = [aliases objectForKey:key];
    if (number) return number.unsignedIntValue;
    if (aliases.count>=255) return 0;
    id entry = [sides objectForKey:key];
    unsigned offset = entry==NSNull.null ? 0 : [[entry objectForKey:@"side"] unsignedIntValue];
    unsigned value = (unsigned)aliases.count+1 + offset;
    [aliases setObject:@(value) forKey:key];
    return value;
}

static BPPTraceEvent Effect(Object *event, int frame, NSMutableDictionary *aliases, NSDictionary *sides) {
    BPPTraceEvent row = {.frame=frame,.kind=BPPEffect};
    int32_t raw;
    if (EnumField(event,"<ActionType>k__BackingField",CachedClass("BazaarGameShared.Domain.Effect","EActionCommandType"),&raw)
        && raw>0 && raw<=BPPActionCountV3) row.flags = raw;
    unsigned from = Alias(aliases,sides,CardID(event,"<Source>k__BackingField"));
    Object *target = Reference(event,"<Target>k__BackingField");
    unsigned to = 0;
    const char *ns = "BazaarGameShared.Infra.Messages.Shared";
    if (target && unity.object_get_class(target)==CachedClass(ns,"EffectTargetCard"))
        to = Alias(aliases,sides,CardID(target,"Target"));
    else if (target && unity.object_get_class(target)==CachedClass(ns,"EffectTargetPlayer")) {
        int side = Side(target,"Target");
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

static BOOL Updates(Object *dict, ClassInfo *type, UpdateBudget *budget, Values *items) {
    if (!dict) return NO;
    if (budget->remaining && NowSeconds()<budget->deadline) {
        budget->remaining--;
        if (Entries(dict,type,items,budget->deadline)) return YES;
    }
    budget->omitted++;
    return NO;
}

static void Attributes(NSMutableData *data, Object *owner, unsigned frame, BOOL card,
                       unsigned actor, UpdateBudget *budget) {
    ClassInfo *changeType = card ? CachedClass(space,"CombatSimCardAttributeUpdate")
                                 : CachedClass(space,"CombatSimPlayerAttributeUpdate");
    Values items;
    if (!Updates(Reference(owner,"Attributes"),changeType,budget,&items)) return;
    // T10142 and T10166 constants on 13334. Preserve v2 attribute indices.
    static const int32_t cards[] = {0,15,9,12,27}; // Ammo, Freeze, Haste, Slow, DamageAmount
    static const int32_t players[] = {10,11,19,0,16,12,34}; // HP, max, shield, burn, poison, regen, rage
    const int32_t *fields = card ? cards : players;
    unsigned count = card ? BPPCardFields : BPPPlayerFields;
    ClassInfo *type = card ? CachedClass("BazaarGameShared.Domain.Core.Types","ECardAttributeType") : CachedClass("BazaarGameShared.Domain.Core.Types","EPlayerAttributeType");
    for (int i=0;i<items.count;i++) {
        if (NowSeconds()>=budget->deadline) { budget->omitted++; return; }
        Object *change = items.items[i];
        int32_t raw;
        if (!EnumField(change,"AttributeType",type,&raw)) continue;
        unsigned index = 0;
        while (index<count && fields[index]!=raw) index++;
        if (index==count) continue;
        BPPTraceEvent row = {.frame=frame, .kind=card ? BPPCardValue+index : BPPPlayerValue,
                             .flags=card ? actor & 255 : 2*index+actor};
        if (!Integer(change,"CurrentValue",&row.amount) || !Append(data,row)) {
            budget->omitted++;
            continue;
        }
        if (card) budget->cards++; else budget->players++;
    }
}

// Cooperative deadline. Never save a partial sequence on exhaustion.
#define CHECK_TIME() do { if (NowSeconds()>=deadline) { *reason=@"投影超时"; return nil; } } while (0)
NSData *BPPProjectSim(Object *sim, Object *replay, NSDictionary *sample, NSDictionary **templates,
                      unsigned *frames, BOOL *won, NSString **reason) {
    const double start = NowSeconds(), deadline = start + 0.008;
    if (templates) *templates = nil;
    *reason = @"胜负字段";
    if (!sim || unity.object_get_class(sim)!=CachedClass(space,"CombatSim")) return nil;
    int winner = Side(sim,"Winner");
    if (winner<0 || Side(sim,"Loser")!=1-winner) return nil;
    *won = winner==0;
    *reason = @"Frames";
    ClassInfo *frameType = CachedClass(space,"CombatSimFrame");
    ClassInfo *eventType = CachedClass(space,"ICombatSimEvent");
    ClassInfo *playerType = CachedClass(space,"CombatSimPlayerUpdate");
    ClassInfo *healthType = CachedClass(space,"CombatSimPlayerHealthAdjustment");
    RefList sequence;
    if (!ReadList(Reference(sim,"Frames"),frameType,BPPMaxFrames,&sequence) || !sequence.count) return nil;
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
    static ClassInfo *kinds[BPPHealth];
    for (int k=1;k<BPPHealth;k++) if (!kinds[k]) {
        CHECK_TIME();
        kinds[k]=FindClass(space,names[k-1]);
    }
    NSMutableData *data = [NSMutableData data];
    NSString *status;
    NSMutableDictionary *sides = [NSMutableDictionary dictionary];
    CHECK_TIME();
    AddSpawns(sides,replay,&status,deadline);
    CHECK_TIME();
    AddSnapshot(sides,sample,deadline);
    CHECK_TIME();
    AddSnapshot(sides,[sample objectForKey:@"duringCombat"],deadline);
    NSMutableDictionary *aliases = [NSMutableDictionary dictionary];
    UpdateBudget budget = {.remaining=2048, .deadline=start+0.004};
    NSMutableData *extra = [NSMutableData data];
    int deaths = 0, actions = 0, sources = 0, targets = 0;
    for (int i=0;i<sequence.count;i++) {
        CHECK_TIME();
        Object *frame = sequence.items[i];
        *reason = @"帧类型";
        if (!frame || unity.object_get_class(frame)!=frameType) return nil;
        RefList events;
        *reason = @"Events";
        if (!ReadList(Reference(frame,"Events"),eventType,BPPMaxEvents,&events)) return nil;
        for (int j=0;j<events.count;j++) {
            CHECK_TIME();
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
            if (kind==BPPCost || kind==BPPAura || kind==BPPTrigger) {
                // T9634, T9640 and T9642 have distinct fields. Never substitute
                // TriggerSource or infer a target from the next health change.
                const char *field = kind==BPPCost ? "<ExecutingCard>k__BackingField" : "<Source>k__BackingField";
                @autoreleasepool {
                    row.amount = Alias(aliases,sides,CardID(event,field));
                }
            }
            if (kind==BPPDeath) {
                *reason = @"死亡方";
                if (Side(event,"<CombatantId>k__BackingField")!=1-winner) return nil;
                row.flags = 1-winner;
                deaths++;
            }
            if (!Append(data,row)) return nil;
        }
        for (int side=0;side<2;side++) {
            *reason = @"双方更新";
            Object *player = Reference(frame,side ? "OpponentUpdates" : "PlayerUpdates");
            if (!player) continue;
            if (unity.object_get_class(player)!=playerType) return nil;
            @autoreleasepool { Attributes(extra,player,i,NO,side,&budget); }
            RefList health;
            *reason = @"HealthAdjustments";
            if (!ReadList(Reference(player,"HealthAdjustments"),healthType,BPPMaxEvents,&health)) return nil;
            for (int j=0;j<health.count;j++) {
                CHECK_TIME();
                Object *change = health.items[j];
                BPPTraceEvent row = {.frame=i,.kind=BPPHealth};
                BOOL crit, reduced;
                *reason = @"生命变化字段或数量";
                if (!change || unity.object_get_class(change)!=healthType ||
                    !Integer(change,"Amount",&row.amount) ||
                    !BooleanField(change,"IsCrit",&crit) || !BooleanField(change,"IsDamageReduced",&reduced))
                    return nil;
                row.flags = side | (crit<<1) | (reduced<<2);
                if (!Append(data,row)) return nil;
            }
        }
        @autoreleasepool {
            Values cards;
            if (!Updates(Reference(frame,"CardUpdates"),CachedClass(space,"CombatSimCardUpdate"),&budget,&cards)) continue;
            for (int j=0;j<cards.count;j++) {
                if (NowSeconds()>=budget.deadline) { budget.omitted++; break; }
                Object *update = cards.items[j];
                unsigned actor = Alias(aliases,sides,CardID(update,"CardInstanceId"));
                if (actor) Attributes(extra,update,i,YES,actor,&budget);
            }
        }
    }
    if (extra.length && data.length+extra.length<=BPPMaxEvents*sizeof(BPPTraceEvent)) {
        const BPPTraceEvent *base = data.bytes, *values = extra.bytes;
        NSUInteger n = data.length/sizeof(*base), m = extra.length/sizeof(*values);
        NSMutableData *merged = [NSMutableData dataWithLength:data.length+extra.length];
        BPPTraceEvent *out = merged.mutableBytes;
        for (NSUInteger i=0,j=0; i<n || j<m;) {
            if (!((i+j)%64)) CHECK_TIME();
            *out++ = j==m || (i<n && base[i].frame<=values[j].frame) ? base[i++] : values[j++];
        }
        data = merged;
    } else if (extra.length) {
        budget.omitted++;
        budget.players = budget.cards = 0;
    }
    // Ignore aliases observed only in unrecorded updates or discarded extras.
    BOOL used[256] = {0};
    const BPPTraceEvent *rows = data.bytes;
    NSUInteger count = data.length/sizeof *rows;
    for (NSUInteger i=0;i<count;i++) {
        if (!(i%64)) CHECK_TIME();
        if (rows[i].kind>=BPPCardValue) used[rows[i].flags] = YES;
        if (rows[i].kind==BPPCost || rows[i].kind==BPPAura || rows[i].kind==BPPTrigger)
            used[rows[i].amount & 255] = YES;
        if (rows[i].kind!=BPPEffect) continue;
        used[rows[i].amount & 255] = YES;
        unsigned target = (uint32_t)rows[i].amount >> 16;
        if (target<BPPPlayerTarget) used[target & 255] = YES;
    }
    NSMutableDictionary *cards = [NSMutableDictionary dictionary];
    unsigned resolved = 0;
    for (NSString *key in aliases) {
        CHECK_TIME();
        NSNumber *code = [aliases objectForKey:key];
        if (code.unsignedIntValue<=255 || !used[code.unsignedIntValue & 255]) continue;
        resolved++;
        NSString *identifier = [[sides objectForKey:key] objectForKey:@"id"];
        if (identifier) [cards setObject:identifier forKey:code];
    }
    CHECK_TIME();
    NSDictionary *bindings = [cards copy];
    status = [status stringByAppendingFormat:@" · 属性实录 玩家 %d 卡 %d%@",budget.players,budget.cards,
        budget.omitted ? @"（部分跳过）" : @""];
    *reason = deaths==1 ? [NSString stringWithFormat:@"%@ · 阵营 %u 模板 %lu · 动作 %d 来源 %d 目标 %d",
        status,resolved,(unsigned long)cards.count,actions,sources,targets] : @"死亡事件数";
    NSData *result = deaths==1 ? [data copy] : nil;
    CHECK_TIME();
    if (result && templates) *templates = bindings;
    return result;
}
