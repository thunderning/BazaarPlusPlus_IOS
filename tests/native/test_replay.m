#import "ReplayTrace.h"
#import "HistoryStore.h"
#include <assert.h>
#include <unistd.h>

// Reproduce a v1 writer with the frozen 96-byte header and fresh checksum.
extern unsigned char *SHA256(const unsigned char *, size_t, unsigned char *);
static void RewriteVersion(sqlite3 *db, NSString *battle, uint32_t version) {
    sqlite3_stmt *stmt = NULL;
    assert(sqlite3_prepare_v2(db,"SELECT payload FROM replay_trace WHERE battle=?",-1,&stmt,NULL)==SQLITE_OK);
    sqlite3_bind_text(stmt,1,battle.UTF8String,-1,SQLITE_TRANSIENT);
    assert(sqlite3_step(stmt)==SQLITE_ROW);
    int size = sqlite3_column_bytes(stmt,0);
    assert(size==96+3*8+32);
    NSMutableData *data = [NSMutableData dataWithBytes:sqlite3_column_blob(stmt,0) length:size];
    sqlite3_finalize(stmt);
    uint8_t *bytes = data.mutableBytes;
    memcpy(bytes+8,&version,4);
    assert(SHA256(bytes,size-32,bytes+size-32));
    assert(sqlite3_prepare_v2(db,"UPDATE replay_trace SET payload=? WHERE battle=?",-1,&stmt,NULL)==SQLITE_OK);
    sqlite3_bind_blob(stmt,1,bytes,size,SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt,2,battle.UTF8String,-1,SQLITE_TRANSIENT);
    assert(sqlite3_step(stmt)==SQLITE_DONE && sqlite3_changes(db)==1);
    sqlite3_finalize(stmt);
}

static int denyPayload(void *context, int operation, const char *table, const char *column,
                       const char *database, const char *source) {
    (void)context; (void)database; (void)source;
    return operation==SQLITE_READ && !strcmp(table,"replay_trace") && !strcmp(column,"payload")
        ? SQLITE_DENY : SQLITE_OK;
}

int main(void) {
    @autoreleasepool {
        char path[] = "/tmp/bpp-trace-XXXXXX";
        int fd = mkstemp(path);
        assert(fd >= 0);
        close(fd);
        sqlite3 *db = BPPHistoryOpen(path);
        NSString *run = [[NSUUID UUID] UUIDString];
        NSString *a = [[NSUUID UUID] UUIDString], *b = [[NSUUID UUID] UUIDString];
        BPPTraceEvent events[] = {{0, 8, 9, 257 | (1026 << 16)}, {4, BPPHealth, 3, -24}, {5, BPPDeath, 1, 0}};
        NSData *bytes = [NSData dataWithBytes:events length:sizeof events];
        assert(!BPPTraceSave(db,run,a,100,6,YES,bytes,nil));
        NSString *detail = [NSString stringWithFormat:
            @"{\"battles\":[{\"id\":\"%@\",\"time\":100,\"result\":\"win\"},"
             "{\"id\":\"%@\",\"time\":200,\"result\":\"win\"}]}",a,b];
        assert(BPPHistorySave(db,run.UTF8String,100,false,"{}",detail.UTF8String));
        assert(sqlite3_exec(db,"SAVEPOINT mapped",NULL,NULL,NULL)==SQLITE_OK);
        NSString *guid = @"840b6bc5-4786-40bc-b864-cc5c2b78641a";
        BPPTraceEvent edge[]={{0,BPPCardValue+4,255,INT32_MIN},
            {1,BPPEffect,55,257|(767<<16)},{16383,BPPDeath,1,0}};
        NSData *limits = [NSData dataWithBytes:edge length:sizeof edge];
        for (NSDictionary *table in @[@{},@{@257:guid,@767:guid}]) {
            assert(BPPTraceSave(db,run,a,100,BPPMaxFrames,YES,limits,table));
            NSDictionary *row=BPPTraceInspect(db,run,a,NULL);
            assert(row && [[row objectForKey:@"templates"] count]==table.count);
            assert([NSJSONSerialization isValidJSONObject:row]);
            assert(!sqlite3_exec(db,"ROLLBACK TO mapped",NULL,NULL,NULL));
        }
        assert(!BPPTraceSave(db,run,a,100,BPPMaxFrames,YES,limits,@{@511:guid,@767:guid}));
        edge[2].kind=9;
        assert(!BPPTraceSave(db,run,a,100,BPPMaxFrames,YES,[NSData dataWithBytes:edge length:sizeof edge],@{}));
        edge[2].kind=10;
        edge[1]=(BPPTraceEvent){0,BPPDeath,1,0};
        assert(!BPPTraceSave(db,run,a,100,BPPMaxFrames,YES,[NSData dataWithBytes:edge length:sizeof edge],@{}));
        events[0].flags=24;
        NSData *mapped = [NSData dataWithBytes:events length:sizeof events];
        assert(!BPPTraceSave(db,run,a,100,6,YES,mapped,nil)); // v2 compact code range
        assert(!BPPTraceSave(db,run,a,100,6,YES,mapped,@{@513:guid}));
        assert(!BPPTraceSave(db,run,a,100,6,YES,mapped,@{@258:guid}));
        assert(!BPPTraceSave(db,run,a,100,6,YES,mapped,@{@257:@"00000000-0000-0000-0000-000000000000"}));
        assert(BPPTraceSave(db,run,a,100,6,YES,mapped,@{@257:guid}));
        NSDictionary *v3 = BPPTraceInspect(db,run,a,NULL);
        assert([[v3 objectForKey:@"version"] isEqual:@3]);
        assert([[[v3 objectForKey:@"templates"] objectForKey:@"257"] isEqual:guid]);
        assert(![[BPPTraceRecent(db) firstObject] objectForKey:@"templates"]);
        assert([BPPTraceLoad(db,run,a,100,YES,NULL) isEqual:mapped]);
        assert(sqlite3_exec(db,"UPDATE replay_trace SET payload=CAST(substr(payload,1,104)||zeroblob(16)||substr(payload,121) AS BLOB)",NULL,NULL,NULL)==SQLITE_OK);
        assert(!BPPTraceInspect(db,run,a,NULL));
        assert(sqlite3_exec(db,"ROLLBACK TO mapped; RELEASE mapped",NULL,NULL,NULL)==SQLITE_OK);
        events[0]=(BPPTraceEvent){0,BPPTrigger,0,257};
        NSData *trigger = [NSData dataWithBytes:events length:sizeof events];
        assert(!BPPTraceSave(db,run,a,100,6,YES,trigger,nil));
        assert(sqlite3_exec(db,"SAVEPOINT triggered",NULL,NULL,NULL)==SQLITE_OK);
        assert(BPPTraceSave(db,run,a,100,6,YES,trigger,@{@257:guid}));
        assert([BPPTraceLoad(db,run,a,100,YES,NULL) isEqual:trigger]);
        assert(sqlite3_exec(db,"ROLLBACK TO triggered; RELEASE triggered",NULL,NULL,NULL)==SQLITE_OK);
        events[0].kind=BPPEffect;
        puts("v3 template round trip, v2/v3 action separation, unused, conflicting and corrupt bindings passed");
        assert(!BPPTraceSave(db,run,a,100,5,YES,bytes,nil));
        assert(!BPPTraceSave(db,run,a,100,6,NO,bytes,nil));
        assert(!BPPTraceSave(db,run,a,100,6,YES,[NSData data],nil));
        assert(!BPPTraceSave(db,run,a,100,6,YES,[NSMutableData dataWithLength:600000],nil));
        assert(BPPTraceSave(db,run,a,100,6,YES,bytes,nil));
        assert(!BPPTraceSave(db,run,a,100,6,YES,bytes,nil));
        NSString *issue = nil;
        assert(!BPPTraceInspect(db,run,b,&issue) && [issue isEqual:@"missing"]);
        RewriteVersion(db,a,1);
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"events"]); // v1 disallows v2-only fields, even with a valid checksum
        RewriteVersion(db,a,4);
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"version"]);
        RewriteVersion(db,a,2);
        events[0].amount=256;
        assert(!BPPTraceSave(db,run,b,200,7,YES,[NSData dataWithBytes:events length:sizeof events],nil));
        events[0].amount=0;
        events[0].flags=BPPActionCount+1;
        assert(!BPPTraceSave(db,run,b,200,7,YES,[NSData dataWithBytes:events length:sizeof events],nil));
        events[0].flags=0;
        events[1].amount = -99;
        NSData *second = [NSData dataWithBytes:events length:sizeof events];
        assert(BPPTraceSave(db,run,b,200,7,YES,second,nil));
        RewriteVersion(db,b,1);
        sqlite3_close(db);
        db = BPPHistoryOpen(path);
        NSArray *recent = BPPTraceRecent(db);
        assert(recent.count == 2 && [[[recent firstObject] objectForKey:@"frames"] intValue]==7);
        assert([[[recent lastObject] objectForKey:@"events"] intValue]==3);
        NSDictionary *selected = BPPTraceInspect(db,run,a,&issue);
        assert(!issue);
        assert(sqlite3_set_authorizer(db,denyPayload,NULL)==SQLITE_OK);
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"read"]);
        assert(sqlite3_set_authorizer(db,NULL,NULL)==SQLITE_OK);
        assert([[selected objectForKey:@"version"] intValue]==2);
        assert([[selected objectForKey:@"records"] isEqual:[bytes base64EncodedStringWithOptions:0]]);
        assert([[BPPTraceInspect(db,run,b,NULL) objectForKey:@"version"] intValue]==1);
        assert(!BPPTraceInspect(db,b,a,NULL) && !BPPTraceInspect(db,run,nil,NULL));
        assert(![[recent firstObject] objectForKey:@"records"]);
        assert(BPPHistorySave(db,run.UTF8String,100,false,"{}",
            [[detail stringByReplacingOccurrencesOfString:b withString:a] UTF8String]));
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"row"]);
        assert(BPPHistorySave(db,run.UTF8String,100,true,"{}",detail.UTF8String));
        assert(BPPTraceInspect(db,run,a,NULL));
        puts("Inspected selected v2 A after v1 B, refused duplicate, invalid alias, action and incompatible versions");
        unsigned frames = 0;
        assert([BPPTraceLoad(db,run,a,100,YES,&frames) isEqual:bytes] && frames == 6);
        assert([BPPTraceLoad(db,run,b,200,YES,&frames) isEqual:second] && frames == 7);
        assert(!BPPTraceLoad(db,run,a,200,YES,&frames));
        assert(!BPPTraceLoad(db,run,a,100,NO,&frames));
        assert(!BPPTraceLoad(db,b,a,100,YES,&frames));
        // If the list advances during an open panel, never substitute a newer row for A.
        assert(!sqlite3_exec(db,"SAVEPOINT later",0,0,0));
        for (int i=0;i<5;i++) {
            NSString *other = NSUUID.UUID.UUIDString, *key = NSUUID.UUID.UUIDString;
            NSString *body = [detail stringByReplacingOccurrencesOfString:a withString:key];
            assert(BPPHistorySave(db,other.UTF8String,100,true,"{}",body.UTF8String));
            assert(BPPTraceSave(db,other,key,100,6,YES,bytes,nil));
        }
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"missing"]);
        assert(BPPTraceInspect(db,run,b,&issue) && !issue);
        assert(!sqlite3_exec(db,"ROLLBACK TO later; RELEASE later",0,0,0));
        assert(!sqlite3_exec(db,"UPDATE replay_trace SET payload=(SELECT payload FROM replay_trace ORDER BY rowid DESC LIMIT 1)",0,0,0));
        assert(!BPPTraceLoad(db,run,a,100,YES,&frames));
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"row"]);
        assert(!sqlite3_exec(db,"UPDATE replay_trace SET payload=zeroblob(length(payload))",0,0,0));
        assert(!BPPTraceLoad(db,run,b,200,YES,&frames));
        assert(BPPTraceRecent(db).count == 0 && !BPPTraceInspect(db,run,b,&issue) && [issue isEqual:@"digest"]);
        assert(BPPHistoryClear(db));
        assert(!BPPTraceInspect(db,run,a,&issue) && [issue isEqual:@"missing"]);
        assert(!BPPTraceInspect(NULL,run,a,&issue) && [issue isEqual:@"read"]);
        puts("Missing, unsupported, corrupt, wrong owner, duplicate and read error outcomes passed");
        sqlite3_stmt *stmt = NULL;
        assert(!sqlite3_prepare_v2(db,"SELECT * FROM replay_trace",-1,&stmt,NULL));
        assert(sqlite3_step(stmt)==SQLITE_DONE);
        sqlite3_finalize(stmt);
        sqlite3_close(db);
        unlink(path);
        puts("Replay trace A/B reopen, bounds, identity, corruption and deletion passed");
    }
}
