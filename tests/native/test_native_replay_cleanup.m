// Exercise the same retention policy used after a successful delete, trim or clear.
#import "NativeReplayCleanup.h"
#import "HistoryStore.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSString *root=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *a=NSUUID.UUID.UUIDString, *b=NSUUID.UUID.UUIDString;
        sqlite3 *db=BPPHistoryOpen(":memory:");
        assert(db);
        for (NSString *run in @[a,b]) {
            assert(BPPHistorySave(db,run.UTF8String,100,true,"{}","{}"));
            NSString *folder=[root stringByAppendingPathComponent:run];
            assert([fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
            for (NSString *file in @[@"battle.mpack.gz",@"battle.json"])
                assert([fm createFileAtPath:[folder stringByAppendingPathComponent:file] contents:nil attributes:nil]);
        }
        NSString *sql=[NSString stringWithFormat:@"DELETE FROM runs_v2 WHERE id='%@'",a];
        assert(sqlite3_exec(db,sql.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
        assert(NRPruneAt(db,root));
        assert(![fm fileExistsAtPath:[root stringByAppendingPathComponent:a]]);
        assert([fm contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:b] error:NULL].count==2);
        assert(sqlite3_exec(db,"BEGIN; DELETE FROM runs_v2",NULL,NULL,NULL)==SQLITE_OK);
        assert(!NRPruneAt(db,root));
        assert(sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL)==SQLITE_OK);
        assert([fm fileExistsAtPath:[root stringByAppendingPathComponent:b]]);
        assert(BPPHistoryClear(db));
        assert(NRPruneAt(db,root));
        assert([fm contentsOfDirectoryAtPath:root error:NULL].count==0);
        assert([fm removeItemAtPath:root error:NULL]);
        assert(sqlite3_close(db)==SQLITE_OK);
    }
}
