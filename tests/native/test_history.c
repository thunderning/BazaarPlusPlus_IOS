// clang -std=c11 -Wall -Wextra -Werror -Isrc/ios tests/native/test_history.c src/ios/History{State,Store}.c -lsqlite3 -o /tmp/test_history
#define _POSIX_C_SOURCE 200809L
#include "HistoryState.h"
#include "HistoryStore.h"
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
    assert(BPPHistorySave(db, "a", 40, false, "摘要", "未确认"));
    assert(BPPHistorySave(db, "a", 41, true, "已结束", "两次战斗"));
    assert(BPPHistorySave(db, "a", 39, false, "旧", "旧"));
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
    for (int i = 1; i <= 101; ++i) {
        char id[8];
        snprintf(id, sizeof(id), "%03d", i);
        assert(BPPHistorySave(db, id, 3, true, i == 101 ? "2" : "1", "detail"));
    }
    char *rows = BPPHistoryList(db);
    assert(rows && !strncmp(rows, "[2,1,", 5) && strlen(rows) == 203 && !strcmp(rows + 200, ",0]"));
    sqlite3_free(rows);
    assert(!BPPHistoryDetail(db, "001"));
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

int main(void) {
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
