// clang -std=c11 -Wall -Wextra -Werror -Isrc/ios tests/native/test_history.c src/ios/History{State,Store}.c -lsqlite3 -o /tmp/test_history
#define _POSIX_C_SOURCE 200809L
#include "HistoryState.h"
#include "HistoryStore.h"
#include "history_no_json.h"
#include <unistd.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

static void only_explicit_settlement_finishes_a_run(void) {
    BPPHistoryState state = {0};
    assert(!BPPHistoryObserve(&state, BPPHistoryReplay, 0, 0));
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, 0, 0));
    assert(BPPHistoryObserve(&state, BPPHistoryPlay, 0, 0) == BPPHistoryStart);
    assert(!BPPHistoryObserve(&state, BPPHistoryGap, -1, -1));
    assert(!BPPHistoryObserve(&state, BPPHistoryReplay, 0, 0));
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 0, 0));
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 1, 0) == BPPHistoryFinish);
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, -1, -1));
}

static void one_pvp_per_window_with_confirmed_counter_delta(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPlay, 2, 1);
    assert(BPPHistoryObserve(&state, BPPHistoryPvp, 2, 1) == BPPHistoryBattle);
    assert(!BPPHistoryObserve(&state, BPPHistoryPvp, 2, 1));
    assert(!BPPHistoryObserve(&state, BPPHistoryReplay, 3, 1));
    assert(!BPPHistoryObserve(&state, BPPHistoryPvp, 2, 1));
    assert(BPPHistoryObserve(&state, BPPHistoryPlay, 3, 1) == BPPHistoryWon);
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 3, 1));
    assert(BPPHistoryObserve(&state, BPPHistoryPvp, 3, 1) == BPPHistoryBattle);
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 3, 2) == (BPPHistoryLost | BPPHistoryFinish));
}

static void missing_counters_and_unknown_gaps_never_prove_a_win(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPvp, -1, 0);
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 0, 0));
    BPPHistoryObserve(&state, BPPHistoryPvp, 2, 0);
    BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 3, 0));
    BPPHistoryObserve(&state, BPPHistoryPvp, 3, 0);
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 5, 0) == BPPHistoryFinish);
}

static void reopening_keeps_the_last_confirmed_detail(void) {
    char path[] = "/tmp/bpp-history-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = BPPHistoryOpen(path);
    assert(db);
    sqlite3_stmt *pragma = NULL;
    assert(sqlite3_prepare_v2(db, "PRAGMA journal_mode", -1, &pragma, NULL) == SQLITE_OK);
    assert(sqlite3_step(pragma) == SQLITE_ROW && !strcmp((const char *)sqlite3_column_text(pragma, 0), "wal"));
    sqlite3_finalize(pragma);
    assert(sqlite3_prepare_v2(db, "PRAGMA synchronous", -1, &pragma, NULL) == SQLITE_OK);
    assert(sqlite3_step(pragma) == SQLITE_ROW && sqlite3_column_int(pragma, 0) == 1);
    sqlite3_finalize(pragma);
    sqlite3 *reader = NULL;
    assert(sqlite3_open_v2(path, &reader, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK);
    assert(BPPHistorySave(db, "a", 40, false, "摘要", "未确认"));
    assert(BPPHistorySave(db, "a", 41, true, "已结束", "两次战斗"));
    assert(BPPHistorySave(db, "a", 39, false, "旧", "旧"));
    char *committed = BPPHistoryDetail(reader, "a");
    assert(committed && !strcmp(committed, "两次战斗"));
    sqlite3_free(committed);
    sqlite3_close(reader);
    sqlite3_close(db);
    db = BPPHistoryOpen(path);
    char *detail = BPPHistoryDetail(db, "a");
    assert(detail && !strcmp(detail, "两次战斗"));
    sqlite3_free(detail);
    sqlite3_close(db);
    assert(remove(path) == 0);
}

static void listing_orders_ties_and_preserves_unconfirmed_records(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    assert(BPPHistorySave(db, "open", 1, false, "0", "未确认"));
    assert(BPPHistorySave(db, "b", 3, true, "2", "{}"));
    assert(BPPHistorySave(db, "a", 3, true, "1", "{}"));
    assert(BPPHistorySave(db, "A", 4, false, "3", "{}"));
    char *rows = BPPHistoryList(db);
    assert(rows && !strcmp(rows, "[3,2,1,0]"));
    sqlite3_free(rows);
    assert(BPPHistoryClear(db));
    rows = BPPHistoryList(db);
    assert(rows && !strcmp(rows, "[]"));
    sqlite3_free(rows);
    sqlite3_close(db);
}

static void new_run_evidence_does_not_complete_an_interrupted_run(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPvp, 1, 0);
    assert(!BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1));
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, -1, -1));
    assert(BPPHistoryObserve(&state, BPPHistoryPlay, 1, 0) == BPPHistoryStart);
}

static void unreadable_settlement_does_not_close_or_invent_a_result(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPvp, 0, 0);
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, -1, -1));
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 1, 0) == (BPPHistoryWon | BPPHistoryFinish));
}

static void a_reset_score_cannot_settle_the_previous_run(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPlay, 7, 1);
    BPPHistoryObserve(&state, BPPHistoryPvp, 7, 1);
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, 0, 0));
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 7, 2) == (BPPHistoryLost | BPPHistoryFinish));
}

// Fixture decoder for the C store. Production uses NSJSONSerialization.
static int fixture_hero(void *context, const char *runID, const char *summary, int bytes) {
    (void)context;
    assert(runID && bytes > 0);
    if (summary[0] != '{' || summary[bytes - 1] != '}') return -1;
    if (strstr(summary, "\"hero\":\"Vanessa\"")) return 1;
    if (strstr(summary, "\"hero\":\"Dooley\"")) return 2;
    return 0;
}

static void migrate_057_and_retry(void) {
    char path[] = "/tmp/bpp-old-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = NULL;
    assert(sqlite3_open(path, &db) == SQLITE_OK);
    const char *summary = "{\"id\":\"43038b47-ca68-440a-aec8-b32f7da96cf4\",\"hero\":\"Vanessa\",\"day\":2,\"wins\":1,\"losses\":0,\"finished\":false,\"time\":321,\"count\":1}";
    const char *detail = "{\"latest\":{\"time\":321,\"cards\":{\"board\":[],\"skills\":[]}},\"battles\":[{\"day\":1,\"time\":200,\"result\":\"unknown\",\"cards\":{}}],\"extra\":\"旧\"}";
    char *sql = sqlite3_mprintf(
        "CREATE TABLE runs_v1(id TEXT PRIMARY KEY, seen INTEGER NOT NULL, finished INTEGER NOT NULL,"
        "summary TEXT NOT NULL, detail TEXT NOT NULL);"
        "CREATE INDEX recent_v1 ON runs_v1(seen DESC,id DESC);"
        "CREATE TRIGGER trim_v1 AFTER INSERT ON runs_v1 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;"
        "CREATE TRIGGER trim_updated_v1 AFTER UPDATE ON runs_v1 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;"
        "INSERT INTO runs_v1 VALUES('43038b47-ca68-440a-aec8-b32f7da96cf4',321,0,%Q,%Q);"
        "CREATE TABLE runs_v2(id TEXT);", summary, detail);
    assert(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_free(sql);
    sqlite3_close(db);
    assert(!BPPHistoryOpen(path)); // conflicting schema must roll back
    assert(sqlite3_open(path, &db) == SQLITE_OK);
    assert(sqlite3_exec(db, "DROP TABLE runs_v2", NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_close(db);
    for (int i = 0; i < 2; i++) {
        db = BPPHistoryOpen(path);
        assert(db);
        char *list = BPPHistoryList(db), *expected = sqlite3_mprintf("[%s]", summary);
        int64_t total;
        assert(BPPHistoryStartArchive(db, fixture_hero, NULL));
        char *page = BPPHistoryPage(db, 1, 0, 6, &total);
        assert(total == 1 && page && !strcmp(page, expected));
        sqlite3_free(page);
        char *body = BPPHistoryDetail(db, "43038b47-ca68-440a-aec8-b32f7da96cf4");
        assert(list && !strcmp(list, expected) && body && !strcmp(body, detail));
        sqlite3_free(list);
        sqlite3_free(expected);
        sqlite3_free(body);
        sqlite3_close(db);
    }
    assert(remove(path) == 0);
}

static void list_exceeds_the_sqlite_single_value_limit(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    for (int i = 0; i < 3000; i++) {
        char key[16];
        snprintf(key, sizeof(key), "%d", i);
        assert(BPPHistorySave(db, key, i, false, "{\"day\":1}", "{}"));
    }
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1024);
    char *rows = BPPHistoryList(db);
    assert(rows && strlen(rows) == 30001 && !strcmp(rows + 29990, ",{\"day\":1}]"));
    sqlite3_free(rows);
    sqlite3_close(db);
}

static void resume_only_exact_unfinished_id(void) {
    char path[] = "/tmp/bpp-resume-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = BPPHistoryOpen(path);
    const char *head = "{\"id\":\"ABC\",\"hero\":\"Pygmalien\",\"finished\":false}";
    const char *body = "{\"latest\":{},\"battles\":[{\"result\":\"unknown\",\"cards\":{}},"
        "{\"cards\":{\"board\":[{\"attributes\":{\"DamageAmount\":15}}],\"skills\":[{\"id\":\"s\"}]},"
        "\"opponent\":{\"cards\":{\"board\":[{\"attributes\":{\"DamageAmount\":-2}}],"
        "\"skills\":[{\"id\":\"o\"}]}}}]}";
    assert(db && BPPHistorySave(db, "ABC", 1, false, head, body));
    sqlite3_close(db);
    db = BPPHistoryOpen(path);
    char *summary = NULL, *detail = NULL;
    assert(!BPPHistoryResume(db, NULL, &summary, &detail));
    assert(!BPPHistoryResume(db, "abc", &summary, &detail));
    assert(BPPHistoryResume(db, "ABC", &summary, &detail));
    assert(!strcmp(summary, head) && !strcmp(detail, body));
    sqlite3_free(summary);
    sqlite3_free(detail);
    assert(BPPHistorySave(db, "ABC", 2, true, "{}", body));
    assert(BPPHistorySave(db, "ABC", 3, true, "{}", "{}"));
    assert(!BPPHistoryResume(db, "ABC", &summary, &detail));
    detail = BPPHistoryDetail(db, "ABC");
    assert(detail && !strcmp(detail, body));
    sqlite3_free(detail);
    sqlite3_close(db);
    assert(remove(path) == 0);
}

static void counters_may_lag_the_return_to_play(void) {
    BPPHistoryState state = {0};
    BPPHistoryObserve(&state, BPPHistoryPvp, 3, 1);
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 3, 1));
    assert(!BPPHistoryObserve(&state, BPPHistoryGap, -1, -1));
    assert(BPPHistoryObserve(&state, BPPHistoryPlay, 4, 1) == BPPHistoryWon);
    assert(BPPHistoryObserve(&state, BPPHistoryPvp, 4, 1) == BPPHistoryBattle);
    assert(!BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1));
    assert(!BPPHistoryObserve(&state, BPPHistoryEnd, 0, 0));
    assert(BPPHistoryObserve(&state, BPPHistoryEnd, 5, 1) == BPPHistoryFinish);
}

static void both_sides_need_independent_evidence(void) {
    assert(!BPPHistoryOpponent(false, "Opponent"));
    assert(!BPPHistoryOpponent(true, NULL));
    assert(!BPPHistoryOpponent(true, "Player"));
    assert(BPPHistoryOpponent(true, "Opponent"));
    assert(!BPPHistoryMetadata(NULL, "Vanessa"));
    assert(!BPPHistoryMetadata("Vanessa", "Pygmalien"));
    assert(BPPHistoryMetadata("Vanessa", "Vanessa"));
    assert(!BPPHistoryMetadata("Common", "Common"));
    assert(!BPPHistoryMetadata("Unknown", "Unknown"));
}

static void delayed_rank_refresh_is_conditional(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db && BPPHistorySave(db, "id", 5, true, "{}", "{\"battles\":[]}"));
    assert(!BPPHistoryRefreshRank(db, "id", "other", "bad"));
    assert(BPPHistoryRefreshRank(db, "id", "{}", "{\"ratingDelta\":-15}"));
    assert(!BPPHistoryRefreshRank(db, "id", "{}", "bad"));
    char *rows = BPPHistoryList(db);
    assert(rows && !strcmp(rows, "[{\"ratingDelta\":-15}]"));
    sqlite3_free(rows);
    assert(BPPHistoryClear(db));
    assert(!BPPHistoryRefreshRank(db, "id", "{}", "bad"));
    sqlite3_close(db);
}

static void interruptions_require_identity_and_forward_progress(void) {
    BPPHistoryProgress first = { "Mak", 3, 2, 0 };
    BPPHistoryProgress later = { "Mak", 4, 3, 0 };
    assert(BPPHistoryContinues(true, first, later));
    assert(!BPPHistoryContinues(false, first, first));
    assert(!BPPHistoryContinues(true, later, first));
    later.wins = 0;
    assert(!BPPHistoryContinues(true, first, later));
    later.wins = -1;
    assert(BPPHistoryContinues(true, first, later));
    later.hero = "Vanessa";
    assert(!BPPHistoryContinues(true, first, later));
}

static void interrupted_list_returns_no_partial_json(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db && BPPHistorySave(db, "a", 1, false, "{}", "{}"));
    char huge[2048];
    memset(huge, '1', sizeof(huge) - 1);
    huge[sizeof(huge) - 1] = 0;
    assert(BPPHistorySave(db, "z", 0, false, huge, "{}"));
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1024);
    assert(!BPPHistoryList(db));
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 4096);
    char *rows = BPPHistoryList(db);
    assert(rows && strlen(rows) == 2052);
    sqlite3_free(rows);
    sqlite3_close(db);
}

static void inserting_settlements_trims_only_older_finished_runs(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db && BPPHistorySave(db, "open", 1, false, "0", "{}"));
    for (int i = 1; i <= 101; ++i) {
        char id[8];
        snprintf(id, sizeof(id), "%03d", i);
        assert(BPPHistorySave(db, id, 3, true, i == 101 ? "2" : "1", "{}"));
    }
    assert(!BPPHistoryDetail(db, "001"));
    char *rows = BPPHistoryList(db);
    assert(rows && !strncmp(rows, "[2,1,", 5) && strlen(rows) == 203 && !strcmp(rows + 200, ",0]"));
    sqlite3_free(rows);
    sqlite3_close(db);
}

static void migration_keeps_excess_until_an_update_settles(void) {
    char path[] = "/tmp/bpp-retention-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = NULL;
    assert(sqlite3_open(path, &db) == SQLITE_OK);
    // Seed an over-limit backup before attaching the 0.5.7 triggers.
    assert(sqlite3_exec(db,
        "CREATE TABLE runs_v1(id TEXT PRIMARY KEY, seen INTEGER NOT NULL, finished INTEGER NOT NULL,"
        "summary TEXT NOT NULL, detail TEXT NOT NULL);"
        "CREATE INDEX recent_v1 ON runs_v1(seen DESC,id DESC);"
        "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<102) "
        "INSERT INTO runs_v1 SELECT printf('%03d',i),i,1,'{\"finished\":true}',"
        "'{ \"extra\": \"旧-'||i||'\" }' FROM n;"
        "CREATE TRIGGER trim_v1 AFTER INSERT ON runs_v1 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;"
        "CREATE TRIGGER trim_updated_v1 AFTER UPDATE ON runs_v1 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;",
        NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_close(db);
    for (int pass = 0; pass < 2; pass++) {
        db = BPPHistoryOpen(path);
        assert(db);
        assert(BPPHistorySave(db, "open", 0, false, "{}", "{}"));
        assert(BPPHistorySave(db, "next", pass, false, "{}", "{}"));
        for (int i = 1; i <= 102; i++) {
            char key[8], expected[48];
            snprintf(key, sizeof(key), "%03d", i);
            snprintf(expected, sizeof(expected), "{ \"extra\": \"旧-%d\" }", i);
            char *body = BPPHistoryDetail(db, key);
            assert(body && !strcmp(body, expected));
            sqlite3_free(body);
        }
        sqlite3_close(db);
    }
    db = BPPHistoryOpen(path);
    assert(db && BPPHistorySave(db, "next", 103, true, "{}", "{}"));
    assert(!BPPHistoryDetail(db, "001") && !BPPHistoryDetail(db, "002") && !BPPHistoryDetail(db, "003"));
    char *oldest = BPPHistoryDetail(db, "004"), *pending = BPPHistoryDetail(db, "open");
    assert(oldest && pending);
    sqlite3_free(oldest);
    sqlite3_free(pending);
    sqlite3_close(db);
    assert(remove(path) == 0);
}

static void paged_archive(void) {
    sqlite3 *db = BPPHistoryOpen(":memory:");
    assert(db);
    assert(BPPHistorySave(db,"a",7,false,"{\"hero\":\"Dooley\",\"day\":1}","{}"));
    assert(BPPHistorySave(db,"b",7,false,"{\"hero\":\"Dooley\",\"day\":2}","{}"));
    assert(BPPHistorySave(db,"c",8,false,"{\"hero\":\"Vanessa\"}","{}"));
    int64_t total;
    assert(BPPHistoryStartArchive(db, fixture_hero, NULL));
    char *page = BPPHistoryPage(db,2,0,1,&total);
    assert(total == 2 && page && !strcmp(page,"[{\"hero\":\"Dooley\",\"day\":2}]"));
    sqlite3_free(page);
    // A new run and a newer checkpoint should not reorder an open archive.
    assert(BPPHistorySave(db,"d",9,false,"{\"hero\":\"Vanessa\"}","{}"));
    assert(BPPHistorySave(db,"a",10,false,"{\"hero\":\"Dooley\",\"day\":1}","{}"));
    page = BPPHistoryPage(db,0,2,1,&total);
    assert(total == 3 && page && !strcmp(page,"[{\"hero\":\"Dooley\",\"day\":1}]"));
    sqlite3_free(page);
    page = BPPHistoryPage(db,3,0,6,&total);
    assert(!total && page && !strcmp(page,"[]"));
    sqlite3_free(page);
    assert(BPPHistoryStartArchive(db, fixture_hero, NULL));
    page = BPPHistoryPage(db,0,0,1,&total);
    assert(total == 4 && page && !strcmp(page,"[{\"hero\":\"Dooley\",\"day\":1}]"));
    sqlite3_free(page);
    assert(!BPPHistoryPage(db,0,-1,1,&total));
    sqlite3_close(db);
}

// Replay the four local segments of three same-hero games. The probe-only
// candidate stays constant through the cold start and is still present at end.
// The collector gets no verified Run identity from that channel.
static void cold_start_segments(void) {
    char path[] = "/tmp/bpp-segments-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = BPPHistoryOpen(path);
    BPPHistoryState state = {0};
    const char *ids[] = {"first", "interrupted", "resumed", "next"};
    const int dayChanges[] = {0, 2, 1, 1};
    for (int i = 0; i < 4; i++) {
        if (i == 2) {
            sqlite3_close(db);
            db = BPPHistoryOpen(path);
            state = (BPPHistoryState){0};
        }
        assert(BPPHistoryObserve(&state, BPPHistoryPlay, 0, 0) == BPPHistoryStart);
        assert(BPPHistorySave(db, ids[i], i*10, false, "0", ids[i]));
        for (int day = 0; day < dayChanges[i]; day++) {
            assert(!BPPHistoryObserve(&state, BPPHistoryGap, -1, -1));
            assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 0, 0));
        }
        if (i == 1) continue;
        assert(BPPHistoryObserve(&state, BPPHistoryEnd, 0, 0) == BPPHistoryFinish);
        assert(BPPHistorySave(db, ids[i], i*10+1, true, "1", ids[i]));
    }
    char *rows = BPPHistoryList(db);
    // Three settlements, one distinct unfinished segment. The old probe
    // did not store a durable link. Never throw away its only copy.
    assert(rows && !strcmp(rows, "[1,1,0,1]"));
    for (int i = 0; i < 4; i++) {
        char *detail = BPPHistoryDetail(db, ids[i]);
        assert(detail && !strcmp(detail, ids[i]));
        sqlite3_free(detail);
    }
    sqlite3_free(rows);
    sqlite3_close(db);
    assert(remove(path) == 0);
}

static void restart_and_lobby(void) {
    char path[] = "/tmp/bpp-restart-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = BPPHistoryOpen(path);
    char *id, *head, *body;
    BPPHistoryEvidence e = {0};
    BPPHistoryIdentity first = {7,1}, empty = {0,1}, next = {9,1};
    BPPHistoryProgress p = {"hero",3,1,1}, q = {"hero",4,2,1};
    // A previously bound checkpoint. Startup with an already populated cache is tested separately.
    BPPHistoryEdge(&e, BPPBoundaryLobby, empty, true, 0, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, first, false, 5, 0);
    assert(BPPHistoryEdge(&e, BPPBoundaryStart, first, false, 13, 1));
    BPPHistoryLink link = {first.run,first.account,0};
    assert(BPPHistorySaveLinked(db,link,"initial",1,false,"1","opening"));
    sqlite3_close(db);
    db = BPPHistoryOpen(path);
    e = (BPPHistoryEvidence){0};
    BPPHistoryEdge(&e, BPPBoundaryTransition, (BPPHistoryIdentity){0}, true, 0, 0);
    BPPHistoryEdge(&e, BPPBoundaryLobby, empty, true, 11, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, empty, true, 46, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, first, false, 50, 0);
    bool trusted = BPPHistoryEdge(&e, BPPBoundaryStart, first, false, 55, 3);
    assert(BPPHistoryContinues(trusted, p, q));
    link = (BPPHistoryLink){e.last.run,e.last.account,0};
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 1 && !strcmp(id,"initial"));
    assert(BPPHistorySaveLinked(db,link,id,2,false,"2","opening,second"));
    sqlite3_free(id); sqlite3_free(head); sqlite3_free(body);
    BPPHistoryEdge(&e, BPPBoundaryLobby, first, false, 155, 0);
    BPPHistoryEvidence delayed = e;
    BPPHistoryEdge(&delayed, BPPBoundaryTransition, first, false, 455, 0);
    BPPHistoryEvidence expired = delayed;
    assert(BPPHistoryEdge(&delayed, BPPBoundaryStart, first, false, 460, 4));
    BPPHistoryEdge(&expired, BPPBoundaryTransition, first, false, 499, 0);
    assert(!BPPHistoryEdge(&expired, BPPBoundaryStart, first, false, 501, 4));
    BPPHistoryEdge(&e, BPPBoundaryTransition, first, false, 172, 0);
    trusted = BPPHistoryEdge(&e, BPPBoundaryStart, first, false, 180, 4);
    assert(BPPHistoryContinues(trusted, q, q));
    link = (BPPHistoryLink){e.last.run,e.last.account,0};
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 1 && !strcmp(body,"opening,second"));
    assert(BPPHistorySaveLinked(db,link,id,3,true,"3",body));
    sqlite3_free(id); sqlite3_free(head); sqlite3_free(body);
    BPPHistoryEdge(&e, BPPBoundaryEnd, first, false, 188, 4);
    BPPHistoryEdge(&e, BPPBoundaryLobby, first, false, 196, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, first, false, 226, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, next, false, 230, 0);
    assert(BPPHistoryEdge(&e, BPPBoundaryStart, next, false, 233, 1));
    link = (BPPHistoryLink){e.last.run,e.last.account,0};
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 0);
    assert(BPPHistorySaveLinked(db,link,"new",4,false,"4","new opening"));
    char *rows = BPPHistoryList(db);
    assert(rows && !strcmp(rows,"[4,3]"));
    sqlite3_free(rows);
    sqlite3_close(db);
    assert(!remove(path));
}

static void linked_checkpoints(void) {
    char path[] = "/tmp/bpp-linked-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    close(fd);
    sqlite3 *db = BPPHistoryOpen(path);
    char *id, *head, *body;
    BPPHistoryLink link = {7,1,0}, other = {7,2,0}, next = {9,1,0};
    assert(BPPHistorySave(db,"legacy",0,false,"0","legacy"));
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 0);
    assert(BPPHistorySaveLinked(db,link,"original",1,false,"1","battle-1"));
    sqlite3_close(db);
    db = BPPHistoryOpen(path);
    assert(BPPHistoryFind(db,&other,&id,&head,&body) == -1);
    assert(!BPPHistorySaveLinked(db,other,"conflict",2,false,"2","bad"));
    assert(!BPPHistoryDetail(db,"conflict"));
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 1);
    assert(!strcmp(id,"original") && !strcmp(body,"battle-1") && link.generation == 1);
    // Failure after reserving the next generation must roll it back.
    assert(!BPPHistorySaveLinked(db,link,id,0,false,"0","older"));
    assert(BPPHistorySaveLinked(db,link,id,2,false,"2","battle-1,battle-2"));
    assert(!BPPHistorySaveLinked(db,link,id,3,true,"3","stale"));
    sqlite3_free(id); sqlite3_free(head); sqlite3_free(body);
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == 1);
    assert(BPPHistorySaveLinked(db,link,id,4,true,"4",body));
    sqlite3_free(id); sqlite3_free(head); sqlite3_free(body);
    assert(BPPHistoryFind(db,&link,&id,&head,&body) == -1);
    assert(BPPHistorySaveLinked(db,next,"next",5,false,"5","new"));
    body = BPPHistoryDetail(db,"original");
    assert(!strcmp(body,"battle-1,battle-2"));
    sqlite3_free(body);
    char *rows = BPPHistoryList(db);
    assert(!strcmp(rows,"[5,4,0]"));
    sqlite3_free(rows);
    assert(BPPHistoryClear(db));
    assert(BPPHistoryFind(db,&next,&id,&head,&body) == 0);
    sqlite3_close(db);
    assert(!remove(path));
}
static void resume_without_edge(void) {
    BPPHistoryIdentity id = {7,1};
    BPPHistoryEvidence e = {0};
    BPPHistoryEdge(&e, BPPBoundaryLobby, id, false, 480, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, id, false, 490, 0);
    assert(!BPPHistoryEdge(&e, BPPBoundaryStart, id, false, 495, 3));
    assert(e.returning && !e.bound);
    BPPHistoryProgress saved = {"Mak",3,1,1};
    assert(BPPHistoryContinues(e.returning, saved, saved));
    assert(!BPPHistoryContinues(e.returning, saved, (BPPHistoryProgress){"Jules",3,1,1}));
    assert(!BPPHistoryContinues(e.returning, saved, (BPPHistoryProgress){"Mak",2,1,1}));
    assert(!BPPHistoryContinues(e.returning, saved, (BPPHistoryProgress){"Mak",3,0,1}));
    BPPHistoryState state = {.active=true, .wins=1, .losses=1};
    assert(!BPPHistoryObserve(&state, BPPHistoryPlay, 1, 1));
    assert(BPPHistoryObserve(&state, BPPHistoryPvp, 1, 1)==BPPHistoryBattle);
    for (int i=0;i<6;i++) {
        e = (BPPHistoryEvidence){.last=id, .ambiguous=i==5};
        BPPHistoryIdentity sample = i==0 ? (BPPHistoryIdentity){7,2} :
            i==1 ? (BPPHistoryIdentity){9,1} : i==2 ? (BPPHistoryIdentity){0,1} :
            i==3 ? (BPPHistoryIdentity){7,0} : id;
        assert(!BPPHistoryEdge(&e, BPPBoundaryStart, sample, false, 500, i==4 ? 1 : 3));
        assert(!e.returning && !e.bound);
    }
}

static void ambiguous_edges(void) {
    BPPHistoryIdentity old = {7,1}, empty = {0,1}, other = {7,2}, failed = {0,0};
    BPPHistoryEvidence e = {0};
    BPPHistoryEdge(&e, BPPBoundaryLobby, old, false, 0, 0);
    BPPHistoryEdge(&e, BPPBoundaryTransition, old, false, 4, 0);
    assert(!BPPHistoryEdge(&e, BPPBoundaryStart, old, false, 8, 4));
    for (int i = 0; i < 6; i++) {
        e = (BPPHistoryEvidence){0};
        BPPHistoryEdge(&e, BPPBoundaryLobby, empty, true, 0, 0);
        BPPHistoryEdge(&e, BPPBoundaryTransition, old, false, 1, 0);
        if (i == 0) BPPHistoryEdge(&e, BPPBoundaryTransition, failed, false, 2, 0);
        if (i == 1) BPPHistoryEdge(&e, BPPBoundaryTransition, other, false, 2, 0);
        if (i == 2) BPPHistoryEdge(&e, BPPBoundaryTransition, (BPPHistoryIdentity){8,1}, false, 2, 0);
        if (i < 3) {
            BPPHistoryEdge(&e, BPPBoundaryTransition, old, false, 3, 0);
            assert(!BPPHistoryEdge(&e, BPPBoundaryStart, old, false, 4, 4));
            continue;
        }
        assert(BPPHistoryEdge(&e, BPPBoundaryStart, old, false, 4, 4));
        if (i == 3) BPPHistoryEdge(&e, BPPBoundaryEnd, old, false, 5, 4);
        BPPHistoryEdge(&e, BPPBoundaryLobby, old, false, 6, 0);
        BPPHistoryEdge(&e, BPPBoundaryTransition, old, false, 10, 0);
        BPPHistoryEvidence copy = e;
        assert(!BPPHistoryEdge(&copy, BPPBoundaryStart, other, false, 15, 1));
        copy = e;
        assert(!BPPHistoryEdge(&copy, BPPBoundaryStart, (BPPHistoryIdentity){8,1}, false, 15, 1));
        assert(BPPHistoryEdge(&e, BPPBoundaryStart, old, false, i == 4 ? 60 : 15, 1) == (i == 5));
    }
}
int main(void) {
    assert(BPPHistoryNewPeak("Ranked", 100, 151, 150, 151));
    assert(!BPPHistoryNewPeak("Ranked", 100, 150, 150, 150));
    assert(!BPPHistoryNewPeak("Ranked", 160, 151, 150, 151));
    assert(!BPPHistoryNewPeak("Ranked", 100, 151, 150, 152));
    assert(!BPPHistoryNewPeak("Ranked", 100, 151, 150, -1));
    assert(BPPHistoryNewPeak("Ranked", 0, 151, -1, 151));
    assert(!BPPHistoryNewPeak("Tournament", 100, 151, 150, 151));
    BPPHistoryProgress last = {NULL,1,0,0};
    assert(BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,1,1,0}) == BPPHistoryWon);
    assert(BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,2,0,1}) == BPPHistoryLost);
    assert(!BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,1,2,0}));
    assert(!BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,1,1,1}));
    assert(!BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,3,1,0}));
    assert(!BPPHistoryRecoveredResult(last,(BPPHistoryProgress){NULL,1,-1,1}));
    disable_sqlite_json();
    restart_and_lobby();
    linked_checkpoints();
    ambiguous_edges();
    resume_without_edge();
    cold_start_segments();
    paged_archive();
    migration_keeps_excess_until_an_update_settles();
    inserting_settlements_trims_only_older_finished_runs();
    interrupted_list_returns_no_partial_json();
    interruptions_require_identity_and_forward_progress();
    delayed_rank_refresh_is_conditional();
    both_sides_need_independent_evidence();
    counters_may_lag_the_return_to_play();
    resume_only_exact_unfinished_id();
    list_exceeds_the_sqlite_single_value_limit();
    migrate_057_and_retry();
    a_reset_score_cannot_settle_the_previous_run();
    unreadable_settlement_does_not_close_or_invent_a_result();
    new_run_evidence_does_not_complete_an_interrupted_run();
    listing_orders_ties_and_preserves_unconfirmed_records();
    reopening_keeps_the_last_confirmed_detail();
    missing_counters_and_unknown_gaps_never_prove_a_win();
    one_pvp_per_window_with_confirmed_counter_delta();
    only_explicit_settlement_finishes_a_run();
    puts("History tests passed");
}
