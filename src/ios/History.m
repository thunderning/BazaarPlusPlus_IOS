#import "History.h"
#import "GameFrameCoordinator.h"
#import "GameEncounters.h"
#import "HistoryState.h"
#import "HistoryStore.h"

// Only immutable values cross this serial boundary. Unity objects stay on the frame thread.
static dispatch_queue_t HistoryQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("bpp.history", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static sqlite3 *Database(void) {
    static sqlite3 *db;
    if (!db) {
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *support = [files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                              appropriateForURL:nil create:YES error:nil];
        NSURL *folder = [support URLByAppendingPathComponent:@"BazaarPlusPlus" isDirectory:YES];
        if (!folder || ![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil])
            return NULL;
        [folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        db = BPPHistoryOpen([folder URLByAppendingPathComponent:@"history.sqlite"].fileSystemRepresentation);
    }
    return db;
}

static NSString *JSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static BOOL writeFailed; // history queue only

static void Checkpoint(NSDictionary *summary, NSDictionary *latest, NSArray *battles) {
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        NSString *head = JSON(summary);
        NSString *body = JSON(@{@"latest": latest ?: @{}, @"battles": battles});
        writeFailed = !db || !head || !body ||
            !BPPHistorySave(db, [summary[@"id"] UTF8String], [summary[@"time"] longLongValue],
                            [summary[@"finished"] boolValue], head.UTF8String, body.UTF8String);
    });
}

void BPPHistoryRequest(NSDictionary *request, void (^reply)(id, NSString *)) {
    NSString *action = request[@"action"];
    NSString *key = request[@"id"];
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        char *json = NULL;
        id result = nil;
        if (db && [action isEqual:@"list"]) {
            json = BPPHistoryList(db);
        } else if (db && [action isEqual:@"detail"] && [key isKindOfClass:NSString.class] &&
                   key.length == 36 && [[NSUUID alloc] initWithUUIDString:key]) {
            json = BPPHistoryDetail(db, key.UTF8String);
        } else if (db && [action isEqual:@"clear"] && BPPHistoryClear(db)) {
            writeFailed = NO;
            result = @YES;
        }
        if (json) {
            NSData *data = [NSData dataWithBytes:json length:strlen(json)];
            sqlite3_free(json);
            result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([action isEqual:@"list"] && [result isKindOfClass:NSArray.class])
                result = @{@"runs": result, @"writeFailed": @(writeFailed)};
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            reply(result, result ? nil : @"本机历史记录读写失败");
        });
    });
}

static NSNumber *Counter(Object *run, const char *name) {
    NSNumber *value = UnityBoxedUInt(Get(run, name));
    return value && value.unsignedLongLongValue <= INT_MAX ? value : nil;
}

// A live managed Run is our only identity evidence. Never adopt a row by hero, date or score.
void BPPHistoryTick(GameFrameSnapshot *frame) {
    static GCHandle handle;
    static BPPHistoryState state;
    static NSDictionary *summary, *latest;
    static NSMutableArray<NSDictionary *> *battles;
    static NSTimeInterval nextRead;
    if (!frame.isLowFreq && !frame.endOfRun && (!frame.combat || state.pending)) return;
    if (frame.isReplay || !frame.appState) return;
    BOOL end = frame.endOfRun;
    BOOL lobby = !frame.changing && frame.settingsAnchorAvailable && !frame.settingsInRun &&
                 !frame.clockInRun && !frame.role && !end;
    if (lobby) {
        if (handle) unity.gchandle_free(handle);
        handle = 0;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
        summary = latest = nil;
        battles = nil;
        return;
    }
    if (frame.changing || !frame.inGameScene) {
        if (!frame.inGameScene) BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        return;
    }
    BOOL pvp = frame.combat && UnityIsKind(frame.appState, FindClassIn2("TheBazaar", "", "PVPCombatState"));
    BOOL play = frame.role && !frame.combat;
    if (!end && !pvp && !play) return;
    if (end && !state.active) return;
    if (pvp && state.pending && !end) return;
    if (play && !state.pending && frame.now < nextRead) return;

    Object *run = frame.run;
    BOOL same = handle && unity.gchandle_get_target(handle) == run;
    NSNumber *day = Counter(run, "get_Day");
    NSString *hero = UnityEnumName(Get(frame.player, "get_Hero"));
    if (!run || !frame.player || !hero.length || !day.intValue) return;
    NSNumber *wins = Counter(run, "get_Victories");
    NSNumber *losses = Counter(run, "get_Losses");
    if (state.active && end && ((wins && wins.intValue < [summary[@"wins"] intValue]) ||
                                (losses && losses.intValue < [summary[@"losses"] intValue]))) return;
    if (state.active && (!same || ![summary[@"hero"] isEqual:hero] ||
        day.intValue < [summary[@"day"] intValue])) {
        unity.gchandle_free(handle);
        handle = 0;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
        if (end) return;
    }
    if (!handle && !(handle = unity.gchandle_new(run, false))) return;
    BPPHistoryPhase phase = end ? BPPHistoryEnd : pvp ? BPPHistoryPvp : BPPHistoryPlay;
    unsigned actions = BPPHistoryObserve(&state, phase, wins ? wins.intValue : -1,
                                        losses ? losses.intValue : -1);
    if (end && !(actions & BPPHistoryFinish)) return;
    nextRead = frame.now + 1;
    NSNumber *now = @((int64_t)(NSDate.date.timeIntervalSince1970 * 1000));
    if (actions & BPPHistoryStart) {
        summary = @{@"id": NSUUID.UUID.UUIDString, @"hero": hero};
        latest = nil;
        battles = [NSMutableArray array];
    }
    BOOL changed = actions != 0;
    if (!end) {
        NSDictionary *cards = ReadHistoryLoadout(frame.player);
        // A transient failure in one container must not erase a complete fallback snapshot.
        if (cards.count && cards.count >= [latest[@"cards"] count] && ![cards isEqual:latest[@"cards"]]) {
            latest = @{@"cards": cards, @"time": now};
            changed = YES;
        }
        if (actions & BPPHistoryBattle) {
            [battles addObject:@{@"day": day, @"time": now, @"cards": cards, @"result": @"unknown"}];
        }
    }
    if ((actions & (BPPHistoryWon | BPPHistoryLost)) && battles.count) {
        NSMutableDictionary *row = [battles.lastObject mutableCopy];
        row[@"result"] = (actions & BPPHistoryWon) ? @"win" : @"loss";
        battles[battles.count - 1] = [row copy];
    }
    NSMutableDictionary *next = [summary mutableCopy];
    next[@"day"] = day;
    if (wins && losses) {
        next[@"wins"] = wins;
        next[@"losses"] = losses;
    }
    next[@"finished"] = @(end);
    next[@"count"] = @(battles.count);
    if (changed || ![summary isEqual:next]) {
        next[@"time"] = now;
        summary = [next copy];
        Checkpoint(summary, latest, [battles copy]);
    }
    if (end) {
        unity.gchandle_free(handle);
        handle = 0;
        summary = latest = nil;
        battles = nil;
    }
}
