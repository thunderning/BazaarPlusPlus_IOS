// Uses a volatile credential vault. No network clients or real credentials.
#import "HistoryServices.h"
#import "HistoryArchive.h"
#import "history_no_json.h"
#include <assert.h>
#include <string.h>

// 0.5.10 v3 already has a saved battle and note. No schema migration required.
static void checkLocal(NSString *path, BOOL seed) {
    sqlite3 *db = NULL;
    if (seed) {
        assert(sqlite3_open(path.fileSystemRepresentation, &db) == SQLITE_OK);
        assert(sqlite3_exec(db,
            "CREATE TABLE runs_v2(id TEXT PRIMARY KEY NOT NULL, seen INTEGER NOT NULL,"
            "finished INTEGER NOT NULL, summary TEXT NOT NULL, detail TEXT NOT NULL);"
            "CREATE INDEX recent_v2 ON runs_v2(seen DESC,id DESC);"
            "CREATE TABLE favorites(run TEXT NOT NULL,idx INTEGER NOT NULL,added INTEGER NOT NULL,"
            "hero TEXT NOT NULL,battle TEXT NOT NULL,note TEXT NOT NULL DEFAULT '',PRIMARY KEY(run,idx));"
            "CREATE INDEX saved_order ON favorites(added DESC,run DESC,idx DESC);"
            "INSERT INTO runs_v2 VALUES('43038b47-ca68-440a-aec8-000000000001',10,1,"
            "'{\"id\":\"43038b47-ca68-440a-aec8-000000000001\",\"hero\":\"Mak\"}',"
            "'{\"schema\":2,\"battles\":[{\"day\":3}]}');"
            "INSERT INTO favorites VALUES('43038b47-ca68-440a-aec8-000000000001',0,11,'Mak','{\"day\":3}','保留');"
            "PRAGMA user_version=3;", NULL,NULL,NULL) == SQLITE_OK);
        assert(sqlite3_close(db) == SQLITE_OK);
    }
    db = BPPHistoryOpen(path.fileSystemRepresentation);
    assert(db);
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    NSDictionary *list = [archive page:@{@"action":@"list", @"hero":@"", @"refresh":@(YES), @"offset":@0, @"limit":@6} database:db];
    assert([[list objectForKey:@"total"] intValue] == 1);
    NSDictionary *saved = [archive page:@{@"action":@"favorites", @"offset":@0, @"limit":@6} database:db];
    assert([[[[saved objectForKey:@"runs"] firstObject] objectForKey:@"note"] isEqual:@"保留"]);
    char *detail = BPPHistoryDetail(db, "43038b47-ca68-440a-aec8-000000000001");
    assert(detail && !strcmp(detail, "{\"schema\":2,\"battles\":[{\"day\":3}]}"));
    sqlite3_free(detail);
    assert(sqlite3_close(db) == SQLITE_OK);
}

@interface MemoryVault : NSObject <BPPHistoryVault> {
@public
    NSDictionary *record;
    BOOL fail;
}
@end
@implementation MemoryVault
- (NSDictionary *)session { return record; }
- (BOOL)replaceSession:(NSDictionary *)value {
    if (fail) return NO;
    record = [value copy];
    return YES;
}
@end

static void checkLive(NSString *path, NSArray *rows) {
    uint8_t guid[] = {0x33,0x22,0x11,0,0x55,0x44,0x77,0x66,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff};
    assert([BPPHistoryGuid(guid) isEqual:@"00112233-4455-6677-8899-aabbccddeeff"]);
    assert(!BPPHistoryGuid((uint8_t[16]){0}));
    NSString *account = @"private:Account-42";
    BPPHistoryServices *live = [[BPPHistoryServices alloc] initWithVault:nil path:path];
    NSDictionary *status = @{@"action":@"services"};
    [live updateAccount:@"invalid?"];
    assert(![live hasSession] && ![live markBazaarDbLinked]);
    assert(![live beginPullAt:1]);
    [live updateAccount:@"123456"];
    NSString *sdkPull = [live beginPullAt:1];
    assert(![live ghostSessionRequest:sdkPull gameToken:@"bad\ntoken" platform:nil flavor:nil authProvider:@"sdk"]);
    NSURLRequest *sdk = [live ghostSessionRequest:sdkPull gameToken:@" tok " platform:nil flavor:nil authProvider:@"sdk"];
    assert([sdk.HTTPMethod isEqual:@"POST"]);
    assert(([[NSJSONSerialization JSONObjectWithData:sdk.HTTPBody options:0 error:NULL]
        isEqual:@{@"game_account_id":@"123456",@"game_token":@"tok",@"auth_provider":@"sdk"}]));
    [live updateAccount:@"invalid?"];
    assert(![live ghostSessionRequest:sdkPull gameToken:@"tok" platform:nil flavor:nil authProvider:@"sdk"]);
    [live updateAccount:account];
    assert(![live beginBazaarDbLink] && ![live markBazaarDbLinked]);
    assert(![live bazaarDbRedeemRequestWithCode:@"X" account:account]);
    assert(([live panel:@{@"action":@"uploadChoice",@"enabled":@(YES)}]));
    assert(![live allowUploads:YES]);
    assert(![live bazaarDbRedeemRequestWithCode:@"X" account:@"other"]);
    assert(![live bazaarDbRedeemRequestWithCode:@" " account:account]);
    NSString *longCode = [@"x" stringByPaddingToLength:65 withString:@"x" startingAtIndex:0];
    assert(![live bazaarDbRedeemRequestWithCode:longCode account:account]);
    NSURLRequest *post = [live bazaarDbRedeemRequestWithCode:@" AbC " account:account];
    assert([post.URL.absoluteString isEqual:@"https://bazaardb.gg/api/profile/link/redeem"]);
    assert([post.HTTPMethod isEqual:@"POST"] && post.timeoutInterval == 30 && !post.HTTPShouldHandleCookies);
    assert([[post valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/json"]);
    assert([[post valueForHTTPHeaderField:@"Accept"] isEqual:@"application/json"]);
    assert([[post valueForHTTPHeaderField:@"User-Agent"] isEqual:@"BazaarPlusPlus-iOS/1 (BazaarDbLink)"]);
    assert(![post valueForHTTPHeaderField:@"Authorization"]);
    id body = [NSJSONSerialization JSONObjectWithData:post.HTTPBody options:0 error:NULL];
    assert(([body isEqual:@{@"code":@"AbC",@"account_id":account}]));
    NSDictionary *cases = @{@409:@"already_linked",@400:@"invalid_or_expired",@404:@"invalid_or_expired",
        @422:@"invalid_or_expired",@429:@"server_error",@500:@"server_error",@599:@"server_error",@403:@"offline"};
    for (NSNumber *code in cases) {
        NSString *ticket = [live beginBazaarDbLink];
        assert(ticket && ![live beginBazaarDbLink] && ![live markBazaarDbLinked]);
        assert([[live finishBazaarDbLink:ticket status:code.integerValue transportError:NO] isEqual:[cases objectForKey:code]]);
        assert(![[[live panel:status] objectForKey:@"bazaarDbLinked"] boolValue]);
    }
    assert([[live finishBazaarDbLink:[live beginBazaarDbLink] status:200 transportError:YES] isEqual:@"offline"]);
    assert([[live finishBazaarDbLink:[live beginBazaarDbLink] status:200 transportError:NO] isEqual:@"linked"]);
    NSString *ticket = [live beginBazaarDbLink], *pull = [live beginPullAt:1];
    assert([live isPullActive:pull] && ![live isPullActive:@"other"]);
    assert([[[live ghostRequest:pull] URL].absoluteString containsString:@"private%3AAccount-42"]);
    assert(![[live ghostRequest:pull] valueForHTTPHeaderField:@"Authorization"]);
    assert(![live ghostSessionRequest:@"wrong" gameToken:@"tok" platform:@"ios" flavor:@"prod"]);
    assert(![live ghostSessionRequest:pull gameToken:@"bad\ntok" platform:@"ios" flavor:@"prod"]);
    assert(![live ghostSessionRequest:pull gameToken:@"tok" platform:@"bad\tplat" flavor:@"prod"]);
    assert(![live ghostSessionRequest:pull gameToken:@"tok" platform:@"ios" flavor:@""]);
    NSURLRequest *sessReq = [live ghostSessionRequest:pull gameToken:@" secret-game-tok " platform:@" ios " flavor:@" Release "];
    assert([sessReq.URL.absoluteString isEqual:@"https://mod-api-v6.bazaarplusplus.com/ghost-battles/session"]);
    assert([sessReq.HTTPMethod isEqual:@"POST"] && sessReq.timeoutInterval == 15 && !sessReq.HTTPShouldHandleCookies);
    assert([[sessReq valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/json"]);
    assert([[sessReq valueForHTTPHeaderField:@"Accept"] isEqual:@"application/json"]);
    assert([[sessReq valueForHTTPHeaderField:@"User-Agent"] isEqual:@"BazaarPlusPlus-iOS/1"]);
    id sessBody = [NSJSONSerialization JSONObjectWithData:sessReq.HTTPBody options:0 error:NULL];
    assert(([sessBody isEqual:@{@"game_token":@"secret-game-tok",@"game_account_id":account,@"platform":@"ios",@"flavor":@"Release"}]));
    assert((![live acceptGhostSession:@"wrong" response:@{@"session_token":@"bppg1.a.b",@"account_id":account,@"expires_at_ms":@500000} at:1]));
    assert((![live acceptGhostSession:pull response:@{@"session_token":@"bad.a.b",@"account_id":account,@"expires_at_ms":@500000} at:1]));
    assert((![live acceptGhostSession:pull response:@{@"session_token":@"bppg1.a b",@"account_id":account,@"expires_at_ms":@500000} at:1]));
    assert((![live acceptGhostSession:pull response:@{@"session_token":@"bppg1.a.b",@"account_id":@"other",@"expires_at_ms":@500000} at:1]));
    assert((![live acceptGhostSession:pull response:@{@"session_token":@"bppg1.a.b",@"account_id":account,@"expires_at_ms":@1000} at:1]));
    assert(([live acceptGhostSession:pull response:@{@"session_token":@"bppg1.payload.sig",@"account_id":account,@"expires_at_ms":@500000} at:1]));
    assert([[live ghostTokenAt:379] isEqual:@"bppg1.payload.sig"]);
    assert(![live ghostTokenAt:380]);
    assert([[[live ghostRequest:pull] valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer bppg1.payload.sig"]);
    [live clearGhostToken];
    assert(![live ghostTokenAt:1] && ![[live ghostRequest:pull] valueForHTTPHeaderField:@"Authorization"]);
    assert(([live acceptGhostSession:pull response:@{@"session_token":@"bppg1.payload2.sig2",@"account_id":account,@"expires_at_ms":@500000} at:1]));
    [live updateAccount:@"A"];
    assert(![live ghostTokenAt:1] && ![live isPullActive:pull]);
    assert(![live finishBazaarDbLink:ticket status:200 transportError:NO]);
    assert(![live finishPull:pull response:@{@"battles":rows} at:2]);
    assert(![[[live panel:status] objectForKey:@"bazaarDbLinked"] boolValue]);
    NSString *pullA = [live beginPullAt:3];
    assert(([live acceptGhostSession:pullA response:@{@"session_token":@"bppg1.accA.sig",@"account_id":@"A",@"expires_at_ms":@900000} at:3]));
    assert([live finishPull:pullA response:@{@"battles":rows} at:4]);
    [live updateAccount:@"A"];
    assert([[live ghostTokenAt:5] isEqual:@"bppg1.accA.sig"]);
    assert(![live beginPullAt:5]);
    assert(![live finishPull:[live beginPullAt:5 refresh:YES] response:nil at:6]);
    [live noteGhostRateLimitAt:10 retryAfter:45];
    assert(![live beginPullAt:54 refresh:YES]);
    assert(([[[live panel:@{@"action":@"ghosts",@"offset":@0}] objectForKey:@"error"] boolValue]));
    NSString *afterCooldown = [live beginPullAt:55 refresh:YES];
    assert(afterCooldown && [live finishPull:afterCooldown response:@{@"battles":rows} at:56]);
    NSString *diskState = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert(diskState && ![diskState containsString:@"bppg1."] && ![diskState containsString:@"secret-game-tok"]);
    NSDictionary *page = [live panel:@{@"action":@"ghosts",@"offset":@0}];
    assert(![[page objectForKey:@"error"] boolValue] && [[page objectForKey:@"total"] intValue] == 8);
    assert(![[page description] containsString:@"bppg1."] && ![[page description] containsString:@"secret-game-tok"]);
    assert(![live finishPull:[live beginPullAt:57 refresh:YES] response:nil at:58]);
    page = [live panel:@{@"action":@"ghosts",@"offset":@0}];
    assert([[page objectForKey:@"error"] boolValue] && [[page objectForKey:@"total"] intValue] == 8);
    assert([live markBazaarDbLinked]);
    ticket = [live beginBazaarDbLink];
    [live updateAccount:nil];
    assert(![live finishBazaarDbLink:ticket status:200 transportError:NO]);
    assert(![live hasSession] && ![[[live ghostsAtOffset:0] objectForKey:@"total"] intValue]);
    [live updateAccount:account];
    assert([[[live panel:status] objectForKey:@"bazaarDbLinked"] boolValue]);
    assert(![[[live panel:status] description] containsString:account]);
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSUInteger hints = 0;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:NULL]) {
        if (![file hasPrefix:path.lastPathComponent]) continue;
        NSString *full = [dir stringByAppendingPathComponent:file];
        assert(![file containsString:account]);
        assert([[NSString stringWithContentsOfFile:full encoding:NSUTF8StringEncoding error:NULL] isEqual:@"1"]);
        if ([file containsString:@".linked."]) hints++;
        [NSFileManager.defaultManager removeItemAtPath:full error:NULL];
    }
    assert(hints == 2);
}

int main(void) {
    @autoreleasepool {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        disable_sqlite_json();
        NSString *local = [path stringByAppendingString:@".sqlite"];
        checkLocal(local, YES);
        BPPHistoryServices *offline = [[BPPHistoryServices alloc] initWithVault:nil path:path];
        assert(![offline beginLogin] && ![offline beginPullAt:0] && ![offline allowUploads:YES]);
        assert(![offline panel:@{@"action":@"bind"}]);
        assert((![offline panel:@{@"action":@"uploadChoice", @"enabled":@"yes"}]));
        NSDictionary *status = [offline panel:@{@"action":@"services"}];
        assert(![[status objectForKey:@"enabled"] boolValue] && ![[status objectForKey:@"available"] boolValue]);
        assert(![offline uploadChoice] && ![[status objectForKey:@"uploadAvailable"] boolValue]);
        NSDictionary *liveQueue = @{@"pending":@3,@"done":@2,@"failed":@1,@"sending":@(YES)};
        status = [offline panel:@{@"action":@"services"} uploadQueue:liveQueue];
        assert([[status objectForKey:@"available"] boolValue] && [[status objectForKey:@"uploadAvailable"] boolValue]);
        assert([[status objectForKey:@"queue"] isEqual:liveQueue]);
        assert(([offline panel:@{@"action":@"uploadChoice", @"enabled":@(YES)}]));
        offline = [[BPPHistoryServices alloc] initWithVault:nil path:path];
        assert([[[offline panel:@{@"action":@"services"}] objectForKey:@"enabled"] boolValue]);
        assert(![offline nextUploadAt:1] && ![offline hasSession]);
        assert(([offline panel:@{@"action":@"uploadChoice", @"enabled":@(NO)}]));
        [NSFileManager.defaultManager removeItemAtPath:[path stringByAppendingString:@".choice"] error:NULL];
        puts("Offline service status, persisted preference and unavailable provider passed");
        MemoryVault *vault = [MemoryVault new];
        BPPHistoryServices *service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        NSString *first = [service beginLogin];
        assert(first && ![service beginLogin]);
        [service cancel];
        NSString *next = [service beginLogin];
        assert(![service completeLogin:first account:@"A" grant:@"fixture"]);
        assert(![service hasSession]);
        assert([service completeLogin:next account:@"A" grant:@"fixture"]);
        service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        assert([service hasSession]);
        NSMutableArray *rows = [NSMutableArray array];
        for (int i = 0; i < 9; ++i) {
            [rows addObject:@{@"battle_id":@(i).stringValue, @"bundle_id":@"01J00000000000000000000801",
                @"recorded_at_ms":@(1000+i), @"day":@1, @"hour":@2, @"result":@"loss",
                @"player":@{@"account_id":@"C", @"display_name":@"Guest", @"rank":@"Gold"},
                @"opponent":@{@"account_id": i ? @"A" : @"B", @"hero_name":@"Vanessa"},
                @"download_url":@"https://example.invalid/private", @"download_expires_at_ms":@999999}];
        }
        [rows addObject:rows.lastObject];
        [rows addObject:[NSNull null]];
        checkLive([path stringByAppendingString:@".live"], rows);
        NSString *pull = [service beginPullAt:100];
        assert(pull && ![service beginPullAt:101]);
        NSURLRequest *query = [service ghostRequest:pull];
        assert([query.URL.absoluteString isEqual:@"https://mod-api-v6.bazaarplusplus.com/ghost-battles?player_account_id=A&limit=200"]);
        assert(!query.HTTPShouldHandleCookies && !query.HTTPBody && ![query valueForHTTPHeaderField:@"Authorization"]);
        assert([service finishPull:pull response:@{@"battles":rows} at:101]);
        assert(![service beginPullAt:400]);
        service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        NSDictionary *page = [service ghostsAtOffset:6];
        assert([[page objectForKey:@"total"] intValue] == 8);
        NSArray *items = [page objectForKey:@"rows"];
        assert(items.count == 2 && [[[items lastObject] objectForKey:@"time"] intValue] == 1001);
        assert([[[items firstObject] objectForKey:@"result"] isEqual:@"win"]);
        NSString *data = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        assert(data && ![data containsString:@"private"] && ![data containsString:@"fixture"] &&
               ![data containsString:@"account_id"]);
        assert(![service finishPull:[service beginPullAt:500] response:@{} at:501]);
        assert([[service ghostsAtOffset:6] isEqual:page]);
        // A damaged local cache may not smuggle arbitrary fields through the bridge.
        NSData *original = [NSData dataWithContentsOfFile:path];
        NSDictionary *invalid = @{@"scope":[vault->record objectForKey:@"scope"],
            @"ghosts":@[@{@"grant":@"private"}], @"jobs":@[@"bad"]};
        assert([[NSJSONSerialization dataWithJSONObject:invalid options:0 error:NULL] writeToFile:path atomically:YES]);
        BPPHistoryServices *damaged = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        assert(![[[damaged ghostsAtOffset:0] objectForKey:@"total"] intValue]);
        assert(![damaged nextUploadAt:500]);
        assert([original writeToFile:path atomically:YES]);
        checkLocal(local, NO);
        vault->fail = YES;
        assert(![service completeLogin:[service beginLogin] account:@"B" grant:@"fixture2"]);
        assert([[vault->record objectForKey:@"account"] isEqual:@"A"]);
        assert(![service forgetSession] && [service hasSession]);
        vault->fail = NO;
        assert([[service ghostsAtOffset:6] isEqual:page]);
        pull = [service beginPullAt:600];
        assert([service completeLogin:[service beginLogin] account:@"B" grant:@"fixture2"]);
        assert(![service finishPull:pull response:@{@"battles":rows} at:601]);
        assert(![[[service ghostsAtOffset:0] objectForKey:@"total"] intValue]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:path]);
        puts("Ghost isolation, projection, expiry, paging and late responses passed");
        NSDictionary *manifest = @{@"bundle_id":@"01J00000000000000000000801",
            @"run":@{@"run_id":@"r1", @"player_account_id":@"B", @"note":@"private"},
            @"screenshot":@{@"content_type":@"image/jpeg"}, @"token":@"fixture"};
        assert(![service enqueueSealed:manifest]);
        assert([service allowUploads:YES]);
        assert(![service enqueueSealed:@{}]);
        assert([service enqueueSealed:manifest] && ![service enqueueSealed:manifest]);
        NSDictionary *job = [service nextUploadAt:10];
        assert(job.count == 3 && ![service nextUploadAt:20]);
        NSURLRequest *upload = [service uploadRequest:job length:123 digest:@"sha-256=:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=:"];
        assert([upload.URL.absoluteString isEqual:@"https://mod-api-v6.bazaarplusplus.com/bundles"]);
        assert([upload.HTTPMethod isEqual:@"POST"] && !upload.HTTPShouldHandleCookies);
        assert([[upload valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/x-bpp-bundle-v6"]);
        assert([[upload valueForHTTPHeaderField:@"Content-Length"] isEqual:@"123"]);
        assert(![upload valueForHTTPHeaderField:@"Authorization"] && !upload.HTTPBody);
        assert([service finishUpload:job status:503 receipt:nil at:20 retryAfter:90]);
        service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        assert(![service nextUploadAt:109]);
        job = [service nextUploadAt:110];
        assert(job && ![service enqueueSealed:manifest]);
        assert([service finishUpload:job status:201 receipt:@{@"outcome":@"stored"} at:110 retryAfter:0]);
        assert(![service nextUploadAt:111]);
        job = [service nextUploadAt:999];
        assert(job);
        service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        NSDictionary *retry = [service nextUploadAt:1000];
        assert(retry && ![service finishUpload:job status:500 receipt:nil at:1000 retryAfter:0]);
        NSDictionary *receipt = @{@"bundle_id":@"01J00000000000000000000801", @"run_id":@"r1", @"outcome":@"duplicate"};
        assert([service finishUpload:retry status:200 receipt:receipt at:1000 retryAfter:0]);
        service = [[BPPHistoryServices alloc] initWithVault:vault path:path];
        assert(![service enqueueSealed:manifest] && ![service nextUploadAt:2000]);
        data = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        assert(data && ![data containsString:@"private"] && ![data containsString:@"fixture"] &&
               ![data containsString:@"account_id"] && ![data containsString:@"screenshot"]);
        NSDictionary *other = @{@"bundle_id":@"01J00000000000000000000802",
            @"run":@{@"run_id":@"r2", @"player_account_id":@"B"}, @"screenshot":[manifest objectForKey:@"screenshot"]};
        assert([service enqueueSealed:other]);
        job = [service nextUploadAt:2000];
        assert(job && [service allowUploads:NO]);
        assert(![service finishUpload:job status:500 receipt:nil at:2000 retryAfter:0]);
        assert([service allowUploads:YES] && ![service nextUploadAt:3000]);
        assert([service enqueueSealed:other]);
        job = [service nextUploadAt:3000];
        assert([service finishUpload:job status:413 receipt:nil at:3001 retryAfter:0]);
        assert(![service nextUploadAt:9000]);
        NSDictionary *queue = [service uploadStatus];
        assert([[queue objectForKey:@"failed"] intValue] == 1 && [[queue objectForKey:@"done"] intValue] == 1);
        assert(![[queue description] containsString:@"r2"]);
        NSString *badPath = [path stringByAppendingPathComponent:@"missing/blocked"];
        BPPHistoryServices *blocked = [[BPPHistoryServices alloc] initWithVault:vault path:badPath];
        assert(![blocked allowUploads:YES] && ![blocked enqueueSealed:other]);
        assert(![blocked finishPull:[blocked beginPullAt:1] response:@{@"battles":rows} at:1]);
        assert(![[[blocked ghostsAtOffset:0] objectForKey:@"total"] intValue]);
        puts("Default off, minimal job, retry, restart, receipt, dedupe and revoke passed");
        assert([service forgetSession] && ![service hasSession]);
        checkLocal(local, NO);
        [NSFileManager.defaultManager removeItemAtPath:local error:NULL];
        puts("0.5.10 v3 ordinary history and note survived switch and removal without SQLite JSON");
        puts("Session cancellation, exclusion, restore and atomic replacement passed");
    }
}
