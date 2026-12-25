#import "HistoryValues.h"
#include <string.h>

// InstanceId and PlayerRankResponse are boxed record structs on 13334. Read
// their declared fields through IL2CPP, without passing a box as a struct receiver.
static BOOL Box(Object *value, ClassInfo *type) {
    return value && type && unity.object_get_class(value)==type && unity.class_is_valuetype(type);
}

NSString *BPPHistoryInstance(Object *identifier) {
    if (!Box(identifier,FindClass("BazaarGameShared.Domain.Core","InstanceId"))) return nil;
    NSString *text = UnityManagedString(UnityFieldObject(identifier,"<Value>k__BackingField"));
    return text.length ? text : nil;
}

NSString *BPPHistoryProfileName(Object *value) {
    if (!value) return nil;
    ClassInfo *type = unity.object_get_class(value);
    if (type == FindClass("TheBazaar","PlayerProfile"))
        return UnityManagedString(UnityFieldObject(value,"Username"));
    if (type == FindClass("BazaarGameShared.TempoNet.Models","PlayerProfileResponse"))
        return UnityManagedString(UnityFieldObject(value,"<Username>k__BackingField"));
    return nil;
}

NSString *BPPHistoryOpponentAccount(Object *sim) {
    if (!sim || unity.object_get_class(sim) != FindClass("BazaarGameShared.Infra.Messages.GameSimEvents","SimPvpOpponent"))
        return nil;
    Object *loadout = UnityFieldObject(sim,"<PlayerLoadout>k__BackingField");
    if (!loadout) return nil;
    ClassInfo *type = unity.object_get_class(loadout);
    if (type != FindClass("BazaarGameShared.TempoNet.Models","BazaarCollectionLoadout") &&
        type != FindClass("BazaarGameShared.TempoNet.Models","BazaarHeroLoadout")) return nil;
    return UnityManagedString(UnityFieldObject(loadout,"accountId"));
}

// Display policy, not game limits. An unexpected tuple is not evidence of rank.
static NSDictionary *RankFields(Object *rank, Object *division, Object *rating, BOOL opponent) {
    ClassInfo *type = FindClass("BazaarGameShared.TempoNet.Enums","ERank");
    if (!Box(rank,type)) {
        BOOL present = NO;
        if (!opponent || !rank || strcmp(unity.class_get_name(unity.object_get_class(rank)),"Nullable`1") ||
            !UnityFieldBool(rank,"hasValue",&present) || !present) return nil;
        rank = UnityFieldObject(rank,"value");
        if (!Box(rank,type)) return nil;
    }
    NSString *name = UnityEnumName(rank);
    if (!name || ![@[@"Bronze",@"Silver",@"Gold",@"Diamond",@"Legendary"] containsObject:name]) return nil;
    int32_t d, r;
    if (!UnityUnboxInt32(division,&d) || d<0 || d>5) return nil;
    if (!UnityUnboxInt32(rating,&r) || r<1 || r>9999)
        return opponent ? @{@"rank":name,@"division":@(d)} : nil;
    return @{@"rank":name,@"division":@(d),@"rating":@(r)};
}

NSDictionary *BPPHistoryRank(Object *response) {
    if (!Box(response,FindClass("BazaarGameShared.TempoNet.Models","PlayerRankResponse"))) return nil;
    int32_t season;
    if (!UnityUnboxInt32(UnityFieldObject(response,"<SeasonID>k__BackingField"),&season) ||
        season<1 || season>9999) return nil;
    NSMutableDictionary *fields = [RankFields(UnityFieldObject(response,"<Rank>k__BackingField"),
        UnityFieldObject(response,"<Division>k__BackingField"),
        UnityFieldObject(response,"<Rating>k__BackingField"),NO) mutableCopy];
    [fields setObject:@"rankResponse" forKey:@"source"];
    [fields setObject:@(season) forKey:@"season"];
    return [fields copy];
}

NSDictionary *BPPHistoryOpponentRank(Object *rank, Object *division, Object *rating) {
    NSMutableDictionary *fields = [RankFields(rank,division,rating,YES) mutableCopy];
    [fields setObject:@"simOpponent" forKey:@"rankSource"];
    return [fields copy];
}
