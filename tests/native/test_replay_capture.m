// GNUstep fixture. Link the real ReplayCapture, ReplayTrace and HistoryStore, without Unity.
#import "ReplayCapture.h"
#import "ReplayTrace.h"
#import "HistoryStore.h"
#include <assert.h>
#include <stddef.h>
#include <string.h>

struct Il2CppClass { const char *name; ClassInfo *element; };
struct Il2CppObject {
    ClassInfo *type;
    int count;
    Object *items[4];
};
static ClassInfo classes[48];
static int used;
ClassInfo *FindClass(const char *space, const char *name) {
    (void)space;
    for (int i=0;i<used;i++) if (!strcmp(classes[i].name,name)) return &classes[i];
    assert(used<48);
    classes[used].name=name;
    return &classes[used++];
}
static ClassInfo *ClassOf(Object *o) { return o->type; }
static const char *Name(ClassInfo *c) { return c->name; }
static uint32_t Rank(ClassInfo *c) { return c->element!=NULL; }
static ClassInfo *Element(ClassInfo *c) { return c->element; }
static bool Value(ClassInfo *c) { (void)c; return false; }
static uint32_t Length(Object *o) { return o->count; }
static uint32_t Offset(void) { return offsetof(Object,items); }
static FieldInfo *Field(ClassInfo *c,const char *key) {
    assert(!strcmp(key,"_lastCombatSim"));
    return (FieldInfo *)c;
}
static const Type *FieldType(FieldInfo *f) { return (const Type *)f; }
static int Flags(FieldInfo *f) { (void)f; return 0; }
static ClassInfo *Declared(const Type *t) { (void)t; return FindClass("","CombatSim"); }
UnityApi unity = {
    .object_get_class=ClassOf,.class_get_name=Name,.class_get_rank=Rank,.class_get_element_class=Element,
    .class_is_valuetype=Value,.array_length=Length,.array_object_header_size=Offset,
    .class_get_field_from_name=Field,.field_get_flags=Flags,.field_get_type=FieldType,.class_from_type=Declared
};
NSString *UnityEnumName(Object *o) { if (o && !strcmp(o->type->name,"EActionCommandType")) return @"PlayerDamage";
    if (o && !strcmp(o->type->name,"ECardAttributeType")) return @"Ammo";
    if (o && !strcmp(o->type->name,"EPlayerAttributeType")) return @"Shield";
    return o ? [NSString stringWithUTF8String:o->type->name] : nil; }
BOOL UnityFieldInt32(Object *o,const char *key,int32_t *out) {
    assert(!strcmp(key,"CurrentValue") || !strcmp(key,"_size") || !strcmp(key,"Amount"));
    *out=o->count;
    return YES;
}
BOOL UnityFieldBool(Object *o,const char *key,BOOL *out) {
    (void)o;
    *out=!strcmp(key,"IsCrit");
    return YES;
}
Object *UnityFieldObject(Object *o,const char *key) {
    const char *fields[][6] = {
        {"ReplayState","_combatCollection"},{"ReplayCardCollection","SpawnEvents","DespawnEvents","CardUpdates","Player"},
        {"SimUpdatePlayer","Attributes"},
        {"GameSimEventCardSpawned","<InstanceId>k__BackingField","<CombatantId>k__BackingField"},
        {"InstanceId","<Value>k__BackingField"},
        {"CombatSimEventEffectExecuted","<ActionType>k__BackingField","<Source>k__BackingField","<Target>k__BackingField"},
        {"EffectTargetPlayer","Target"},{"EffectTargetCard","Target"},
        {"BoardManager","_lastCombatSim"}, {"List`1","_items"}, {"CombatSim","Winner","Loser","Frames"},
        {"CombatSimFrame","Events","PlayerUpdates","OpponentUpdates","CardUpdates"},
        {"CombatSimPlayerUpdate","HealthAdjustments","Attributes"},
        {"CombatSimCardUpdate","CardInstanceId","Attributes"},
        {"CombatSimCardAttributeUpdate","AttributeType"},{"CombatSimPlayerAttributeUpdate","AttributeType"},
        {"CombatSimEventCombatantDied","<CombatantId>k__BackingField"}
    };
    for (unsigned i=0;i<sizeof fields/sizeof *fields;i++)
        if (!strcmp(fields[i][0],o->type->name))
            for (int j=1;fields[i][j];j++) if (!strcmp(fields[i][j],key)) return o->items[j-1];
    abort(); // Access to any other field fails the fixture.
}
Object *Get(Object *o,const char *key) {
    if (!strcmp(key,"get_IsReplaying")) return o->items[3];
    assert(!strcmp(key,"get_Count") || !strcmp(key,"get_Values"));
    return o;
}
BOOL UnityUnboxInt32(Object *o,int32_t *value) { *value=o->count; return YES; }
NSString *UnityManagedString(Object *o) { return o ? (o->count ? @"Foo" : @"foo") : nil; }
NSArray *UnityObjectsInList(Object *o,ClassInfo *type) {
    assert(o->count==1 && o->items[0]->type==type);
    return @[[NSValue valueWithPointer:o->items[0]]];
}
#define CLASS(n) FindClass("",n)
int main(void) {
    @autoreleasepool {
        Object p={.type=CLASS("Player")}, q={.type=CLASS("Opponent")};
        Object death={CLASS("CombatSimEventCombatantDied"),0,{&q}};
        Object effect={.type=CLASS("CombatSimEventEffectTriggered")};
        Object adjustment={.type=CLASS("CombatSimPlayerHealthAdjustment"),.count=-81};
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
        NSData *data=BPPProjectSim(BPPBoardSim(&board,&known),NULL,&count,&won,&why);
        BPPTraceEvent expected[]={{0,9,0,0},{0,BPPDeath,1,0},{0,BPPHealth,3,-81}};
        assert(known && count==1 && won && data.length==sizeof expected && !memcmp(data.bytes,expected,data.length));
        sqlite3 *db=BPPHistoryOpen(":memory:");
        NSString *run=NSUUID.UUID.UUIDString, *battle=NSUUID.UUID.UUIDString;
        assert(BPPHistorySave(db,run.UTF8String,1,true,"{}","{}"));
        assert(BPPTraceSave(db,run,battle,1,count,won,data));
        assert([BPPTraceLoad(db,run,battle,1,won,NULL) isEqual:data]);
        sqlite3_close(db);
        Object rawKey={.type=CLASS("String")}, other={.type=rawKey.type,.count=1};
        Object from={CLASS("InstanceId"),0,{&rawKey}}, to={from.type,0,{&other}};
        Object target={CLASS("EffectTargetPlayer"),0,{&q}}, action={.type=CLASS("EActionCommandType")};
        Object executed={CLASS("CombatSimEventEffectExecuted"),0,{&action,&from,&target}};
        Object spawned={CLASS("GameSimEventCardSpawned"),0,{&rawKey,&p}};
        Object dict={CLASS("Dictionary`2"),1,{&spawned}}, update={CLASS("SimUpdatePlayer"),0,{&dict}};
        Object collection={CLASS("ReplayCardCollection"),0,{&dict,&dict,&dict,&update}};
        Object replay={CLASS("ReplayState"),0,{&collection}};
        ev.items[0]=&executed;
        NSData *rich=BPPProjectSim(&sim,&replay,&count,&won,&why);
        expected[0]=(BPPTraceEvent){0,8,9,257 | (1026<<16)};
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        assert([why containsString:@"映射 1"]);
        target.type=CLASS("EffectTargetCard");
        target.items[0]=&to;
        rich=BPPProjectSim(&sim,&replay,&count,&won,&why);
        expected[0].amount=257 | (2<<16);
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        Object ammo={.type=CLASS("ECardAttributeType")}, shield={.type=CLASS("EPlayerAttributeType")};
        Object ca={CLASS("CombatSimCardAttributeUpdate"),2,{&ammo}}, pa={CLASS("CombatSimPlayerAttributeUpdate"),34,{&shield}};
        Object cd={dict.type,1,{&ca}}, pd={dict.type,1,{&pa}};
        Object change={CLASS("CombatSimCardUpdate"),0,{&from,&cd}}, updates={dict.type,1,{&change}};
        frame.items[3]=&updates;
        player.items[1]=&pd;
        rich=BPPProjectSim(&sim,&replay,&count,&won,&why);
        BPPTraceEvent series[]={expected[0],expected[1],expected[2],{0,17,5,34},{0,18,1,2}};
        assert(rich.length==sizeof series && !memcmp(rich.bytes,series,sizeof series));
        updates.count=129;
        rich=BPPProjectSim(&sim,&replay,&count,&won,&why);
        assert(rich.length==4*sizeof(*series) && [why containsString:@"部分跳过"]);
        frame.items[3]=player.items[1]=NULL;
        puts("Recorded actual player shield and card ammo, skipped oversized dictionary without losing base events");
        replay.items[0]=NULL;
        target.items[0]=&from;
        rich=BPPProjectSim(&sim,&replay,&count,&won,&why);
        expected[0].amount=1 | (1<<16);
        assert(rich.length==sizeof expected && !memcmp(rich.bytes,expected,sizeof expected));
        ev.items[0]=&effect;
        puts("ReplayState spawn side, card identity, case sensitivity, player target, missing collection passed");
        death.items[0]=&p;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        death.items[0]=&q;
        ev.items[0]=NULL;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        ev.items[0]=&p;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        ev.items[0]=&effect;
        events.count=3;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        events.count=2;
        frames.count=BPPMaxFrames+1;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        frames.count=1;
        ha.element=effect.type;
        assert(!BPPProjectSim(&sim,NULL,&count,&won,&why));
        board.items[0]=&q;
        assert(!BPPBoardSim(&board,&known) && !known);
        board.items[0]=NULL;
        assert(!BPPBoardSim(&board,&known) && known);
        puts("Board -> decoded frame/events/adjustments -> archive round trip and rejection paths passed");
    }
}
