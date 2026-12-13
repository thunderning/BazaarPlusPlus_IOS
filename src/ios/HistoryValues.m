#import "HistoryValues.h"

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

// Display policy, not game limits. An unexpected tuple is not evidence of rank.
static NSDictionary *RankFields(Object *rank, Object *division, Object *rating) {
    if (!Box(rank,FindClass("BazaarGameShared.TempoNet.Enums","ERank"))) return nil;
    NSString *name = UnityEnumName(rank);
    if (!name || ![@[@"Bronze",@"Silver",@"Gold",@"Diamond",@"Legendary"] containsObject:name]) return nil;
    int32_t d, r;
    if (!UnityUnboxInt32(division,&d) || !UnityUnboxInt32(rating,&r) ||
        d<0 || d>5 || r<1 || r>9999) return nil;
    return @{@"rank":name,@"division":@(d),@"rating":@(r)};
}

NSDictionary *BPPHistoryRank(Object *response) {
    if (!Box(response,FindClass("BazaarGameShared.TempoNet.Models","PlayerRankResponse"))) return nil;
    int32_t season;
    if (!UnityUnboxInt32(UnityFieldObject(response,"<SeasonID>k__BackingField"),&season) ||
        season<1 || season>9999) return nil;
    NSMutableDictionary *fields = [RankFields(UnityFieldObject(response,"<Rank>k__BackingField"),
        UnityFieldObject(response,"<Division>k__BackingField"),
        UnityFieldObject(response,"<Rating>k__BackingField")) mutableCopy];
    [fields setObject:@"rankResponse" forKey:@"source"];
    [fields setObject:@(season) forKey:@"season"];
    return [fields copy];
}

NSDictionary *BPPHistoryOpponentRank(Object *rank, Object *division, Object *rating) {
    NSMutableDictionary *fields = [RankFields(rank,division,rating) mutableCopy];
    [fields setObject:@"simOpponent" forKey:@"rankSource"];
    return [fields copy];
}
