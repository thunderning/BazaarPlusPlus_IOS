#import "BundleV6.h"
#import "BundleV6MsgPack.h"
#import "BundleOutbox.h"
#include <assert.h>
#include <arpa/inet.h>

static void Boundaries(void) {
    BPPMP w = {0};
    BPPMPNil(&w); BPPMPBool(&w,true); BPPMPBool(&w,false);
    BPPMPInt(&w,-32); BPPMPInt(&w,-33); BPPMPInt(&w,-129);
    BPPMPInt(&w,-32769); BPPMPInt(&w,INT64_MIN);
    BPPMPUInt(&w,127); BPPMPUInt(&w,128); BPPMPUInt(&w,256);
    BPPMPUInt(&w,65536); BPPMPUInt(&w,UINT64_MAX);
    uint8_t expected[] = {192,195,194,224,208,223,209,255,127,210,255,255,127,255,
        211,128,0,0,0,0,0,0,0,127,204,128,205,1,0,206,0,1,0,0,207,255,255,255,255,255,255,255,255};
    assert(w.length == sizeof expected && !memcmp(w.bytes,expected,w.length));
    BPPMPFree(&w);
    uint8_t bytes[65536] = {0};
    unsigned lengths[] = {0,15,16,31,32,255,256,65535,65536};
    for (unsigned i = 0; i < sizeof lengths/sizeof *lengths; ++i) {
        unsigned n = lengths[i];
        BPPMPArray(&w,n);
        assert(w.bytes[0] == (n < 16 ? 144+n : n < 65536 ? 220 : 221));
        w.length = 0; BPPMPMap(&w,n);
        assert(w.bytes[0] == (n < 16 ? 128+n : n < 65536 ? 222 : 223));
        w.length = 0; BPPMPStr(&w,bytes,n);
        assert(w.bytes[0] == (n < 32 ? 160+n : n < 256 ? 217 : n < 65536 ? 218 : 219));
        w.length = 0; BPPMPBin(&w,bytes,n);
        assert(w.bytes[0] == (n < 256 ? 196 : n < 65536 ? 197 : 198));
        w.length = 0;
    }
    BPPMPArray(&w,SIZE_MAX);
    assert(w.failed);
    BPPMPFree(&w);
    assert(!BPPBundleV6ULID(-1) && !BPPBundleV6ULID(1LL<<48));
    assert([BPPBundleV6ULID((1LL<<48)-1) hasPrefix:@"7ZZZZZZZZZ"]);
    assert(!BPPBundleV6Identifier(@"x\n") && !BPPBundleV6Identifier(@"_a"));
}

static NSData *Build(NSDictionary *s, NSArray *rows, NSDictionary *shot, NSString *suffix) {
    NSError *error = nil;
    NSData *data = BPPBundleV6Build(s,rows,shot,&error);
    if (!data) NSLog(@"build failed %@",error);
    assert(data && BPPBundleV6Validate(data,NULL));
    NSString *path = [NSProcessInfo.processInfo.environment objectForKey:@"BPP_BUNDLE_SAMPLE"];
    if (path.length) {
        NSString *file = [path stringByAppendingString:suffix];
        assert([data writeToFile:file atomically:YES]);
        assert([[NSJSONSerialization dataWithJSONObject:BPPBundleV6Inspect(data,NULL) options:0 error:NULL]
            writeToFile:[file stringByAppendingString:@".json"] atomically:YES]);
    }
    return data;
}

int main(void) {
    @autoreleasepool {
        Boundaries();
        NSMutableDictionary *s = [@{@"serverRunId":@"run-01",@"playerAccountId":@"42",@"playerDisplayName":@"Player",
            @"hero":@"Vanessa",@"mode":@"Ranked",@"seed":@(-33),@"firstSeen":@1700000000000LL,
            @"time":@1700000100000LL,@"day":@5,@"hour":@6,@"wins":@4,@"losses":@1,
            @"firstRank":@{@"rank":@"Gold",@"rating":@1200,@"peakRating":@1400},
            @"endRank":@{@"rank":@"Gold",@"rating":@1180,@"peakRating":@1400},@"ratingDelta":@(-20),
            @"attributes":@{@"Level":@7,@"Gold":@32,@"Prestige":@1,@"Income":@8,@"MaxHealth":@500},
            @"bundlerVersion":@"0.8.0",@"events":@[@[@1,@1700000100000LL,@"run_completed",@"{}"]]} mutableCopy];
        NSDictionary *cards = @{@"board":@[@{@"id":@"tpl",@"instanceId":@"inst",@"size":@"Medium",@"section":@"Hand",
            @"slot":@2,@"tier":@"Silver",@"tags":@[@"Tool"],@"attributes":@{@"DamageAmount":@128}}],@"skills":@[]};
        NSData *part = [NSData dataWithBytes:"abc" length:3];
        NSMutableDictionary *row = [@{@"id":@"battle-1",@"time":@1700000099000LL,@"day":@5,@"hour":@6,
            @"result":@"loss",@"cards":cards,@"replayParts":@[part,part,part],@"encounterId":@"enc",
            @"opponent":@{@"accountId":@"99",@"hero":@"Dooley",@"name":@"Rival",@"cards":cards}} mutableCopy];
        NSData *data = Build(s,@[row],nil,@"");
        assert(!BPPBundleV6Build(@{},@[],nil,NULL));
        assert(!BPPBundleV6Build(s,@[],@{},NULL));
        for (NSUInteger i = 0; i < 17; ++i)
            assert(!BPPBundleV6Validate([data subdataWithRange:NSMakeRange(0,i)],NULL));
        for (NSNumber *pos in @[@0,@11,@12,@16,@(data.length-1)]) {
            NSMutableData *bad = [data mutableCopy];
            ((uint8_t *)bad.mutableBytes)[pos.unsignedIntegerValue] ^= 1;
            assert(!BPPBundleV6Validate(bad,NULL));
        }
        NSDictionary *shot = @{@"bytes":part,@"content_type":@"image/webp",@"width":@12,@"height":@13,
            @"quality":@85,@"captured_at_ms":@100};
        [row setObject:@{@"accountId":@"bad id",@"cards":cards} forKey:@"opponent"];
        NSData *other = Build(s,@[row],shot,@".shot");
        [row setObject:@{} forKey:@"cards"];
        Build(s,@[row],nil,@".missing");
        [row setObject:cards forKey:@"cards"];
        NSMutableData *noise = [NSMutableData dataWithLength:2200000];
        arc4random_buf(noise.mutableBytes,noise.length);
        [row setObject:@[noise,part,part] forKey:@"replayParts"];
        [s setObject:@[@[@1,@1,@"run_started",@"{}"],@[@2,@2,@"detail",[noise base64EncodedStringWithOptions:0]]] forKey:@"events"];
        Build(s,@[row],nil,@".trim");
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert(BPPBundleOutboxPut(root,data,NULL) && BPPBundleOutboxPut(root,other,NULL));
        assert(BPPBundleOutboxEntries(root).count == 1);
        NSString *bid = [[BPPBundleOutboxEntries(root) firstObject] objectForKey:@"bundle_id"];
        assert([BPPBundleOutboxRead(root,bid) isEqual:data] && !BPPBundleOutboxRead(root,@"../"));
        int64_t now = (int64_t)(NSDate.date.timeIntervalSince1970*1000);
        assert(BPPBundleOutboxClean(root,now+8*86400000LL,SIZE_MAX) && BPPBundleOutboxEntries(root).count == 1);
        assert(BPPBundleOutboxSetState(root,bid,@"sent"));
        assert(BPPBundleOutboxClean(root,now+8*86400000LL,SIZE_MAX) && !BPPBundleOutboxEntries(root).count);
        assert(BPPBundleOutboxPut(root,data,NULL) && BPPBundleOutboxClean(root,now+15*86400000LL,SIZE_MAX));
        assert(!BPPBundleOutboxEntries(root).count);
        assert(BPPBundleOutboxPut(root,data,NULL) && BPPBundleOutboxClean(root,now,1));
        assert(!BPPBundleOutboxEntries(root).count);
        assert([NSFileManager.defaultManager removeItemAtPath:root error:NULL]);
    }
    return 0;
}
