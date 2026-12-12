// macOS: clang -fobjc-arc -Isrc/ios tests/native/test_history_archive.m src/ios/HistoryArchive.m src/ios/HistoryStore.c -framework Foundation -lsqlite3 -o /tmp/archive
#import "HistoryArchive.h"
#import "history_no_json.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>

static NSDictionary *list(BPPHistoryArchive *archive, sqlite3 *db, NSString *hero, int offset, BOOL refresh) {
    return [archive page:@{@"action": @"list", @"hero": hero, @"offset": @(offset), @"limit": @1,
                           @"refresh": @(refresh)} database:db];
}

static void exercise(int version) {
    char path[] = "/tmp/bpp-archive-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = NULL;
    assert(sqlite3_open(path, &db) == SQLITE_OK);
    const char *table = version == 1 ? "runs_v1" : "runs_v2";
    char *sql = sqlite3_mprintf("CREATE TABLE %s(id TEXT PRIMARY KEY NOT NULL, seen INTEGER NOT NULL,"
        "finished INTEGER NOT NULL, summary TEXT NOT NULL, detail TEXT NOT NULL); PRAGMA user_version=%d;",
        table, version == 1 ? 0 : 2);
    assert(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_free(sql);
    const char *ids[] = {"43038b47-ca68-440a-aec8-b32f7da96cf1", "43038b47-ca68-440a-aec8-b32f7da96cf2",
                         "43038b47-ca68-440a-aec8-b32f7da96cf3"};
    const char *body = version == 1
        ? "{\"battles\":[{\"day\":1},{\"day\":2},{\"day\":3}]}"
        : "{\"schema\":2,\"battles\":[{\"day\":1},{\"day\":2},{\"day\":3,\"opponent\":{\"hero\":\"Mak\"}}]}";
    for (int i = 0; i < 3; ++i) {
        sql = sqlite3_mprintf("INSERT INTO %s VALUES(%Q,%d,0,'{\"id\":\"%s\",\"hero\":\"%s\"}',%Q)",
            table, ids[i], i == 0 ? 10 : 9, ids[i], i == 2 ? "Mak" : "Dooley", body);
        assert(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
        sqlite3_free(sql);
    }
    sql = sqlite3_mprintf("INSERT INTO %s VALUES('bad',30,0,'{bad','{}'),('empty',31,0,'','{}'),"
        "('array',32,0,'[]','{}'),('noid',33,0,'{}','{}'),('mismatch',34,0,'{\"id\":\"other\"}','{}'),"
        "('missing',1,0,'{\"id\":\"missing\"}','{}')", table);
    assert(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_free(sql);
    sqlite3_close(db);

    for (int pass = 0; pass < 2; ++pass) {
        db = BPPHistoryOpen(path);
        assert(db);
        BPPHistoryArchive *archive = [BPPHistoryArchive new];
        for (int refresh = 0; refresh < 2; refresh++) {
            NSDictionary *head = list(archive, db, @"", 0, YES);
            assert([[head objectForKey:@"total"] intValue] == 4);
            assert(([[head objectForKey:@"heroes"] isEqual:@[@"Dooley", @"Mak"]]));
            int order[] = {0, 2, 1};
            for (int i = 0; i < 3; i++) {
                NSArray *rows = [list(archive, db, @"", i, NO) objectForKey:@"runs"];
                assert(rows.count == 1);
                assert([[[rows firstObject] objectForKey:@"id"] isEqual:[NSString stringWithUTF8String:ids[order[i]]]]);
            }
            NSDictionary *filtered = list(archive, db, @"Dooley", 1, NO);
            assert([[filtered objectForKey:@"total"] intValue] == 2);
            NSString *key = [[[filtered objectForKey:@"runs"] firstObject] objectForKey:@"id"];
            assert([key isEqual:[NSString stringWithUTF8String:ids[1]]]);
            assert([[list(archive, db, @"' OR 1", 0, NO) objectForKey:@"runs"] isEqual:@[]]);
            for (int i = 0; i < 4; ++i) {
                NSDictionary *detail = [archive page:@{@"action": @"detail", @"id": key,
                    @"offset": @(i), @"limit": @1} database:db];
                NSArray *battles = [detail objectForKey:@"battles"];
                assert([[detail objectForKey:@"total"] intValue] == 3);
                assert(battles.count == (i == 3 ? 0 : 1));
                if (i < 3) assert([[[battles firstObject] objectForKey:@"day"] intValue] == 3 - i);
            }
        }
        char *detail = BPPHistoryDetail(db, ids[1]);
        assert(detail && !strcmp(detail, body));
        sqlite3_free(detail);
        char *summary = NULL;
        assert(BPPHistoryResume(db, "bad", &summary, &detail) && !strcmp(summary, "{bad"));
        sqlite3_free(summary);
        sqlite3_free(detail);
        if (pass == 1) {
            assert(BPPHistoryClear(db));
            assert(BPPHistorySave(db, ids[0], 10, false, "{}", "{\"battles\":[null]}"));
            NSDictionary *request = @{@"action": @"detail", @"id": [NSString stringWithUTF8String:ids[0]],
                                      @"offset": @0, @"limit": @6};
            assert(![archive page:request database:db]);
            assert(BPPHistoryClear(db));
            NSDictionary *empty = list(archive, db, @"", 0, YES);
            assert([[empty objectForKey:@"runs"] isEqual:@[]] && [[empty objectForKey:@"heroes"] isEqual:@[]]);
        }
        assert(sqlite3_close(db) == SQLITE_OK);
    }
    assert(remove(path) == 0);
    printf("0.5.%d archive passed with SQLite JSON functions denied\n", version + 6);
}

static void largeArchive(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    for (int i = 0; i < 3000; i++) {
        char key[37], summary[128];
        snprintf(key, sizeof(key), "43038b47-ca68-440a-aec8-%012d", i);
        snprintf(summary, sizeof(summary), "{\"id\":\"%s\",\"hero\":\"%s\"}", key, i % 2 ? "Mak" : "Dooley");
        assert(BPPHistorySave(db, key, i, false, summary, "{}"));
    }
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1024);
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    NSDictionary *page = [archive page:@{@"action": @"list", @"hero": @"Mak", @"refresh": @(YES),
        @"offset": @1494, @"limit": @6} database:db];
    NSArray *runs = [page objectForKey:@"runs"];
    assert([[page objectForKey:@"total"] intValue] == 1500 && runs.count == 6);
    assert([[[runs lastObject] objectForKey:@"id"] hasSuffix:@"000000000001"]);
    assert([NSJSONSerialization dataWithJSONObject:page options:0 error:NULL].length < 1024);
    assert(sqlite3_close(db) == SQLITE_OK);
    puts("3000 runs, 1500 filtered, final 6 returned under 1024 bytes");
}

int main(void) {
    @autoreleasepool {
        disable_sqlite_json();
        exercise(1);
        exercise(2);
        largeArchive();
    }
    return 0;
}
