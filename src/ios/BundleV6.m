#import "BundleV6.h"
#import "BundleV6MsgPack.h"
#include <arpa/inet.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

enum { MaxRun = 2097151, MaxRaw = 64*1024*1024, MaxImage = 1048576, MaxManifest = 2097152 };
static NSString *const RunType = @"application/x-bpp-run-v6";
#define K(d,k) [(d) objectForKey:@k]
#define A(a,i) [(a) objectAtIndex:(i)]
#define Null [NSNull null]

static id Fail(NSError **error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"BPPBundleV6" code:1
        userInfo:@{NSLocalizedDescriptionKey:reason}];
    return nil;
}

static BOOL String(id v) { return [v isKindOfClass:NSString.class]; }
static BOOL Array(id v) { return [v isKindOfClass:NSArray.class]; }
static BOOL Map(id v) { return [v isKindOfClass:NSDictionary.class]; }
static BOOL IsBoolean(id v) {
    if (![v isKindOfClass:NSNumber.class]) return NO;
#ifdef __APPLE__
    return CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID();
#else
    return [v isMemberOfClass:[@(YES) class]];
#endif
}
static BOOL Integer(id v) {
    return [v isKindOfClass:NSNumber.class] && !IsBoolean(v) &&
        [v doubleValue] == (double)[v longLongValue];
}
static BOOL Safe(id v) { return Integer(v) && [v longLongValue] >= 0 && [v longLongValue] <= 9007199254740991LL; }
static BOOL Int32(id v) { return Integer(v) && [v longLongValue] >= INT32_MIN && [v longLongValue] <= INT32_MAX; }
static id Number(id v) { return Int32(v) ? v : Null; }
static id Limited(id v) {
    if (!String(v)) return Null;
    if ([v length] <= 256) return v;
    return [v substringToIndex:([v characterAtIndex:255] & 0xfc00) == 0xd800 ? 255 : 256];
}
static BOOL Match(NSString *s, NSString *pattern) {
    return String(s) && [s rangeOfString:pattern options:NSRegularExpressionSearch].length == s.length && s.length;
}
BOOL BPPBundleV6Identifier(NSString *s) {
    return String(s) && s.length <= 128 && Match(s, @"^[A-Za-z0-9][A-Za-z0-9._:-]*$");
}

NSString *BPPBundleV6ULID(int64_t ms) {
    if (ms < 0 || ms >= (1LL << 48)) return nil;
    uint8_t bytes[16];
    for (int i = 5; i >= 0; --i, ms >>= 8) bytes[i] = (uint8_t)ms;
    arc4random_buf(bytes + 6, 10);
    char result[27] = {0};
    unsigned acc = 0, bits = 2, pos = 0;
    for (int i = 0; i < 16; ++i) {
        acc = (acc << 8) | bytes[i];
        bits += 8;
        while (bits >= 5) {
            bits -= 5;
            result[pos++] = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"[(acc >> bits) & 31];
        }
    }
    return [NSString stringWithUTF8String:result];
}

static NSString *Digest(NSData *data, NSString **header) {
    unsigned char bytes[32];
#ifdef __APPLE__
    CC_SHA256(data.bytes, (CC_LONG)data.length, bytes);
#else
    SHA256(data.bytes, data.length, bytes);
#endif
    if (header) *header = [NSString stringWithFormat:@"sha-256=:%@:",
        [[NSData dataWithBytes:bytes length:32] base64EncodedStringWithOptions:0]];
    char hex[65];
    for (int i = 0; i < 32; i++) snprintf(hex + 2*i, 3, "%02x", bytes[i]);
    return [NSString stringWithUTF8String:hex];
}

static void Write(BPPMP *w, id v, unsigned depth) {
    if (w->failed || w->length > MaxRaw || depth > 16) { w->failed = true; return; }
    if (v == Null) BPPMPNil(w);
    else if (String(v)) {
        NSData *data = [v dataUsingEncoding:NSUTF8StringEncoding];
        if (!data || data.length > MaxRaw - w->length) w->failed = true;
        else BPPMPStr(w, data.bytes, data.length);
    } else if ([v isKindOfClass:NSData.class]) {
        if ([v length] > MaxRaw - w->length) w->failed = true;
        else BPPMPBin(w, [v bytes], [v length]);
    } else if (Array(v)) {
        BPPMPArray(w, [v count]);
        for (id item in v) Write(w, item, depth+1);
    } else if (Map(v)) {
        BPPMPMap(w, [v count]);
        for (id key in v) {
            Write(w, key, depth+1);
            Write(w, [v objectForKey:key], depth+1);
        }
    } else if (IsBoolean(v)) BPPMPBool(w, [v boolValue]);
    else if (Integer(v)) BPPMPInt(w, [v longLongValue]);
    else w->failed = true;
}

static NSData *Encode(NSArray *payload) {
    BPPMP raw = {0}, gz = {0};
    Write(&raw, payload, 0);
    BOOL ok = raw.length <= MaxRaw && BPPMPGzip(&raw, &gz) && gz.length <= MaxRun;
    BPPMPFree(&raw);
    if (!ok) { BPPMPFree(&gz); return nil; }
    return [NSData dataWithBytesNoCopy:gz.bytes length:gz.length freeWhenDone:YES];
}

static NSArray *Labels(void) {
    return @[@"player_hand", @"player_skills", @"opponent_hand", @"opponent_skills"];
}

static NSDictionary *Attributes(id values) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (Map(values)) for (id key in values) {
        id value = [values objectForKey:key];
        if (String(key) && Int32(value)) [result setObject:value forKey:key];
    }
    return result;
}

static NSArray *CardSet(id cards, NSUInteger index) {
    NSMutableArray *items = [NSMutableArray array];
    BOOL captured = Array(cards);
    if (captured) for (id c in cards) {
        if (!Map(c) || !String(K(c,"id")) || ![K(c,"id") length]) { captured = NO; break; }
        // 13629 ECardType, ECardSize and EInventorySection.
        id size = [@{@"Small":@1, @"Medium":@2, @"Large":@3} objectForKey:K(c,"size") ?: @""];
        [items addObject:@[K(c,"instanceId") ?: @"", K(c,"id"), @(index % 2), size ?: @0,
            [K(c,"section") isEqual:@"Hand"] ? @0 : Null, Number(K(c,"slot")), Limited(K(c,"name")),
            Limited(K(c,"tier")), Limited(K(c,"enchantment")), K(c,"tags") ?: @[],
            Attributes(K(c,"attributes")), K(c,"hiddenTags") ?: Null]];
    }
    return @[A(Labels(),index), captured ? @"Captured" : @"Missing", Null, captured ? items : @[]];
}

static NSArray *Participant(id side, id rank, id account, id name, id hero) {
    id attrs = K(side,"attributes"), cards = K(side,"cards");
    return @[BPPBundleV6Identifier(account) ? account : Null, Limited(name), Limited(hero), Limited(K(rank,"rank")),
        Number(K(rank,"rating")), Number(K(side,"level") ?: K(attrs,"Level")),
        Number(K(side,"prestige") ?: K(attrs,"Prestige")), Number(K(side,"wins")),
        Number(K(attrs,"Income")), Number(K(attrs,"Gold")),
        Array(K(cards,"board")) ? @([K(cards,"board") count]) : Null,
        Array(K(cards,"skills")) ? @([K(cards,"skills") count]) : Null];
}

static NSMutableArray *Battle(id run, id row, BOOL final) {
    id other = K(row,"opponent") ?: K(K(row,"duringCombat"),"opponent");
    id result = K(row,"result");
    BOOL win = [result isEqual:@"win"], loss = [result isEqual:@"loss"];
    NSArray *facts = @[K(row,"time") ?: @0, Number(K(row,"day")), Number(K(row,"hour")),
        Limited(K(row,"encounterId")), @"PVPCombat", result ?: @"unknown",
        win ? @"Player" : loss ? @"Opponent" : Null, win ? @"Opponent" : loss ? @"Player" : Null, (final ? @(YES) : @(NO))];
    NSArray *people = @[Participant(row,K(row,"playerRank"),K(run,"playerAccountId"),K(run,"playerDisplayName"),K(run,"hero")),
        Participant(other,other,K(other,"accountId"),K(other,"name"),K(other,"hero"))];
    NSArray *sets = @[CardSet(K(K(row,"cards"),"board"),0), CardSet(K(K(row,"cards"),"skills"),1),
        CardSet(K(K(other,"cards"),"board"),2), CardSet(K(K(other,"cards"),"skills"),3)];
    id parts = K(row,"replayParts");
    BOOL complete = Array(parts) && [parts count] == 3;
    for (id set in sets) if ([A(set,1) isEqual:@"Missing"]) complete = NO;
    if (complete) for (id part in parts)
        if (![part isKindOfClass:NSData.class] || ![part length]) complete = NO;
    id replay = complete ? @[@1,A(parts,0),A(parts,1),A(parts,2),Null,Null,Null,Null] : Null;
    return [NSMutableArray arrayWithArray:@[K(row,"id") ?: @"", facts, people, @[sets], replay]];
}

static NSArray *RunFacts(id s) {
    id before = K(s,"firstRank"), after = K(s,"endRank"), attrs = K(s,"attributes");
    id version = K(s,"bundlerVersion") ?: @"";
    return @[K(s,"hero") ?: @"", K(s,"mode") ?: @"", Number(K(s,"seed")), K(s,"firstSeen") ?: @0,
        K(s,"time") ?: Null, @"completed", Number(K(s,"day")), Number(K(s,"hour")),
        Number(K(s,"wins")), Number(K(s,"losses")), Limited(K(before,"rank")), Number(K(before,"rating")),
        Limited(K(after,"rank")), Number(K(after,"rating")), Number(K(s,"ratingDelta")),
        Number(K(attrs,"MaxHealth")), Number(K(attrs,"Prestige")), Number(K(attrs,"Level")),
        Number(K(attrs,"Income")), Number(K(attrs,"Gold")), Limited(K(s,"buildChannel")), version,
        Limited(K(s,"serverBuildId")), Limited(K(s,"gameDataEtag")), version, @"ios",
        Number(K(before,"peakRating")), Number(K(after,"peakRating"))];
}

static NSDictionary *Combatant(NSArray *p) {
    return @{@"account_id":A(p,0), @"display_name":String(A(p,1)) ? A(p,1) : @"", @"hero_id":Null,
        @"hero_name":A(p,2), @"rank":A(p,3), @"rating":Safe(A(p,4)) ? A(p,4) : Null,
        @"level":Safe(A(p,5)) ? A(p,5) : Null, @"prestige":Safe(A(p,6)) ? A(p,6) : Null,
        @"victories":Safe(A(p,7)) ? A(p,7) : Null};
}

static NSDictionary *Projection(NSArray *payload) {
    NSArray *f = A(payload,3);
    NSDictionary *run = @{@"hero":A(f,0), @"game_mode":A(f,1), @"started_at_ms":A(f,3),
        @"ended_at_ms":A(f,4), @"status":A(f,5), @"day":A(f,6), @"victories":A(f,8),
        @"losses":A(f,9), @"final_player_rank":A(f,12), @"final_player_rating":A(f,13),
        @"final_player_rating_delta":A(f,14), @"prestige":A(f,16), @"final_player_peak_rating":A(f,27)};
    NSMutableArray *rows = [NSMutableArray array];
    for (NSArray *b in A(payload,5)) {
        NSArray *facts = A(b,1), *player = A(A(b,2),0), *other = A(A(b,2),1);
        if (A(b,4) == Null || ![A(player,0) isEqual:A(payload,2)] || !BPPBundleV6Identifier(A(other,0)) ||
            !Safe(A(facts,0)) || !Safe(A(facts,1)) || !Safe(A(facts,2)) ||
            !BPPBundleV6Identifier(A(facts,6)) || !BPPBundleV6Identifier(A(facts,7))) continue;
        [rows addObject:@{@"battle_id":A(b,0), @"recorded_at_ms":A(facts,0), @"day":A(facts,1),
            @"hour":A(facts,2), @"encounter_id":A(facts,3), @"combat_kind":A(facts,4),
            @"result":BPPBundleV6Identifier(A(facts,5)) ? A(facts,5) : @"unknown",
            @"winner_combatant_id":A(facts,6), @"loser_combatant_id":A(facts,7), @"is_final_battle":A(facts,8),
            @"player":Combatant(player), @"opponent":Combatant(other)}];
        if (rows.count > 30) [rows removeObjectAtIndex:0];
    }
    return @{@"run":run, @"battles":rows};
}

static void Trim(NSArray *payload, NSMutableArray *battle, NSString *category) {
    [battle replaceObjectAtIndex:3 withObject:Null];
    [battle replaceObjectAtIndex:4 withObject:Null];
    [A(payload,6) removeObject:A(battle,0)];
    id categories = A(A(payload,7),0), omitted = A(A(payload,7),1);
    if (![categories containsObject:category]) [categories addObject:category];
    if (![omitted containsObject:A(battle,0)]) [omitted addObject:A(battle,0)];
}

static NSData *Budget(NSArray *payload) {
    NSData *bytes = Encode(payload);
    if (bytes) return bytes;
    NSArray *rows = K(Projection(payload),"battles");
    NSArray *projected = [rows valueForKey:@"battle_id"];
    for (id b in A(payload,5)) if (![projected containsObject:A(b,0)])
        Trim(payload,b,@"non_projection_replay_trimmed");
    if ((bytes = Encode(payload))) return bytes;
    for (id b in A(payload,5)) if (A(b,4) != Null) {
        Trim(payload,b,@"projection_battle_trimmed");
        if ((bytes = Encode(payload))) return bytes;
    }
    NSArray *protected = @[@"run_started",@"run_resumed",@"run_completed",@"run_abandoned"];
    NSMutableArray *events = A(payload,4);
    NSMutableArray *degradation = A(payload,7);
    NSArray *original = [NSArray arrayWithArray:events];
    [A(degradation,0) addObject:@"events_trimmed"];
    NSUInteger low = 1, high = original.count;
    while (low <= high) {
        NSUInteger mid = (low + high)/2, removed = 0;
        [events removeAllObjects];
        for (id event in original) {
            if (removed < mid && ![protected containsObject:A(event,2)]) ++removed;
            else [events addObject:event];
        }
        [degradation replaceObjectAtIndex:2 withObject:@(removed)];
        NSData *candidate = Encode(payload);
        if (candidate) { bytes = candidate; high = mid-1; }
        else low = mid+1;
    }
    return bytes;
}

static NSMutableDictionary *Segment(NSData *bytes, NSUInteger offset, NSString *type) {
    return [NSMutableDictionary dictionaryWithDictionary:@{@"offset":@(offset), @"length":@(bytes.length),
        @"sha256":Digest(bytes,NULL), @"content_type":type}];
}

NSData *BPPBundleV6Build(NSDictionary *s, NSArray *rows, NSDictionary *image, NSError **error) {
    @try {
        if (!Map(s) || !Array(rows) || !BPPBundleV6Identifier(K(s,"serverRunId")) ||
            !BPPBundleV6Identifier(K(s,"playerAccountId"))) return Fail(error,@"identity");
        NSData *picture = K(image,"bytes");
        if (image && (![picture isKindOfClass:NSData.class] || !picture.length || picture.length > MaxImage))
            return Fail(error,@"screenshot");
        NSMutableArray *battles = [NSMutableArray array], *ids = [NSMutableArray array], *missing = [NSMutableArray array];
        NSArray *sort = @[[NSSortDescriptor sortDescriptorWithKey:@"time" ascending:YES],
                          [NSSortDescriptor sortDescriptorWithKey:@"id" ascending:YES]];
        for (id row in [rows sortedArrayUsingDescriptors:sort]) {
            id battle = Battle(s,row,battles.count+1 == rows.count);
            [battles addObject:battle];
            [(A(battle,4) == Null ? missing : ids) addObject:A(battle,0)];
        }
        NSMutableArray *events = [NSMutableArray arrayWithArray:K(s,"events") ?: @[]];
        NSMutableArray *degradation = [NSMutableArray arrayWithArray:@[[NSMutableArray array],missing,@0,(image ? @(NO) : @(YES))]];
        NSArray *payload = @[@6,K(s,"serverRunId"),K(s,"playerAccountId"),RunFacts(s),events,battles,ids,degradation,Null];
        NSData *gz = Budget(payload);
        if (!gz) return Fail(error,@"payload_size");
        int64_t now = (int64_t)(NSDate.date.timeIntervalSince1970 * 1000);
        NSDictionary *run = @{@"run_id":A(payload,1), @"player_account_id":A(payload,2), @"run_format_version":@6,
            @"projection":Projection(payload), @"payload":Segment(gz,0,RunType)};
        NSMutableDictionary *manifest = [NSMutableDictionary dictionaryWithDictionary:@{@"bundle_version":@6,
            @"bundle_id":BPPBundleV6ULID(now), @"created_at_ms":@(now), @"platform":@"ios",
            @"bundler_version":A(A(payload,3),24), @"run":run}];
        if (image) {
            NSMutableDictionary *shot = Segment(picture,gz.length,K(image,"content_type"));
            for (NSString *key in @[@"width",@"height",@"quality",@"captured_at_ms"])
                [shot setObject:[image objectForKey:key] forKey:key];
            [manifest setObject:shot forKey:@"screenshot"];
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:error];
        if (!json || json.length > MaxManifest) return Fail(error,@"manifest");
        NSMutableData *data = [NSMutableData dataWithBytes:"BPPBNDL6" length:8];
        uint32_t fields[] = {htonl(6),htonl((uint32_t)json.length)};
        [data appendBytes:fields length:8];
        [data appendData:json];
        [data appendData:gz];
        if (picture) [data appendData:picture];
        return BPPBundleV6Validate(data,error) ? data : nil;
    } @catch (NSException *exception) { return Fail(error,@"input"); }
}

// Read only the local MessagePack subset. Cap nesting, node count and decompressed
// bytes independently so a corrupt count cannot drive an allocation.
typedef struct { const uint8_t *p, *end; unsigned nodes; } Cursor;
static uint64_t Take(Cursor *r, unsigned n) {
    if ((size_t)(r->end-r->p) < n) { r->p = r->end; r->nodes = 0; return 0; }
    uint64_t result = 0;
    while (n--) result = (result << 8) | *r->p++;
    return result;
}

static id Read(Cursor *r, int depth) {
    if (depth > 16 || !r->nodes || r->p == r->end) return nil;
    --r->nodes;
    unsigned tag = *r->p++;
    if (tag <= 127) return @(tag);
    if (tag >= 224) return @((int)(tag-256));
    if (tag == 0xc0) return Null;
    if (tag == 0xc2 || tag == 0xc3) return (tag == 0xc3 ? @(YES) : @(NO));
    if (tag >= 0xcc && tag <= 0xd3) {
        unsigned width = 1u << (tag & 3);
        uint64_t v = Take(r,width);
        if (tag >= 0xd0 && width < 8 && (v >> (8*width-1))) v |= UINT64_MAX << (8*width);
        if (tag < 0xd0 && v > INT64_MAX) return nil;
        return @((int64_t)v);
    }
    BOOL bin = tag >= 0xc4 && tag <= 0xc6;
    BOOL str = (tag >= 0xa0 && tag < 0xc0) || (tag >= 0xd9 && tag <= 0xdb);
    BOOL map = tag < 0x90 || tag == 0xde || tag == 0xdf;
    NSUInteger count;
    if (tag < 0xa0) count = tag & 15;
    else if (tag < 0xc0) count = tag & 31;
    else if (bin || str) count = Take(r,1u << (tag - (bin ? 0xc4 : 0xd9)));
    else if (tag >= 0xdc && tag <= 0xdf) count = Take(r,tag & 1 ? 4 : 2);
    else return nil;
    if (!r->nodes || count > (NSUInteger)(r->end-r->p)) return nil;
    if (bin || str) {
        const uint8_t *p = r->p;
        r->p += count;
        if (bin) return [NSData dataWithBytesNoCopy:(void *)p length:count freeWhenDone:NO];
        return [[NSString alloc] initWithBytes:p length:count encoding:NSUTF8StringEncoding];
    }
    if (count > r->nodes) return nil;
    NSMutableDictionary *dict = map ? [NSMutableDictionary dictionary] : nil;
    NSMutableArray *list = map ? nil : [NSMutableArray array];
    for (NSUInteger i = 0; i < count; ++i) {
        id key = map ? Read(r,depth+1) : nil;
        id value = Read(r,depth+1);
        if (!value) return nil;
        if (!map) [list addObject:value];
        else if (!String(key) || [dict objectForKey:key]) return nil;
        else [dict setObject:value forKey:key];
    }
    return map ? (id)dict : list;
}

static NSData *Inflate(NSData *gz) {
    z_stream z = {0};
    if (inflateInit2(&z,15+16) != Z_OK) return nil;
    z.next_in = (Bytef *)gz.bytes;
    z.avail_in = (uInt)gz.length;
    NSMutableData *raw = [NSMutableData data];
    int status;
    do {
        uint8_t buffer[16384];
        z.next_out = buffer;
        z.avail_out = sizeof buffer;
        status = inflate(&z,Z_NO_FLUSH);
        [raw appendBytes:buffer length:sizeof buffer-z.avail_out];
    } while (status == Z_OK && raw.length <= MaxRaw);
    BOOL ok = status == Z_STREAM_END && !z.avail_in && raw.length <= MaxRaw;
    inflateEnd(&z);
    return ok ? raw : nil;
}

static BOOL Count(id v, NSUInteger n) { return Array(v) && [v count] == n; }
static BOOL Text(id v) { return String(v) && [v length] <= 256; }
static BOOL Strings(id list) {
    if (!Array(list)) return NO;
    for (id v in list) if (!String(v)) return NO;
    return YES;
}

static BOOL ValidSets(id snapshots, BOOL replay) {
    if (snapshots == Null) return !replay;
    if (!Count(snapshots,1) || !Count(A(snapshots,0),4)) return NO;
    NSUInteger i = 0;
    for (id set in A(snapshots,0)) {
        if (!Count(set,4) || ![A(set,0) isEqual:A(Labels(),i++)] ||
            (![A(set,1) isEqual:@"Captured"] && (replay || ![A(set,1) isEqual:@"Missing"])) ||
            (A(set,2) != Null && !Text(A(set,2))) || !Array(A(set,3))) return NO;
        for (id c in A(set,3)) {
            if (!Count(c,12) || !String(A(c,0)) || !String(A(c,1)) || !Int32(A(c,2)) || !Int32(A(c,3)) ||
                !Strings(A(c,9)) || !Map(A(c,10)) || ![Attributes(A(c,10)) isEqual:A(c,10)] ||
                (A(c,11) != Null && !Strings(A(c,11)))) return NO;
            for (int j = 4; j <= 8; ++j)
                if (A(c,j) != Null && !(j < 6 ? Int32(A(c,j)) : Text(A(c,j)))) return NO;
        }
    }
    return YES;
}

static BOOL ValidPayload(NSArray *p, NSDictionary *run, BOOL screenshot) {
    if (!Count(p,9) || !Int32(A(p,0)) || ![A(p,0) isEqual:@6] || ![A(p,1) isEqual:K(run,"run_id")] ||
        ![A(p,2) isEqual:K(run,"player_account_id")] || !Count(A(p,3),28) || !Array(A(p,4)) ||
        !Array(A(p,5)) || !Strings(A(p,6)) || !Count(A(p,7),4) || A(p,8) != Null) return NO;
    NSArray *facts = A(p,3), *d = A(p,7);
    for (int i = 0; i < 28; ++i) {
        id v = A(facts,i);
        if (i == 0 || i == 1 || i == 5 || i == 21) { if (!Text(v)) return NO; }
        else if (i == 3 || i == 4) { if (!Safe(v) && !(i == 4 && v == Null)) return NO; }
        else if (v != Null && !(i == 10 || i == 12 || (i >= 20 && i <= 25) ? Text(v) : Int32(v))) return NO;
    }
    for (id e in A(p,4))
        if (!Count(e,4) || !Integer(A(e,0)) || !Integer(A(e,1)) || !String(A(e,2)) || !String(A(e,3))) return NO;
    if (!Strings(A(d,0)) || !Strings(A(d,1)) || !Int32(A(d,2)) || !Safe(A(d,2)) ||
        !IsBoolean(A(d,3)) || [A(d,3) boolValue] == screenshot) return NO;
    NSMutableSet *seen = [NSMutableSet set], *missing = [NSMutableSet set];
    NSMutableArray *ids = [NSMutableArray array];
    for (id b in A(p,5)) {
        if (!Count(b,5) || !BPPBundleV6Identifier(A(b,0)) || [seen containsObject:A(b,0)] ||
            !Count(A(b,1),9) || !Count(A(b,2),2) || !ValidSets(A(b,3),A(b,4) != Null)) return NO;
        [seen addObject:A(b,0)];
        NSArray *f = A(b,1);
        if (!Safe(A(f,0)) || !BPPBundleV6Identifier(A(f,4)) || !IsBoolean(A(f,8))) return NO;
        for (int i = 1; i < 8; ++i) if (A(f,i) != Null && !(i <= 2 ? Int32(A(f,i)) : Text(A(f,i)))) return NO;
        for (id side in A(b,2)) {
            if (!Count(side,12)) return NO;
            for (int i = 0; i < 12; ++i)
                if (A(side,i) != Null && !(i < 4 ? Text(A(side,i)) : Int32(A(side,i)))) return NO;
        }
        id replay = A(b,4);
        if (replay == Null) { [missing addObject:A(b,0)]; continue; }
        if (!Count(replay,8) || !Int32(A(replay,0)) || ![A(replay,0) isEqual:@1]) return NO;
        for (int i = 1; i <= 3; ++i)
            if (![A(replay,i) isKindOfClass:NSData.class] || ![A(replay,i) length]) return NO;
        for (int i = 4; i < 8; ++i) if (A(replay,i) != Null) return NO;
        [ids addObject:A(b,0)];
    }
    return [ids isEqual:A(p,6)] && missing.count == [A(d,1) count] &&
        [missing isEqual:[NSSet setWithArray:A(d,1)]] && [Projection(p) isEqual:K(run,"projection")];
}

static BOOL SegmentOK(NSDictionary *s, NSUInteger offset, NSUInteger max) {
    return Map(s) && Safe(K(s,"offset")) && [K(s,"offset") unsignedLongLongValue] == offset &&
        Safe(K(s,"length")) && [K(s,"length") longLongValue] > 0 && [K(s,"length") unsignedLongLongValue] <= max;
}

NSDictionary *BPPBundleV6Inspect(NSData *data, NSError **error) {
    @try {
        if (data.length < 16 || data.length > 8388607 || memcmp(data.bytes,"BPPBNDL6",8))
            return Fail(error,@"header");
        uint32_t fields[2];
        memcpy(fields,(const uint8_t *)data.bytes+8,8);
        NSUInteger length = ntohl(fields[1]);
        if (ntohl(fields[0]) != 6 || !length || length > MaxManifest || length > data.length-16)
            return Fail(error,@"length");
        NSData *json = [data subdataWithRange:NSMakeRange(16,length)];
        if (*(const char *)json.bytes != '{' || ![[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding])
            return Fail(error,@"utf8");
        id m = [NSJSONSerialization JSONObjectWithData:json options:0 error:error];
        id run = K(m,"run"), segment = K(run,"payload"), image = K(m,"screenshot");
        id proj = K(run,"projection");
        if (!Match(K(m,"bundle_id"),@"^[0-7][0-9A-HJKMNP-TV-Z]{25}$") ||
            ![K(m,"bundle_version") isEqual:@6] || ![K(run,"run_format_version") isEqual:@6] ||
            !Safe(K(m,"created_at_ms")) || [K(m,"created_at_ms") longLongValue] > 8640000000000000LL ||
            !Text(K(m,"platform")) || !Text(K(m,"bundler_version")) ||
            !BPPBundleV6Identifier(K(run,"run_id")) || !BPPBundleV6Identifier(K(run,"player_account_id")) ||
            !Map(proj) || [NSJSONSerialization dataWithJSONObject:proj options:0 error:NULL].length > 524288 ||
            !SegmentOK(segment,0,MaxRun) || ![K(segment,"content_type") isEqual:RunType])
            return Fail(error,@"manifest");
        NSUInteger n = [K(segment,"length") unsignedIntegerValue];
        if (image && (!SegmentOK(image,n,MaxImage) ||
            ![@[@"image/jpeg",@"image/webp"] containsObject:K(image,"content_type")] ||
            !Safe(K(image,"width")) || ![K(image,"width") longLongValue] ||
            !Safe(K(image,"height")) || ![K(image,"height") longLongValue] ||
            !Safe(K(image,"quality")) || ![K(image,"quality") longLongValue] ||
            [K(image,"quality") longLongValue] > 100 || !Safe(K(image,"captured_at_ms"))))
            return Fail(error,@"screenshot");
        NSUInteger extra = [K(image,"length") unsignedIntegerValue];
        if (16+length+n+extra != data.length) return Fail(error,@"bounds");
        NSData *gz = [data subdataWithRange:NSMakeRange(16+length,n)];
        if (![Digest(gz,NULL) isEqual:K(segment,"sha256")] ||
            (image && ![Digest([data subdataWithRange:NSMakeRange(data.length-extra,extra)],NULL) isEqual:K(image,"sha256")]))
            return Fail(error,@"digest");
        NSData *raw = Inflate(gz);
        if (!raw.length) return Fail(error,@"gzip");
        Cursor r = {raw.bytes,(const uint8_t *)raw.bytes+raw.length,500000};
        id p = Read(&r,0);
        if (!r.nodes || r.p != r.end || !ValidPayload(p,run,image != nil)) return Fail(error,@"payload");
        NSString *header = nil;
        NSString *hex = Digest(data,&header);
        return @{@"bundle_id":K(m,"bundle_id"), @"run_id":K(run,"run_id"), @"sha256Hex":hex,
            @"contentDigest":header, @"bytes":@(data.length), @"created_at_ms":K(m,"created_at_ms")};
    } @catch (NSException *exception) { return Fail(error,@"invalid"); }
}

BOOL BPPBundleV6Validate(NSData *data, NSError **error) {
    return BPPBundleV6Inspect(data,error) != nil;
}
