#include "HistoryStore.h"
#include <stddef.h>

sqlite3 *BPPHistoryOpen(const char *path) {
    sqlite3 *db = NULL;
    if (sqlite3_open(path, &db) == SQLITE_OK) {
        sqlite3_busy_timeout(db, 750);
        if (sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS runs_v1("
            "id TEXT PRIMARY KEY, seen INTEGER NOT NULL, finished INTEGER NOT NULL,"
            "summary TEXT NOT NULL, detail TEXT NOT NULL);"
            "CREATE INDEX IF NOT EXISTS recent_v1 ON runs_v1(seen DESC,id DESC);"
            "CREATE TRIGGER IF NOT EXISTS trim_v1 AFTER INSERT ON runs_v1 WHEN NEW.finished=1 "
            "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
            "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;"
            "CREATE TRIGGER IF NOT EXISTS trim_updated_v1 AFTER UPDATE ON runs_v1 WHEN NEW.finished=1 "
            "BEGIN DELETE FROM runs_v1 WHERE id IN (SELECT id FROM runs_v1 WHERE finished=1 "
            "ORDER BY seen DESC,id DESC LIMIT -1 OFFSET 100); END;",
            NULL, NULL, NULL) == SQLITE_OK) return db;
    }
    sqlite3_close(db);
    return NULL;
}

bool BPPHistorySave(sqlite3 *db, const char *id, int64_t time, bool finished,
                    const char *summary, const char *detail) {
    sqlite3_stmt *s = NULL;
    const char *sql = "INSERT INTO runs_v1 VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET "
        "seen=excluded.seen,finished=excluded.finished,summary=excluded.summary,detail=excluded.detail "
        "WHERE finished=0 AND excluded.seen>=seen";
    bool saved = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, id, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_int64(s, 2, time) == SQLITE_OK &&
        sqlite3_bind_int(s, 3, finished) == SQLITE_OK &&
        sqlite3_bind_text(s, 4, summary, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_bind_text(s, 5, detail, -1, SQLITE_STATIC) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_DONE;
    sqlite3_finalize(s);
    return saved;
}

char *BPPHistoryDetail(sqlite3 *db, const char *id) {
    sqlite3_stmt *s = NULL;
    char *detail = NULL;
    if (sqlite3_prepare_v2(db, "SELECT detail FROM runs_v1 WHERE id=?", -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, id, -1, SQLITE_STATIC) == SQLITE_OK && sqlite3_step(s) == SQLITE_ROW)
        detail = sqlite3_mprintf("%s", sqlite3_column_text(s, 0));
    sqlite3_finalize(s);
    return detail;
}

char *BPPHistoryList(sqlite3 *db) {
    sqlite3_stmt *s = NULL;
    char *rows = NULL;
    const char *sql = "SELECT '['||coalesce(group_concat(summary), '')||']' FROM "
                      "(SELECT summary FROM runs_v1 ORDER BY seen DESC,id DESC)";
    if (sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK && sqlite3_step(s) == SQLITE_ROW)
        rows = sqlite3_mprintf("%s", sqlite3_column_text(s, 0));
    sqlite3_finalize(s);
    return rows;
}

bool BPPHistoryClear(sqlite3 *db) {
    return sqlite3_exec(db, "DELETE FROM runs_v1", NULL, NULL, NULL) == SQLITE_OK;
}
