#pragma once
#include <sqlite3.h>
#include <stdbool.h>
#include <stdint.h>

// Single serial owner. Returned text is owned by the caller (sqlite3_free).
sqlite3 *BPPHistoryOpen(const char *path);
bool BPPHistorySave(sqlite3 *db, const char *id, int64_t time, bool finished,
                    const char *summary, const char *detail);
char *BPPHistoryList(sqlite3 *db);
// One visible archive per serial connection. Refresh on open, preserve order through writes.
bool BPPHistoryStartArchive(sqlite3 *db);
char *BPPHistoryPage(sqlite3 *db, const char *hero, int offset, int limit, int64_t *total);
char *BPPHistoryHeroes(sqlite3 *db);
bool BPPHistoryClear(sqlite3 *db);
char *BPPHistoryDetail(sqlite3 *db, const char *id);
// Caller must already have verified identity. Never choose the most recent open row.
bool BPPHistoryResume(sqlite3 *db, const char *id, char **summary, char **detail);
bool BPPHistoryRefreshRank(sqlite3 *db, const char *id, const char *expected, const char *updated);
