#import "NativeReplayCleanup.h"

BOOL NRPruneAt(sqlite3 *db,NSString *root) {
    NSFileManager *fm=NSFileManager.defaultManager;
    if (!root || !db || !sqlite3_get_autocommit(db)) return NO;
    if (![fm fileExistsAtPath:root]) return YES;
    NSArray *dirs=[fm contentsOfDirectoryAtPath:root error:NULL];
    sqlite3_stmt *s=NULL;
    if (!dirs || sqlite3_prepare_v2(db,"SELECT 1 FROM runs_v2 WHERE id=?",-1,&s,NULL)!=SQLITE_OK) return NO;
    BOOL ok=YES;
    for (NSString *run in dirs) {
        if (run.length!=36 || ![[NSUUID alloc] initWithUUIDString:run]) continue;
        int rc=sqlite3_bind_text(s,1,run.UTF8String,-1,SQLITE_TRANSIENT);
        if (rc==SQLITE_OK) rc=sqlite3_step(s);
        if (rc==SQLITE_DONE) {
            if (![fm removeItemAtPath:[root stringByAppendingPathComponent:run] error:NULL]) ok=NO;
        } else if (rc!=SQLITE_ROW) ok=NO;
        sqlite3_reset(s);
    }
    return sqlite3_finalize(s)==SQLITE_OK && ok;
}
