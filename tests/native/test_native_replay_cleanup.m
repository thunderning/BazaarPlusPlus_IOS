// Exercise the same retention policy used after a successful delete, trim or clear.
#import "NativeReplayCleanup.h"
#import "HistoryStore.h"
#include <assert.h>

static NSString *Payload(NSString *root, NSString *run, unsigned index, NSDate *date) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *folder=[root stringByAppendingPathComponent:run];
    assert([fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *name=[NSString stringWithFormat:@"00000000-0000-0000-0000-%012u.mpack.gz",index];
    NSString *path=[folder stringByAppendingPathComponent:name];
    assert([fm createFileAtPath:path contents:[NSData data] attributes:@{NSFileModificationDate:date}]);
    return path;
}

static void Retention(sqlite3 *db, NSString *root, NSString *run) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSDate *old=[NSDate dateWithTimeIntervalSinceNow:-31*86400];
    NSDate *recent=[NSDate dateWithTimeIntervalSinceNow:-86400];
    for (unsigned i=0; i<202; ++i) Payload(root,run,i,old);
    NSString *fresh=Payload(root,run,202,recent);
    NSString *newestOld=Payload(root,run,201,old);
    NSString *fav=Payload(root,run,0,old);
    NSString *expired=Payload(root,run,1,old);
    NSString *other=Payload(root,run,2,old);
    NSString *id0=[[fav lastPathComponent] substringToIndex:36];
    NSString *sql=[NSString stringWithFormat:
        @"INSERT INTO favorites(run,idx,added,hero,battle) VALUES('%@',0,1,'','{\"id\":\"%@\"}')",run,id0];
    assert(sqlite3_exec(db,sql.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
    assert(NRPruneAt(db,root));
    assert([fm fileExistsAtPath:fresh]);
    assert([fm fileExistsAtPath:fav]);
    assert(![fm fileExistsAtPath:expired]);
    assert(![fm fileExistsAtPath:other]);
    assert([fm fileExistsAtPath:newestOld]);
    NSDate *today=NSDate.date;
    for (unsigned i=203; i<403; ++i) Payload(root,run,i,today);
    assert(NRPruneAt(db,root));
    assert([fm fileExistsAtPath:fresh]);
    assert([fm fileExistsAtPath:fav]);
    assert(![fm fileExistsAtPath:newestOld]);
    assert(BPPHistoryClear(db));
    assert(NRPruneAt(db,root));
    assert([fm fileExistsAtPath:fresh]);
    assert(NRClearAt(db,root));
    assert([fm fileExistsAtPath:fav]);
    assert(![fm fileExistsAtPath:fresh]);
    assert(sqlite3_exec(db,"DELETE FROM favorites",NULL,NULL,NULL)==SQLITE_OK);
    assert(NRUnfavoriteAt(db,root,run));
    assert(![fm fileExistsAtPath:fav]);
}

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
        assert([fm fileExistsAtPath:[root stringByAppendingPathComponent:a]]);
        assert([fm contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:b] error:NULL].count==2);
        assert(sqlite3_exec(db,"BEGIN; DELETE FROM runs_v2",NULL,NULL,NULL)==SQLITE_OK);
        assert(!NRPruneAt(db,root));
        assert(sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL)==SQLITE_OK);
        assert([fm fileExistsAtPath:[root stringByAppendingPathComponent:b]]);
        Retention(db,root,b);
        assert(BPPHistoryClear(db));
        assert(NRClearAt(db,root));
        assert([fm contentsOfDirectoryAtPath:root error:NULL].count==0);
        assert([fm removeItemAtPath:root error:NULL]);
        assert(sqlite3_close(db)==SQLITE_OK);
    }
}
