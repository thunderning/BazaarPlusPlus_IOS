#import "HistoryValues.h"
#include <assert.h>
#include <string.h>

// Fixtures for the boxed record structs in iOS 13334. No instance method invocation.
struct Il2CppClass { const char *name; bool value; };
struct Il2CppObject { ClassInfo *type; int number; NSString *name; };
static ClassInfo response={"PlayerRankResponse",true}, identifier={"InstanceId",true},
    integer={"Int32",true}, enumeration={"ERank",true}, string={"String",false};
static Object rank={&enumeration,0,@"Gold"}, rating={&integer,1800,nil}, division={&integer,2,nil},
    season={&integer,3,nil}, alias={&string,0,@"aB"};
ClassInfo *FindClass(const char *ns, const char *name) {
    (void)ns;
    ClassInfo *classes[]={&response,&identifier,&integer,&enumeration,&string};
    for (int i=0;i<5;i++) if (!strcmp(name,classes[i]->name)) return classes[i];
    abort();
}
static ClassInfo *ClassOf(Object *o) { return o->type; }
static bool IsValue(ClassInfo *t) { return t->value; }
UnityApi unity={.object_get_class=ClassOf,.class_is_valuetype=IsValue};
Object *UnityFieldObject(Object *o,const char *key) {
    if (o->type==&identifier && !strcmp(key,"<Value>k__BackingField")) return &alias;
    assert(o->type==&response);
    if (!strcmp(key,"<Rank>k__BackingField")) return &rank;
    if (!strcmp(key,"<Rating>k__BackingField")) return &rating;
    if (!strcmp(key,"<Division>k__BackingField")) return &division;
    if (!strcmp(key,"<SeasonID>k__BackingField")) return &season;
    abort();
}
NSString *UnityEnumName(Object *o) { return o->name; }
NSString *UnityManagedString(Object *o) { return o && o->type==&string ? o->name : nil; }
BOOL UnityUnboxInt32(Object *o,int32_t *value) {
    if (!o || o->type!=&integer) return NO;
    *value=o->number;
    return YES;
}
int main(void) {
    @autoreleasepool {
        Object instance={.type=&identifier}, snapshot={.type=&response};
        assert([BPPHistoryInstance(&instance) isEqual:@"aB"]);
        assert(!BPPHistoryInstance(&snapshot));
        identifier.value=false;
        assert(!BPPHistoryInstance(&instance));
        NSDictionary *record=BPPHistoryRank(&snapshot);
        assert([[record objectForKey:@"source"] isEqual:@"rankResponse"]);
        assert([[record objectForKey:@"rating"] isEqual:@1800]);
        assert(!BPPHistoryRank(&instance));
        assert([[BPPHistoryOpponentRank(&rank,&division,&rating) objectForKey:@"rankSource"] isEqual:@"simOpponent"]);
        assert(!BPPHistoryOpponentRank(NULL,&division,&rating));
        rating.type=&enumeration;
        assert(!BPPHistoryRank(&snapshot));
        rating.type=&integer;
        division.number=INT_MAX;
        assert(!BPPHistoryRank(&snapshot));
        division.number=1;
        rank.name=@"Unknown";
        assert(!BPPHistoryRank(&snapshot));
        rank.name=@"Gold";
        rank.type=&integer;
        assert(!BPPHistoryRank(&snapshot));
        puts("Boxed InstanceId and rank field types, names, bounds and identity passed");
    }
}
