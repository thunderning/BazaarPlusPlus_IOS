// GNUstep fixture. Link the real ReplayCapture, ReplayTrace and HistoryStore, without Unity.
#import "ReplayCapture.h"
#import "ReplayTrace.h"
#import "HistoryStore.h"
#include <assert.h>
#include <stddef.h>
#include <string.h>
#include <time.h>

struct Il2CppClass { const char *name; ClassInfo *element; };
struct Il2CppObject {
    ClassInfo *type;
    _Alignas(16) int count;
    Object *items[4];
};
static ClassInfo classes[64];
static int used;
ClassInfo *FindClass(const char *space, const char *name) {
    (void)space;
    for (int i=0;i<used;i++) if (!strcmp(classes[i].name,name)) return &classes[i];
    assert(used<64);
    classes[used].name=name;
    return &classes[used++];
}
static Object *stall;
static ClassInfo *ClassOf(Object *o) {
    if (o==stall) {
        struct timespec pause = {.tv_nsec=12000000};
        nanosleep(&pause,NULL);
        stall=NULL;
    }
    return o->type;
}
static const char *Name(ClassInfo *c) { return c->name; }
static uint32_t Rank(ClassInfo *c) { return c->element!=NULL; }
static ClassInfo *Element(ClassInfo *c) { return c->element; }
static bool Value(ClassInfo *c) {
    return !strcmp(c->name,"Entry") || !strcmp(c->name,"InstanceId") || !strcmp(c->name,"Nullable`1");
}
static uint32_t Length(Object *o) { return o->count; }
static uint32_t Offset(void) { return offsetof(Object,items); }
struct FieldInfo { ClassInfo *type; size_t offset; };
static FieldInfo *Field(ClassInfo *c,const char *key) {
    static FieldInfo info[128];
    static unsigned n;
    assert(n<128);
    FieldInfo *f=&info[n++];
    f->type=FindClass("","Object");
    f->offset=offsetof(Object,items);
    if (!strcmp(key,"CardInstanceId")) f->type=FindClass("","InstanceId");
    if (!strcmp(key,"<Value>k__BackingField")) f->type=FindClass("","String");
    if (!strcmp(key,"_lastCombatSim")) f->type=FindClass("","CombatSim");
    if (!strcmp(key,"hashCode") || !strcmp(key,"_size") || !strcmp(key,"Amount") ||
        !strcmp(key,"CurrentValue") || !strcmp(key,"_count") || !strcmp(key,"_freeCount")) {
        f->type=FindClass("","Int32");
        f->offset=offsetof(Object,count)+(!strcmp(key,"_freeCount")?4:0);
        return f;
    }
    if (!strcmp(key,"IsCrit") || !strcmp(key,"IsDamageReduced") || !strcmp(key,"hasValue")) {
        f->type=FindClass("","Boolean");
        f->offset=!strcmp(key,"hasValue")?offsetof(Object,count):offsetof(Object,items)+(!strcmp(key,"IsCrit")?0:1);
        return f;
    }
    if (!strcmp(c->name,"Entry")) {
        assert(!strcmp(key,"value"));
        f->type=c->element;
        return f;
    }
    const char *fields[][6] = {
        {"Dictionary`2","_entries"},{"ReplayState","_combatCollection"},{"ReplayCardCollection","SpawnEvents","DespawnEvents","CardUpdates","Player"},
        {"SimUpdatePlayer","Attributes"},
        {"GameSimEventCardSpawned","<InstanceId>k__BackingField","<CombatantId>k__BackingField","<TemplateId>k__BackingField"},
        {"Nullable`1","value"},{"InstanceId","<Value>k__BackingField"},
        {"CombatSimEventCardActionCostSpent","<ExecutingCard>k__BackingField"},
        {"CombatSimEventEffectAuraExecuted","<Source>k__BackingField"},
        {"CombatSimEventEffectTriggered","<Source>k__BackingField"},
        {"CombatSimEventEffectExecuted","<ActionType>k__BackingField","<Source>k__BackingField","<Target>k__BackingField"},
        {"EffectTargetPlayer","Target"},{"EffectTargetCard","Target"},
        {"BoardManager","_lastCombatSim"}, {"List`1","_items"}, {"CombatSim","Winner","Loser","Frames"},
        {"CombatSimFrame","Events","PlayerUpdates","OpponentUpdates","CardUpdates"},
        {"CombatSimPlayerUpdate","HealthAdjustments","Attributes"},
        {"CombatSimCardUpdate","CardInstanceId","padding","Attributes"},
        {"CombatSimCardAttributeUpdate","AttributeType"},{"CombatSimPlayerAttributeUpdate","AttributeType"},
        {"CombatSimEventCombatantDied","<CombatantId>k__BackingField"}
    };
    for (unsigned i=0;i<sizeof fields/sizeof *fields;i++)
        if (!strcmp(fields[i][0],c->name))
            for (int j=1;fields[i][j];j++) if (!strcmp(fields[i][j],key)) {
                f->offset+=(j-1)*sizeof(void *);
                return f;
            }
    abort();
}
static const Type *FieldType(FieldInfo *f) { return (const Type *)f->type; }
static int Flags(FieldInfo *f) { (void)f; return 0; }
static size_t FieldOffset(FieldInfo *f) { return f->offset; }
static ClassInfo *Declared(const Type *t) { return (ClassInfo *)t; }
static int32_t Stride(ClassInfo *c,uint32_t *a) { assert(Value(c)); *a=8; return 16; }
UnityApi unity = {
    .object_get_class=ClassOf,.class_get_name=Name,.class_get_rank=Rank,.class_get_element_class=Element,
    .class_is_valuetype=Value,.array_length=Length,.array_object_header_size=Offset,
    .class_get_field_from_name=Field,.field_get_flags=Flags,.field_get_offset=FieldOffset,.class_value_size=Stride,.field_get_type=FieldType,.class_from_type=Declared
};
BOOL UnityReadInt32(Object *o,int32_t *out) {
    assert(o->type->name[0]=='E');
    *out=o->count;
    return YES;
}
Object *Get(Object *o,const char *key) {
    if (!strcmp(key,"get_IsReplaying")) return o->items[3];
    abort();
}
BOOL UnityUnboxInt32(Object *o,int32_t *value) { *value=o->count; return YES; }
NSString *UnityManagedString(Object *o) { return o ? (o->count==2 ? @"840b6bc5-4786-40bc-b864-cc5c2b78641a" : o->count ? @"Foo" : @"foo") : nil; }
NSArray *UnityObjectsInList(Object *o,ClassInfo *type) {
    assert(o->count==1 && o->items[0]->type==type);
    return @[[NSValue valueWithPointer:o->items[0]]];
}
#define CLASS(n) FindClass("",n)
int main(void) {
    @autoreleasepool {
        Object p={.type=CLASS("ECombatantId")}, q={.type=p.type,.count=1};
        Object death={CLASS("CombatSimEventCombatantDied"),0,{&q}};
        Object effect={.type=CLASS("CombatSimEventEffectTriggered")};
        Object adjustment={.type=CLASS("CombatSimPlayerHealthAdjustment"),.count=-81};
        adjustment.items[0]=(Object *)1;
        ClassInfo ea={"events",CLASS("ICombatSimEvent")}, ha={"health",adjustment.type};
        Object ev={&ea,2,{&effect,&death}}, hp={&ha,1,{&adjustment}};
        Object events={CLASS("List`1"),2,{&ev}}, changes={CLASS("List`1"),1,{&hp}};
        Object player={CLASS("CombatSimPlayerUpdate"),0,{&changes}};
        Object frame={CLASS("CombatSimFrame"),0,{&events,NULL,&player}};
        ClassInfo fa={"frames",frame.type};
        Object array={&fa,1,{&frame}}, frames={CLASS("List`1"),1,{&array}};
        Object sim={CLASS("CombatSim"),0,{&p,&q,&frames}}, board={CLASS("BoardManager"),0,{&sim}};
        BOOL known=NO, won=NO;
        unsigned count=0;
        NSString *why=nil;
        NSData *data=BPPProjectSim(BPPBoardSim(&board,&known),NULL,nil,NULL,&count,&won,&why);
        BPPTraceEvent expected[]={{0,9,0,0},{0,BPPDeath,1,0},{0,BPPHealth,3,-81}};
        assert(known && count==1 && won && data.length==sizeof expected && !memcmp(data.bytes,expected,data.length));
        sqlite3 *db=BPPHistoryOpen(":memory:");
        NSString *run=NSUUID.UUID.UUIDString, *battle=NSUUID.UUID.UUIDString;
        assert(BPPHistorySave(db,run.UTF8String,1,true,"{}","{}"));
        assert(BPPTraceSave(db,run,battle,1,count,won,data,nil));
        assert([BPPTraceLoad(db,run,battle,1,won,NULL) isEqual:data]);
        sqlite3_close(db);
        Object rawKey={.type=CLASS("String")}, other={.type=rawKey.type,.count=1};
        Object from={CLASS("InstanceId"),0,{&rawKey}}, to={from.type,0,{&other}};
        Object target={CLASS("EffectTargetPlayer"),0,{&q}}, action={.type=CLASS("EActionCommandType"),.count=24};
        Object executed={CLASS("CombatSimEventEffectExecuted"),0,{&action,&from,&target}};
        Object templateID={.type=rawKey.type,.count=2};
        Object spawned={CLASS("GameSimEventCardSpawned"),0,{&rawKey,&p,&templateID}};
        Object dict={CLASS("Dictionary`2"),1,{&spawned}}, update={CLASS("SimUpdatePlayer"),0,{&dict}};
        ClassInfo se={"Entry",spawned.type}, sar={"Entry[]",&se};
        Object sarr={&sar,1,{NULL,&spawned}};
        dict.items[0]=&sarr;
        Object collection={CLASS("ReplayCardCollection"),0,{&dict,&dict,&dict,&update}};
        Object replay={CLASS("ReplayState"),0,{&collection}};
        ev.items[0]=&executed;
        NSData *rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        expected[0]=(BPPTraceEvent){0,8,24,257 | (1026<<16)};
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        assert([why containsString:@"阵营 1 模板 1"]);
        target.type=CLASS("EffectTargetCard");
        target.items[0]=&to;
        rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        expected[0].amount=257 | (2<<16);
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        Object ammo={.type=CLASS("ECardAttributeType")}, shield={.type=CLASS("EPlayerAttributeType"),.count=19};
        Object ca={CLASS("CombatSimCardAttributeUpdate"),2,{&ammo}}, pa={CLASS("CombatSimPlayerAttributeUpdate"),34,{&shield}};
        Object cd={dict.type,1,{&ca}}, pd={dict.type,1,{&pa}};
        Object change={CLASS("CombatSimCardUpdate"),0,{NULL,&rawKey,&cd}}, updates={dict.type,1,{&change}};
        ClassInfo ce={"Entry",ca.type}, pe={"Entry",pa.type}, ue={"Entry",change.type};
        ClassInfo car={"Entry[]",&ce}, par={"Entry[]",&pe}, uar={"Entry[]",&ue};
        Object carr={&car,1,{NULL,&ca}}, parr={&par,1,{NULL,&pa}}, uarr={&uar,1,{NULL,&change}};
        cd.items[0]=&carr;pd.items[0]=&parr;updates.items[0]=&uarr;
        frame.items[3]=&updates;
        player.items[1]=&pd;
        rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        BPPTraceEvent series[]={expected[0],expected[1],expected[2],{0,17,5,34},{0,18,1,2}};
        assert(rich.length==sizeof series && !memcmp(rich.bytes,series,sizeof series));
        NSDictionary *templates = nil;
        NSString *cannon = @"c74239b9-563c-4672-b664-9c9f22329f19";
        NSDictionary *opponent = @{@"cards":@{@"board":@[@{@"instanceId":@"Foo",@"id":cannon}]}};
        NSDictionary *sample = @{@"duringCombat":@{@"opponent":opponent}};
        Object optional={CLASS("Nullable`1"),1,{&from}};
        executed.items[1]=&optional;
        rich=BPPProjectSim(&sim,&replay,sample,&templates,&count,&won,&why);
        series[0].amount=257 | (514<<16);
        assert(rich.length==sizeof series && !memcmp(rich.bytes,series,sizeof series));
        assert(templates.count==2 && [[templates objectForKey:@514] isEqual:cannon]);
        assert([[templates objectForKey:@257] isEqual:UnityManagedString(&templateID)]);
        Object cost={CLASS("CombatSimEventCardActionCostSpent"),0,{&from}};
        Object aura={CLASS("CombatSimEventEffectAuraExecuted"),0,{&to}};
        effect.items[0]=&optional;
        Object *sourceEvents[]={&cost,&aura,&effect};
        int kinds[]={BPPCost,BPPAura,BPPTrigger};
        for (unsigned i=0;i<3;i++) {
            ev.items[0]=sourceEvents[i];
            rich=BPPProjectSim(&sim,&replay,sample,&templates,&count,&won,&why);
            const BPPTraceEvent *row=rich.bytes;
            assert(row && row->kind==kinds[i] && row->amount==(i==1?513:257));
            assert([[templates objectForKey:@(row->amount)] isEqual:i==1?cannon:UnityManagedString(&templateID)]);
        }
        effect.items[0]=NULL;
        ev.items[0]=&executed;
        executed.items[1]=&to;
        target.items[0]=&from;
        rich=BPPProjectSim(&sim,&replay,sample,&templates,&count,&won,&why);
        assert(rich && ((const BPPTraceEvent *)rich.bytes)->amount==(513 | (258<<16)));
        executed.items[1]=&optional;
        target.items[0]=&to;
        puts("Cost, aura, trigger source and both directions of card targeting passed");
        optional.count=0;
        action.count=99;
        rich=BPPProjectSim(&sim,&replay,sample,&templates,&count,&won,&why);
        const BPPTraceEvent *unknown=rich.bytes;
        assert(unknown && !unknown->flags && !(unknown->amount & 65535));
        action.count=24;
        executed.items[1]=&from;
        NSDictionary *conflict=@{@"cards":@{@"board":@[@{@"instanceId":@"foo",@"id":cannon}]}};
        rich=BPPProjectSim(&sim,&replay,conflict,&templates,&count,&won,&why);
        assert(rich && !templates.count && (((const BPPTraceEvent *)rich.bytes)->amount & 65535)==1);
        puts("13334 raw command, boxed nullable, missing source, spawn and snapshot join, conflicting template passed");
        stall=&executed;
        assert(!BPPProjectSim(&sim,&replay,nil,&templates,&count,&won,&why));
        assert(!templates && [why isEqual:@"投影超时"]);
        puts("A stalled base event exceeds the whole projection budget, no partial trace or bindings returned");
        uarr.count=0;
        rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        assert(rich.length==4*sizeof(*series) && [why containsString:@"部分跳过"]);
        uarr.count=1;
        updates.count=129;
        rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        assert(rich.length==4*sizeof(*series) && [why containsString:@"部分跳过"]);
        frame.items[3]=player.items[1]=NULL;
        puts("Recorded actual player shield and card ammo, skipped oversized dictionary without losing base events");
        replay.items[0]=NULL;
        target.items[0]=&from;
        rich=BPPProjectSim(&sim,&replay,nil,NULL,&count,&won,&why);
        expected[0].amount=1 | (1<<16);
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        ev.items[0]=&effect;
        puts("ReplayState spawn side, card identity, case sensitivity, player target, missing collection passed");
        death.items[0]=&p;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        death.items[0]=&q;
        ev.items[0]=NULL;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        ev.items[0]=&p;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        ev.items[0]=&effect;
        events.count=3;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        events.count=2;
        frames.count=BPPMaxFrames+1;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        frames.count=1;
        ha.element=effect.type;
        assert(!BPPProjectSim(&sim,NULL,nil,NULL,&count,&won,&why));
        board.items[0]=&q;
        assert(!BPPBoardSim(&board,&known) && !known);
        board.items[0]=NULL;
        assert(!BPPBoardSim(&board,&known) && known);
        puts("Board -> decoded frame/events/adjustments -> archive round trip and rejection paths passed");
    }
}
