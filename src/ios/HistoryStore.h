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
// Return a positive, stable key for a hero, 0 for missing hero, -1 to skip a bad row.
// The UTF-8 bytes are valid only during this call.
typedef int (*BPPHistoryHeroKey)(void *context, const char *runID, const char *summary, int bytes);
bool BPPHistoryStartArchive(sqlite3 *db, BPPHistoryHeroKey key, void *context);
char *BPPHistoryPage(sqlite3 *db, int hero, int offset, int limit, int64_t *total);
bool BPPHistoryClear(sqlite3 *db);
char *BPPHistoryDetail(sqlite3 *db, const char *id);
// Caller must already have verified identity. Never choose the most recent open row.
bool BPPHistoryResume(sqlite3 *db, const char *id, char **summary, char **detail);
bool BPPHistoryRefreshRank(sqlite3 *db, const char *id, const char *expected, const char *updated);

// generation == 0 inserts a new bound row. A positive generation must
// still own the same unfinished row at commit time.
typedef struct { uint64_t run, account; int64_t generation; } BPPHistoryLink;
bool BPPHistorySaveLinked(sqlite3 *db, BPPHistoryLink link, const char *id, int64_t time,
                          bool finished, const char *summary, const char *detail);
// 0 absent, 1 unique open match, -1 conflict/error. Caller frees all text.
int BPPHistoryFind(sqlite3 *db, BPPHistoryLink *link, char **id, char **summary, char **detail);
