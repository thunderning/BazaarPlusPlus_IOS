#import "ReplayTrace.h"
#import "HistoryStore.h"
#include <assert.h>
#include <unistd.h>

int main(void) {
    @autoreleasepool {
        char path[] = "/tmp/bpp-trace-XXXXXX";
        int fd = mkstemp(path);
        assert(fd >= 0);
        close(fd);
        sqlite3 *db = BPPHistoryOpen(path);
        NSString *run = [[NSUUID UUID] UUIDString];
        NSString *a = [[NSUUID UUID] UUIDString], *b = [[NSUUID UUID] UUIDString];
        BPPTraceEvent events[] = {{0, 8, 0, 0}, {4, BPPHealth, 3, -24}, {5, BPPDeath, 1, 0}};
        NSData *bytes = [NSData dataWithBytes:events length:sizeof events];
        assert(!BPPTraceSave(db,run,a,100,6,YES,bytes));
        NSString *detail = [NSString stringWithFormat:
            @"{\"battles\":[{\"id\":\"%@\",\"time\":100,\"result\":\"win\"},"
             "{\"id\":\"%@\",\"time\":200,\"result\":\"win\"}]}",a,b];
        assert(BPPHistorySave(db,run.UTF8String,100,true,"{}",detail.UTF8String));
        assert(!BPPTraceSave(db,run,a,100,5,YES,bytes));
        assert(!BPPTraceSave(db,run,a,100,6,NO,bytes));
        assert(!BPPTraceSave(db,run,a,100,6,YES,[NSData data]));
        assert(!BPPTraceSave(db,run,a,100,6,YES,[NSMutableData dataWithLength:600000]));
        assert(BPPTraceSave(db,run,a,100,6,YES,bytes));
        assert(!BPPTraceSave(db,run,a,100,6,YES,bytes));
        events[1].amount = -99;
        NSData *second = [NSData dataWithBytes:events length:sizeof events];
        assert(BPPTraceSave(db,run,b,200,7,YES,second));
        sqlite3_close(db);
        db = BPPHistoryOpen(path);
        NSArray *recent = BPPTraceRecent(db);
        assert(recent.count == 2 && [[[recent firstObject] objectForKey:@"frames"] intValue]==7);
        assert([[[recent lastObject] objectForKey:@"events"] intValue]==3);
        unsigned frames = 0;
        assert([BPPTraceLoad(db,run,a,100,YES,&frames) isEqual:bytes] && frames == 6);
        assert([BPPTraceLoad(db,run,b,200,YES,&frames) isEqual:second] && frames == 7);
        assert(!BPPTraceLoad(db,run,a,200,YES,&frames));
        assert(!BPPTraceLoad(db,run,a,100,NO,&frames));
        assert(!BPPTraceLoad(db,b,a,100,YES,&frames));
        assert(!sqlite3_exec(db,"UPDATE replay_trace SET payload=(SELECT payload FROM replay_trace ORDER BY rowid DESC LIMIT 1)",0,0,0));
        assert(!BPPTraceLoad(db,run,a,100,YES,&frames));
        assert(!sqlite3_exec(db,"UPDATE replay_trace SET payload=zeroblob(length(payload))",0,0,0));
        assert(!BPPTraceLoad(db,run,b,200,YES,&frames));
        assert(BPPTraceRecent(db).count == 0);
        assert(BPPHistoryClear(db));
        sqlite3_stmt *stmt = NULL;
        assert(!sqlite3_prepare_v2(db,"SELECT * FROM replay_trace",-1,&stmt,NULL));
        assert(sqlite3_step(stmt)==SQLITE_DONE);
        sqlite3_finalize(stmt);
        sqlite3_close(db);
        unlink(path);
        puts("Replay trace A/B reopen, bounds, identity, corruption and deletion passed");
    }
}
