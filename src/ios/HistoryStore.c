#include "HistoryStore.h"
#include <stddef.h>
#include <string.h>

static bool execute(sqlite3 *db, const char *sql) {
    return sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK;
}

static bool migrate(sqlite3 *db) {
    sqlite3_stmt *s = NULL;
    if (sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &s, NULL) != SQLITE_OK) return false;
    int version = sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int(s, 0) : -1;
    if (sqlite3_finalize(s) != SQLITE_OK) return false;
    if (version == 3)
        return execute(db, "SELECT id,seen,finished,summary,detail FROM runs_v2 LIMIT 0;"
                           "SELECT run,idx,added,hero,battle,note FROM favorites LIMIT 0");
    if (version == 2 && !execute(db, "SELECT id,seen,finished,summary,detail FROM runs_v2 LIMIT 0")) return false;
    if (version != 0 && version != 2) return false;

    // 0.5.7 used the default user_version. Copy opaque JSON, including unknown keys,
    // before retiring the original table and both of its automatic trim triggers.
    if (!version && !execute(db,
        "CREATE TABLE IF NOT EXISTS runs_v1(id TEXT PRIMARY KEY, seen INTEGER NOT NULL,"
        "finished INTEGER NOT NULL, summary TEXT NOT NULL, detail TEXT NOT NULL);"
        "CREATE TABLE runs_v2(id TEXT PRIMARY KEY NOT NULL, seen INTEGER NOT NULL,"
        "finished INTEGER NOT NULL, summary TEXT NOT NULL, detail TEXT NOT NULL);"
        "INSERT INTO runs_v2 SELECT id,seen,finished,summary,detail FROM runs_v1;"
        "DROP TABLE runs_v1;"
        "CREATE INDEX recent_v2 ON runs_v2(seen DESC,id DESC);")) return false;
    // A favorite is an independent copy, even after its source is cleared or trimmed.
    return execute(db,
        "CREATE TABLE favorites(run TEXT NOT NULL,idx INTEGER NOT NULL,added INTEGER NOT NULL,"
        "hero TEXT NOT NULL,battle TEXT NOT NULL,note TEXT NOT NULL DEFAULT '',PRIMARY KEY(run,idx));"
        "CREATE INDEX saved_order ON favorites(added DESC,run DESC,idx DESC);"
        "PRAGMA user_version=3;");
}

// Install only after the copy, including when opening a pre-release v2 database.
// Creating the triggers never trims existing rows.
static bool installRetention(sqlite3 *db) {
    return execute(db,
        "CREATE TABLE IF NOT EXISTS replay_trace(run TEXT NOT NULL,battle TEXT PRIMARY KEY NOT NULL,payload BLOB NOT NULL);"
        "CREATE INDEX IF NOT EXISTS trace_run ON replay_trace(run);"
        "CREATE TRIGGER IF NOT EXISTS forget_trace AFTER DELETE ON runs_v2 "
        "BEGIN DELETE FROM replay_trace WHERE run=OLD.id; END;"
        "CREATE TABLE IF NOT EXISTS history_links(candidate INTEGER PRIMARY KEY,account INTEGER NOT NULL,"
        "id TEXT UNIQUE NOT NULL,generation INTEGER NOT NULL);"
        "CREATE TRIGGER IF NOT EXISTS forget_link AFTER DELETE ON runs_v2 "
        "BEGIN DELETE FROM history_links WHERE id=OLD.id; END;"
        "CREATE TRIGGER IF NOT EXISTS trim_v2 AFTER INSERT ON runs_v2 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v2 WHERE id IN (SELECT id FROM runs_v2 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;"
        "CREATE TRIGGER IF NOT EXISTS trim_updated_v2 AFTER UPDATE ON runs_v2 WHEN NEW.finished=1 "
        "BEGIN DELETE FROM runs_v2 WHERE id IN (SELECT id FROM runs_v2 WHERE finished=1 "
        "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;");
}

sqlite3 *BPPHistoryOpen(const char *path) {
    sqlite3 *db = NULL;
    if (sqlite3_open(path, &db) == SQLITE_OK && sqlite3_busy_timeout(db, 750) == SQLITE_OK &&
        execute(db, "BEGIN IMMEDIATE")) {
        if (migrate(db) && installRetention(db) && execute(db, "COMMIT")) return db;
        execute(db, "ROLLBACK");
    }
    sqlite3_close(db);
    return NULL;
}

bool BPPHistorySave(sqlite3 *db, const char *id, int64_t time, bool finished,
                    const char *summary, const char *detail) {
    sqlite3_stmt *s = NULL;
    const char *sql = "INSERT INTO runs_v2 VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET "
        "seen=excluded.seen,finished=excluded.finished,summary=excluded.summary,detail=excluded.detail "
        "WHERE finished=0 AND excluded.seen>=seen";
    bool saved = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, id, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_int64(s, 2, time) == SQLITE_OK &&
        sqlite3_bind_int(s, 3, finished) == SQLITE_OK &&
        sqlite3_bind_text(s, 4, summary, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_text(s, 5, detail, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_DONE;
    return sqlite3_finalize(s) == SQLITE_OK && saved;
}

static char *copyColumn(sqlite3_stmt *s, int index) {
    const unsigned char *value = sqlite3_column_text(s, index);
    int bytes = sqlite3_column_bytes(s, index);
    if (!value || bytes <= 0 || memchr(value, 0, bytes)) return NULL;
    return sqlite3_mprintf("%s", value);
}

static bool lookup(sqlite3 *db, const char *id, char **summary, char **detail) {
    if (summary) *summary = NULL;
    *detail = NULL;
    if (!db || !id || !*id) return false;
    sqlite3_stmt *s = NULL;
    const char *sql = summary ? "SELECT detail,summary FROM runs_v2 WHERE id=? AND finished=0"
                              : "SELECT detail FROM runs_v2 WHERE id=?";
    if (sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, id, -1, SQLITE_STATIC) == SQLITE_OK && sqlite3_step(s) == SQLITE_ROW) {
        *detail = copyColumn(s, 0);
        if (summary) *summary = copyColumn(s, 1);
    }
    if (sqlite3_finalize(s) == SQLITE_OK && *detail && (!summary || *summary)) return true;
    sqlite3_free(*detail);
    *detail = NULL;
    if (summary) {
        sqlite3_free(*summary);
        *summary = NULL;
    }
    return false;
}

bool BPPHistoryResume(sqlite3 *db, const char *id, char **summary, char **detail) {
    return summary && detail && summary != detail && lookup(db, id, summary, detail);
}

char *BPPHistoryDetail(sqlite3 *db, const char *id) {
    char *detail;
    lookup(db, id, NULL, &detail);
    return detail;
}

static char *readRows(sqlite3_stmt *s) {
    size_t capacity = 256, used = 1;
    char *rows = sqlite3_malloc64(capacity);
    if (!rows) goto fail;
    rows[0] = '[';
    int rc;
    while ((rc = sqlite3_step(s)) == SQLITE_ROW) {
        const unsigned char *value = sqlite3_column_text(s, 0);
        int bytes = sqlite3_column_bytes(s, 0);
        if (!value || bytes <= 0 || memchr(value, 0, bytes) ||
            used > SIZE_MAX - (size_t)bytes - 3) goto fail;
        size_t required = used + (size_t)bytes + 3;
        if (required > capacity) {
            capacity = required > SIZE_MAX / 2 ? required : required * 2;
            char *larger = sqlite3_realloc64(rows, capacity);
            if (!larger) goto fail;
            rows = larger;
        }
        if (used > 1) rows[used++] = ',';
        memcpy(rows + used, value, bytes);
        used += bytes;
    }
    if (rc != SQLITE_DONE) goto fail;
    if (sqlite3_finalize(s) != SQLITE_OK) {
        sqlite3_free(rows);
        return NULL;
    }
    rows[used++] = ']';
    rows[used] = 0;
    return rows;
fail:
    sqlite3_finalize(s);
    sqlite3_free(rows);
    return NULL;
}

char *BPPHistoryList(sqlite3 *db) {
    sqlite3_stmt *s = NULL;
    if (sqlite3_prepare_v2(db, "SELECT summary FROM runs_v2 ORDER BY seen DESC,id DESC",
                           -1, &s, NULL) != SQLITE_OK) return NULL;
    return readRows(s);
}

// The caller decodes one borrowed summary at a time. Keep just its filter
// key and run ID in capture order. Never copy detail blobs into the index.
bool BPPHistoryStartArchive(sqlite3 *db, BPPHistoryHeroKey key, void *context) {
    if (!key || !execute(db, "SAVEPOINT archive_refresh")) return false;
    sqlite3_stmt *read = NULL, *insert = NULL;
    bool ok = execute(db, "DROP TABLE IF EXISTS temp.archive_keys;"
                          "CREATE TEMP TABLE archive_keys(id TEXT NOT NULL,hero INTEGER NOT NULL)") &&
        sqlite3_prepare_v2(db, "SELECT id,summary FROM runs_v2 ORDER BY seen DESC,id DESC",
                           -1, &read, NULL) == SQLITE_OK &&
        sqlite3_prepare_v2(db, "INSERT INTO temp.archive_keys VALUES(?,?)", -1, &insert, NULL) == SQLITE_OK;
    int rc = SQLITE_ERROR;
    while (ok && (rc = sqlite3_step(read)) == SQLITE_ROW) {
        const char *runID = (const char *)sqlite3_column_text(read, 0);
        const char *summary = (const char *)sqlite3_column_text(read, 1);
        int bytes = sqlite3_column_bytes(read, 1);
        if (!runID || !summary) {
            ok = false;
            break;
        }
        if (!*runID || memchr(runID, 0, sqlite3_column_bytes(read, 0))) continue;
        if (!bytes || memchr(summary, 0, bytes)) continue;
        int hero = key(context, runID, summary, bytes);
        if (hero < 0) continue;
        ok = sqlite3_bind_value(insert, 1, sqlite3_column_value(read, 0)) == SQLITE_OK &&
             sqlite3_bind_int(insert, 2, hero) == SQLITE_OK &&
             sqlite3_step(insert) == SQLITE_DONE && sqlite3_reset(insert) == SQLITE_OK;
    }
    int readStatus = sqlite3_finalize(read);
    int writeStatus = sqlite3_finalize(insert);
    if (ok && rc == SQLITE_DONE && readStatus == SQLITE_OK && writeStatus == SQLITE_OK &&
        execute(db, "RELEASE archive_refresh")) return true;
    execute(db, "ROLLBACK TO archive_refresh; RELEASE archive_refresh");
    return false;
}

// HistoryQueue serializes writes across both statements. Hero 0 selects all runs.
char *BPPHistoryPage(sqlite3 *db, int hero, int offset, int limit, int64_t *total) {
    if (hero < 0 || !total || offset < 0 || limit < 1 || limit > 100) return NULL;
    sqlite3_stmt *s = NULL;
    const char *count = "SELECT count(*) FROM temp.archive_keys a JOIN runs_v2 USING(id) "
                        "WHERE ?1=0 OR a.hero=?1";
    if (sqlite3_prepare_v2(db, count, -1, &s, NULL) != SQLITE_OK ||
        sqlite3_bind_int(s, 1, hero) != SQLITE_OK ||
        sqlite3_step(s) != SQLITE_ROW) goto fail;
    *total = sqlite3_column_int64(s, 0);
    if (sqlite3_finalize(s) != SQLITE_OK) return NULL;
    const char *sql = "SELECT summary FROM temp.archive_keys a JOIN runs_v2 USING(id) "
                      "WHERE ?1=0 OR a.hero=?1 ORDER BY a.rowid LIMIT ?2 OFFSET ?3";
    if (sqlite3_prepare_v2(db, sql, -1, &s, NULL) != SQLITE_OK ||
        sqlite3_bind_int(s, 1, hero) != SQLITE_OK ||
        sqlite3_bind_int(s, 2, limit) != SQLITE_OK ||
        sqlite3_bind_int(s, 3, offset) != SQLITE_OK) goto fail;
    return readRows(s);
fail:
    sqlite3_finalize(s);
    return NULL;
}

bool BPPHistoryClear(sqlite3 *db) {
    if (!execute(db, "SAVEPOINT archive_clear")) return false;
    if (execute(db, "DROP TABLE IF EXISTS temp.archive_keys; DELETE FROM runs_v2; RELEASE archive_clear"))
        return true;
    execute(db, "ROLLBACK TO archive_clear; RELEASE archive_clear");
    return false;
}

// A delayed cache refresh must never reopen a run or recreate a cleared record.
bool BPPHistoryRefreshRank(sqlite3 *db, const char *id, const char *expected, const char *updated) {
    sqlite3_stmt *s = NULL;
    const char *sql = "UPDATE runs_v2 SET summary=? WHERE id=? AND finished=1 AND summary=?";
    bool changed = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, updated, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_text(s, 2, id, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_text(s, 3, expected, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1;
    return sqlite3_finalize(s) == SQLITE_OK && changed;
}

int BPPHistoryFind(sqlite3 *db, BPPHistoryLink *link, char **id, char **summary, char **detail) {
    *id = *summary = *detail = NULL;
    sqlite3_stmt *s = NULL;
    const char *sql = "SELECT l.id,r.summary,r.detail,l.account,l.generation,r.finished "
                      "FROM history_links l LEFT JOIN runs_v2 r USING(id) WHERE candidate=?";
    int result = -1;
    if (db && link->run && link->account &&
        sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_int64(s, 1, (int64_t)link->run) == SQLITE_OK) {
        int rc = sqlite3_step(s);
        if (rc == SQLITE_DONE) result = 0;
        if (rc == SQLITE_ROW && (uint64_t)sqlite3_column_int64(s, 3) == link->account &&
            sqlite3_column_int64(s, 4) > 0 && sqlite3_column_int(s, 5) == 0) {
            link->generation = sqlite3_column_int64(s, 4);
            *id = copyColumn(s, 0);
            *summary = copyColumn(s, 1);
            *detail = copyColumn(s, 2);
            if (*id && *summary && *detail && sqlite3_step(s) == SQLITE_DONE) result = 1;
        }
    }
    if (sqlite3_finalize(s) != SQLITE_OK) result = -1;
    if (result != 1) {
        sqlite3_free(*id);
        sqlite3_free(*summary);
        sqlite3_free(*detail);
        *id = *summary = *detail = NULL;
        link->generation = 0;
    }
    return result;
}

bool BPPHistorySaveLinked(sqlite3 *db, BPPHistoryLink link, const char *id, int64_t time,
                          bool finished, const char *summary, const char *detail) {
    if (!db || !link.run || !link.account || link.generation < 0 || link.generation == INT64_MAX ||
        !execute(db, "SAVEPOINT checkpoint")) return false;
    sqlite3_stmt *s = NULL;
    const char *sql = link.generation ?
        "UPDATE history_links SET generation=generation+1 WHERE candidate=?1 AND account=?2 AND id=?3 "
        "AND generation=?4 AND EXISTS(SELECT 1 FROM runs_v2 WHERE id=?3 AND finished=0)" :
        "INSERT INTO history_links SELECT ?1,?2,?3,?4+1 WHERE NOT EXISTS(SELECT 1 FROM runs_v2 WHERE id=?3)";
    bool ok = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_int64(s, 1, (int64_t)link.run) == SQLITE_OK &&
        sqlite3_bind_int64(s, 2, (int64_t)link.account) == SQLITE_OK &&
        sqlite3_bind_text(s, 3, id, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_int64(s, 4, link.generation) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1;
    if (sqlite3_finalize(s) == SQLITE_OK && ok &&
        BPPHistorySave(db, id, time, finished, summary, detail) && sqlite3_changes(db) == 1 &&
        execute(db, "RELEASE checkpoint")) return true;
    execute(db, "ROLLBACK TO checkpoint; RELEASE checkpoint");
    return false;
}
