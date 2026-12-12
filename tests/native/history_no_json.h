#pragma once
#include "HistoryStore.h"
#include <assert.h>
#include <stddef.h>

// Install on each connection before the first statement, including migration.
static int deny_json(void *unused, int action, const char *first, const char *second,
                     const char *database, const char *trigger) {
    (void)unused; (void)first; (void)database; (void)trigger;
    if (action == SQLITE_FUNCTION && second && sqlite3_strnicmp(second, "json", 4) == 0)
        return SQLITE_DENY;
    return SQLITE_OK;
}

static int without_json(sqlite3 *db, char **message, const sqlite3_api_routines *api) {
    (void)message; (void)api;
    return sqlite3_set_authorizer(db, deny_json, NULL);
}

static void disable_sqlite_json(void) {
    assert(sqlite3_auto_extension((void (*)(void))without_json) == SQLITE_OK);
    sqlite3 *probe = BPPHistoryOpen(":memory:");
    assert(probe);
    assert(sqlite3_exec(probe, "SELECT json_extract('{}','$.hero')", NULL, NULL, NULL) != SQLITE_OK);
    assert(sqlite3_exec(probe, "SELECT json_quote('Dooley')", NULL, NULL, NULL) != SQLITE_OK);
    sqlite3_close(probe);
}
