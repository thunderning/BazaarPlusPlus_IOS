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
    if (version == 3) assert(sqlite3_exec(db,
        "CREATE INDEX recent_v2 ON runs_v2(seen DESC,id DESC);"
        "CREATE TRIGGER trim_v2 AFTER INSERT ON runs_v2 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v2 WHERE id IN (SELECT id FROM runs_v2 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;", NULL, NULL, NULL) == SQLITE_OK);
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
    // Fail at the last DDL statement and reopen the original schema for retry.
    assert(sqlite3_exec(db, "CREATE TABLE saved_order(conflict)", NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_close(db);
    assert(!BPPHistoryOpen(path));
    assert(sqlite3_open(path, &db) == SQLITE_OK);
    sqlite3_stmt *probe = NULL;
    assert(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &probe, NULL) == SQLITE_OK);
    assert(sqlite3_step(probe) == SQLITE_ROW && sqlite3_column_int(probe, 0) == (version == 1 ? 0 : 2));
    sqlite3_finalize(probe);
    assert(sqlite3_exec(db, "DROP TABLE saved_order", NULL, NULL, NULL) == SQLITE_OK);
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
        NSString *run = [NSString stringWithUTF8String:ids[1]];
        NSDictionary *fav = @{@"action": @"favorite", @"id": run, @"index": @2};
        NSDictionary *query = @{@"action": @"favorites", @"offset": @0, @"limit": @6};
        if (!pass) assert([archive page:fav database:db]);
        NSDictionary *favorites = [archive page:query database:db];
        assert([[favorites objectForKey:@"total"] intValue] == 1);
        NSDictionary *saved = [[favorites objectForKey:@"runs"] firstObject];
        assert([[saved objectForKey:@"id"] isEqual:run]);
        assert([[[saved objectForKey:@"battle"] objectForKey:@"day"] intValue] == 3);
        assert([[saved objectForKey:@"hero"] isEqual:@"Dooley"]);
        NSDictionary *read = [archive page:@{@"action": @"detail", @"id": run, @"offset": @0, @"limit": @1} database:db];
        assert([[[[read objectForKey:@"battles"] firstObject] objectForKey:@"favorite"] boolValue]);
        assert(detail && !strcmp(detail, body));
        sqlite3_free(detail);
        char *summary = NULL;
        assert(BPPHistoryResume(db, "bad", &summary, &detail) && !strcmp(summary, "{bad"));
        sqlite3_free(summary);
        NSMutableDictionary *edit = [fav mutableCopy];
        [edit setObject:@"note" forKey:@"action"];
        NSString *note = @"<b>'\n第二行";
        if (!pass) {
            [edit setObject:@"  <b>'\r\n第二行  " forKey:@"note"];
            assert([archive page:edit database:db]);
            [edit setObject:[@"x" stringByPaddingToLength:501 withString:@"x" startingAtIndex:0] forKey:@"note"];
            assert(![archive page:edit database:db]);
            assert(![archive page:fav database:db]);
        } else {
            assert([[saved objectForKey:@"note"] isEqual:note]);
            NSDictionary *deletion = @{@"action": @"delete", @"id": run};
            assert(![archive page:deletion database:db currentRun:run]);
            assert((![archive page:@{@"action": @"replay", @"id": run} database:db]));
            assert(sqlite3_exec(db, "CREATE TEMP TRIGGER refuse BEFORE DELETE ON runs_v2 "
                "BEGIN SELECT RAISE(ABORT,'busy'); END;", NULL, NULL, NULL) == SQLITE_OK);
            assert(![archive page:deletion database:db]);
            assert(!BPPHistoryClear(db));
            assert([[list(archive, db, @"", 0, NO) objectForKey:@"total"] isEqual:@4]);
            assert(sqlite3_exec(db, "DROP TRIGGER refuse", NULL, NULL, NULL) == SQLITE_OK);
            assert([archive page:deletion database:db]);
            assert(![archive page:deletion database:db]);
            assert(!BPPHistoryDetail(db, ids[1]));
            assert([[list(archive, db, @"", 0, NO) objectForKey:@"total"] isEqual:@3]);
            [edit setObject:@"" forKey:@"note"];
            assert([archive page:edit database:db]);
            assert(BPPHistoryClear(db));
            NSDictionary *kept = [[[archive page:query database:db] objectForKey:@"runs"] firstObject];
            assert([[kept objectForKey:@"note"] isEqual:@""]);
            [edit setObject:@"remove" forKey:@"action"];
            assert([archive page:edit database:db]);
            assert(![archive page:edit database:db]);
            assert([[[archive page:query database:db] objectForKey:@"total"] isEqual:@0]);
        }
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

static void favoritePages(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    NSString *key = @"43038b47-ca68-440a-aec8-b32f7da96cf1";
    assert(BPPHistorySave(db, key.UTF8String, 1, true,
        "{\"id\":\"43038b47-ca68-440a-aec8-b32f7da96cf1\"}",
        "{\"battles\":[{},{},{},{},{},{},{}]}"));
    for (int i = 0; i < 8; ++i) {
        NSDictionary *add = @{@"action": @"favorite", @"id": key, @"index": @(i)};
        assert(!![archive page:add database:db] == (i < 7));
    }
    assert(BPPHistoryClear(db));
    NSMutableSet *seen = [NSMutableSet set];
    for (int i = 0; i <= 6; i += 6) {
        NSDictionary *page = [archive page:@{@"action": @"favorites", @"offset": @(i), @"limit": @6} database:db];
        assert([[page objectForKey:@"total"] isEqual:@7]);
        NSArray *rows = [page objectForKey:@"runs"];
        assert(rows.count == (i ? 1 : 6));
        for (NSDictionary *row in rows) [seen addObject:[row objectForKey:@"index"]];
    }
    assert(seen.count == 7);
    assert(sqlite3_close(db) == SQLITE_OK);
    puts("Seven independent favorites across two pages after clear passed");
}

static void dragonsFilter(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    const char *heroes[] = {"Mak", "Hero8", "TheDragons"};
    for (int i = 0; i < 3; i++) {
        char key[37], summary[128];
        snprintf(key, sizeof(key), "43038b47-ca68-440a-aec8-%012d", i);
        snprintf(summary, sizeof(summary), "{\"id\":\"%s\",\"hero\":\"%s\"}", key, heroes[i]);
        assert(BPPHistorySave(db, key, i, false, summary, "{}"));
    }
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    NSDictionary *all = list(archive, db, @"", 0, YES);
    assert(([[all objectForKey:@"heroes"] isEqual:@[@"TheDragons", @"Mak"]]));
    assert([[all objectForKey:@"total"] intValue] == 3);
    for (NSString *alias in @[@"Hero8", @"TheDragons"]) {
        NSDictionary *first = list(archive, db, alias, 0, NO);
        NSDictionary *second = list(archive, db, alias, 1, NO);
        assert([[first objectForKey:@"total"] intValue] == 2);
        assert([[[[first objectForKey:@"runs"] firstObject] objectForKey:@"hero"] isEqual:@"TheDragons"]);
        assert([[[[second objectForKey:@"runs"] firstObject] objectForKey:@"hero"] isEqual:@"Hero8"]);
    }
    assert(sqlite3_close(db) == SQLITE_OK);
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

static void resume_without_battles(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    BPPHistoryLink link = {123,456,0}, other = {123,789,0}, fresh = {124,456,0};
    const char *head = "{\"id\":\"same\",\"firstSeen\":1,\"time\":2,\"finished\":false,\"hero\":\"Mak\",\"day\":3,\"wins\":1,\"losses\":1,\"count\":0}";
    const char *body = "{\"schema\":2,\"latest\":{},\"battles\":[]}";
    assert(BPPHistorySaveLinked(db,link,"same",2,false,head,body));
    assert(!BPPHistoryRestore(db,&other,@"Mak",3,1,1));
    assert([BPPHistoryRestore(db,&fresh,@"Mak",3,1,1) count]==0);
    assert(!BPPHistoryRestore(db,&link,@"Mak",1,0,0));
    assert(!BPPHistoryRestore(db,&link,@"Mak",3,1,0));
    assert(!BPPHistoryRestore(db,&link,@"Jules",3,1,1));
    NSDictionary *checkpoint = BPPHistoryRestore(db,&link,@"Mak",3,1,1);
    NSString *key = [[checkpoint objectForKey:@"summary"] objectForKey:@"id"];
    assert([key isEqual:@"same"] && ![[checkpoint objectForKey:@"battles"] count]);
    assert(BPPHistorySaveLinked(db,link,key.UTF8String,3,false,head,body));
    char *rows = BPPHistoryList(db);
    NSString *expected = [NSString stringWithFormat:@"[%@]",[NSString stringWithUTF8String:head]];
    assert(rows && [[NSString stringWithUTF8String:rows] isEqual:expected]);
    sqlite3_free(rows);
    checkpoint = BPPHistoryRestore(db,&link,@"Mak",3,1,1);
    assert(checkpoint && link.generation==2);
    assert(BPPHistorySaveLinked(db,link,key.UTF8String,4,true,head,body));
    assert(!BPPHistoryRestore(db,&link,@"Mak",3,1,1));
    sqlite3_close(db);
}

static void restore(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    BPPHistoryLink link = {123,456,0};
    const char *head = "{\"id\":\"43038b47-ca68-440a-aec8-b32f7da96cf5\",\"firstSeen\":1,\"time\":2,\"finished\":false,\"hero\":\"Mak\",\"day\":3,\"wins\":2,\"losses\":0,\"count\":1}";
    const char *body = "{\"schema\":2,\"latest\":{},\"battles\":[{\"id\":\"battle\",\"day\":3}]}";
    assert(BPPHistorySaveLinked(db,link,"43038b47-ca68-440a-aec8-b32f7da96cf5",2,false,head,body));
    NSString *run = @"43038b47-ca68-440a-aec8-b32f7da96cf5";
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    assert(([archive page:@{@"action":@"favorite",@"id":run,@"index":@0} database:db]));
    assert(([archive page:@{@"action":@"note",@"id":run,@"index":@0,@"note":@"keep"} database:db]));
    assert(!BPPHistoryRestore(db,&link,@"Mak",2,2,0));
    assert(!BPPHistoryRestore(db,&link,@"Mak",3,1,0));
    assert(!BPPHistoryRestore(db,&link,@"Other",3,2,0));
    NSDictionary *checkpoint = BPPHistoryRestore(db,&link,@"Mak",4,3,0);
    assert([[[[checkpoint objectForKey:@"battles"] firstObject] objectForKey:@"id"] isEqual:@"battle"]);
    assert(BPPHistorySaveLinked(db,link,"43038b47-ca68-440a-aec8-b32f7da96cf5",3,false,head,"{}"));
    assert(!BPPHistoryRestore(db,&link,@"Mak",4,3,0));
    NSDictionary *page = [archive page:@{@"action":@"favorites",@"offset":@0,@"limit":@6} database:db];
    NSDictionary *saved = [[page objectForKey:@"runs"] firstObject];
    assert([[saved objectForKey:@"note"] isEqual:@"keep"]);
    assert([[[saved objectForKey:@"battle"] objectForKey:@"id"] isEqual:@"battle"]);
    sqlite3_close(db);
}
static void tooltip(void) {
    NSOrderedSet *both = [NSOrderedSet orderedSetWithArray:@[@"Heated", @"Chilled"]];
    assert(([BPPHistorySocketFlags(@{@3:both}, @1, @"Large") isEqual:both.array]));
    assert(!BPPHistorySocketFlags(@{@3:both}, @1, @"Medium"));
    NSDictionary *effects = @{@1:@"Heated", @2:@"Chilled", @3:@"Chilled", @4:@"Heated", @5:@"Other"};
    assert(([BPPHistorySocketFlags(effects, @1, @"Large") isEqual:@[@"Heated", @"Chilled"]]));
    assert(([BPPHistorySocketFlags(effects, @3, @"Medium") isEqual:@[@"Chilled", @"Heated"]]));
    assert(([BPPHistorySocketFlags(effects, @2, @"Small") isEqual:@[@"Chilled"]]));
    assert(!BPPHistorySocketFlags(effects, @5, @"Small"));
    assert(!BPPHistorySocketFlags(effects, nil, @"Small"));
    assert(!BPPHistorySocketFlags(effects, @9, @"Medium"));
    sqlite3 *db = BPPHistoryOpen(":memory:");
    NSString *run = @"43038b47-ca68-440a-aec8-b32f7da96cf5";
    NSString *card = @"43038b47-ca68-440a-aec8-b32f7da96cf6";
    BPPHistoryArchive *archive = [BPPHistoryArchive new];
    NSDictionary *skill = @{@"id":card,@"type":@"Skill",@"tier":@"Gold",@"instanceId":@"A",
                            @"attributes":@{@"DamageAmount":@(-11)}};
    NSDictionary *battle = @{@"id":@"b",@"duringCombat":@{@"time":@12,
        @"opponent":@{@"cards":@{@"skills":@[@{},skill]}}}};
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"battles":@[battle]} options:0 error:NULL];
    NSString *body = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    assert(BPPHistorySave(db,run.UTF8String,1,false,"{\"id\":\"43038b47-ca68-440a-aec8-b32f7da96cf5\"}",body.UTF8String));
    NSDictionary *query = @{@"action":@"tooltip",@"id":run,@"index":@0,@"battle":@"b",@"source":@"run",
        @"frame":@"duringCombat",@"time":@12,@"side":@"opponent",@"zone":@"skills",@"position":@1,
        @"template":card,@"instance":@"A"};
    assert([[archive page:query database:db] isEqual:skill]);
    NSDictionary *bad = @{@"frame":@"opening",@"battle":@"c",@"side":@"player",@"zone":@"board",
        @"position":@(YES),@"instance":@"a",@"template":run,@"time":@11,@"attributes":@{},@"index":@0.1};
    for (NSString *key in bad) {
        NSMutableDictionary *q = [query mutableCopy];
        [q setObject:[bad objectForKey:key] forKey:key];
        assert(![archive page:q database:db]);
    }
    assert(([archive page:@{@"action":@"favorite",@"id":run,@"index":@0} database:db]));
    for (id invalid in @[@(YES), @1.5, @"3", @2147483648LL, @(-2147483649LL), NSNull.null]) {
        NSMutableDictionary *badCard = [skill mutableCopy];
        [badCard setObject:@{@"DamageAmount":invalid} forKey:@"attributes"];
        NSDictionary *badBattle = @{@"id":@"b",@"duringCombat":@{@"time":@12,
            @"opponent":@{@"cards":@{@"skills":@[@{},badCard]}}}};
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"battles":@[badBattle]} options:0 error:NULL];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        assert(BPPHistorySave(db,run.UTF8String,2,false,"{}",text.UTF8String));
        assert(![archive page:query database:db]);
    }
    // A run without battles can replace latest. An old sample must never bind
    // to the newer card at the same position, even if both IDs are unchanged.
    NSDictionary *item = @{@"id":card,@"type":@"Item",@"tier":@"Diamond",@"instanceId":@"A",
        @"socketEffects":@[@"Heated",@"Chilled"],@"size":@"Small",@"enchantment":@"Toxic",@"tags":@[@"Weapon"],@"hiddenTags":@[],
        @"attributes":@{@"Heated":@3,@"Chilled":@0,@"CooldownMax":@2500,@"DamageAmount":@81}};
    NSDictionary *latestQuery = @{@"action":@"tooltip",@"id":run,@"index":@0,@"battle":@"",@"source":@"run",
        @"frame":@"opening",@"time":@13,@"side":@"player",@"zone":@"board",@"position":@0,
        @"template":card,@"instance":@"A"};
    for (int t=13; t<=14; ++t) {
        NSDictionary *sample = @{@"time":@(t),@"cards":@{@"board":@[item]}};
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"battles":@[],@"latest":sample} options:0 error:NULL];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        assert(BPPHistorySave(db,run.UTF8String,t,false,"{}",text.UTF8String));
        NSDictionary *found = [archive page:latestQuery database:db];
        if (t == 13) {
            NSDictionary *values = [found objectForKey:@"attributes"];
            assert([[values objectForKey:@"Chilled"] isEqual:@1]);
            assert([[values objectForKey:@"Heated"] isEqual:@3]);
            assert([[found objectForKey:@"enchantment"] isEqual:@"Toxic"]);
            assert([[found objectForKey:@"tier"] isEqual:@"Diamond"]);
        } else assert(!found);
    }
    assert(([archive page:@{@"action":@"delete",@"id":run} database:db]));
    assert(![archive page:query database:db]);
    NSMutableDictionary *favorite = [query mutableCopy];
    [favorite setObject:@"favorite" forKey:@"source"];
    assert([[archive page:favorite database:db] isEqual:skill]);
    assert(sqlite3_exec(db,"DROP TABLE favorites",NULL,NULL,NULL)==SQLITE_OK);
    assert(![archive page:favorite database:db]);
    sqlite3_close(db);
}

static void replayOpening(void) {
    char path[]="/tmp/bpp-opening-XXXXXX";
    int fd=mkstemp(path);
    assert(fd>=0);
    close(fd);
    sqlite3 *db=BPPHistoryOpen(path);
    NSDictionary *hand=@{@"board":@[@{@"instanceId":@"i",@"slot":@2}],@"skills":@[@{@"instanceId":@"s"}]};
    NSDictionary *battle=@{@"id":@"b",@"cards":hand,@"attributes":@{@"Level":@3},
        @"opponent":@{@"cards":hand,@"hero":@"Mak",@"name":@"??",@"rank":@"Gold"},@"duringCombat":@{@"cards":@{}}};
    NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"battles":@[@{@"id":@"a"},battle]} options:0 error:NULL];
    NSString *body=[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    assert(BPPHistorySave(db,"r",1,true,"{\"id\":\"r\",\"hero\":\"Dooley\"}",body.UTF8String));
    NSDictionary *opening=BPPHistoryReplayOpening(path,@"r",@"b");
    assert([[opening valueForKeyPath:@"player.hero"] isEqual:@"Dooley"]);
    assert([[opening valueForKeyPath:@"opponent.hero"] isEqual:@"Mak"]);
    assert([[opening valueForKeyPath:@"opponent.name"] isEqual:@"??"]);
    assert([[opening valueForKeyPath:@"opponent.rank"] isEqual:@"Gold"]);
    assert([[opening valueForKeyPath:@"player.cards"] isEqual:hand]);
    assert([[opening valueForKeyPath:@"opponent.cards"] isEqual:hand]);
    assert([[opening valueForKeyPath:@"player.attributes.Level"] isEqual:@3]);
    assert(!BPPHistoryReplayOpening(path,@"r",@"missing"));
    assert(!BPPHistoryReplayOpening(path,@"other",@"b"));
    NSData *favorite=[NSJSONSerialization dataWithJSONObject:battle options:0 error:NULL];
    sqlite3_stmt *statement=NULL;
    assert(sqlite3_prepare_v2(db,"INSERT INTO favorites(run,idx,added,hero,battle) VALUES('r',1,1,'Dooley',?)",
                              -1,&statement,NULL)==SQLITE_OK);
    assert(sqlite3_bind_text(statement,1,favorite.bytes,(int)favorite.length,SQLITE_TRANSIENT)==SQLITE_OK);
    assert(sqlite3_step(statement)==SQLITE_DONE && sqlite3_finalize(statement)==SQLITE_OK);
    assert(sqlite3_exec(db,"CREATE TABLE replay_trace(run TEXT,battle TEXT,payload BLOB);"
                       "INSERT INTO replay_trace VALUES('r','b',X'010203');",NULL,NULL,NULL)==SQLITE_OK);
    assert(sqlite3_close(db)==SQLITE_OK);
    db=BPPHistoryOpen(path);
    assert(db && BPPHistoryClear(db));
    assert([BPPHistoryReplayOpening(path,@"r",@"b") isEqual:opening]);
    assert(sqlite3_prepare_v2(db,"SELECT hex(payload) FROM replay_trace",-1,&statement,NULL)==SQLITE_OK);
    assert(sqlite3_step(statement)==SQLITE_ROW && !strcmp((const char *)sqlite3_column_text(statement,0),"010203"));
    assert(sqlite3_finalize(statement)==SQLITE_OK);
    sqlite3_close(db);
    unlink(path);
    assert(!BPPHistoryReplayOpening(path,@"r",@"b") && access(path,F_OK)!=0);
}

int main(void) {
    @autoreleasepool {
        disable_sqlite_json();
        replayOpening();
        tooltip();
        restore();
        resume_without_battles();
        exercise(1);
        exercise(2); // Shared runs_v2 schema with 0.5.9
        exercise(3);
        favoritePages();
        dragonsFilter();
        largeArchive();
    }
    return 0;
}
