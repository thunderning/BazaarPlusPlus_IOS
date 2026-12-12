#import <UIKit/UIKit.h>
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
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static BOOL writeFailed; // history queue only

static void Checkpoint(NSDictionary *summary, NSDictionary *latest, NSArray *battles) {
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        NSString *head = JSON(summary);
        NSString *body = JSON(@{@"schema": @2, @"latest": latest ?: @{}, @"battles": battles});
        writeFailed = !db || !head || !body ||
            !BPPHistorySave(db, [summary[@"id"] UTF8String], [summary[@"time"] longLongValue],
                            [summary[@"finished"] boolValue], head.UTF8String, body.UTF8String);
    });
}

static id DecodeHistory(char *json) {
    if (!json) return nil;
    NSData *data = [NSData dataWithBytes:json length:strlen(json)];
    sqlite3_free(json);
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

void BPPHistoryRequest(NSDictionary *request, void (^reply)(id, NSString *)) {
    NSString *action = request[@"action"];
    NSString *key = request[@"id"];
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        id result = nil;
        NSNumber *start = request[@"offset"], *size = request[@"limit"];
        BOOL valid = [start isKindOfClass:NSNumber.class] && [size isKindOfClass:NSNumber.class] &&
            start.integerValue >= 0 && start.integerValue <= INT_MAX &&
            size.integerValue > 0 && size.integerValue <= 100;
        NSString *hero = request[@"hero"];
        if (db && valid && [action isEqual:@"list"] && [hero isKindOfClass:NSString.class] &&
            (![request[@"refresh"] isEqual:@YES] || BPPHistoryStartArchive(db))) {
            int64_t total = 0;
            NSArray *rows = DecodeHistory(BPPHistoryPage(db, hero.UTF8String, start.intValue, size.intValue, &total));
            NSArray *heroes = DecodeHistory(BPPHistoryHeroes(db));
            if (rows && heroes) result = @{@"runs": rows, @"heroes": heroes, @"total": @(total),
                                           @"writeFailed": @(writeFailed)};
        } else if (db && valid && [action isEqual:@"detail"] && [key isKindOfClass:NSString.class] &&
                   key.length == 36 && [[NSUUID alloc] initWithUUIDString:key]) {
            // v1 and v2 both append battles in capture order within one JSON document.
            NSDictionary *detail = DecodeHistory(BPPHistoryDetail(db, key.UTF8String));
            if ([detail isKindOfClass:NSDictionary.class]) {
                NSArray *all = detail[@"battles"] ?: @[];
                if ([all isKindOfClass:NSArray.class]) {
                    NSMutableArray *page = [NSMutableArray array];
                    for (NSInteger i = (NSInteger)all.count - 1 - start.integerValue;
                         i >= 0 && page.count < size.unsignedIntegerValue; --i) [page addObject:all[i]];
                    result = @{@"total": @(all.count), @"battles": page,
                               @"latest": all.count ? @{} : detail[@"latest"] ?: @{}};
                }
            }
        } else if (db && [action isEqual:@"clear"] && BPPHistoryClear(db)) {
            writeFailed = NO;
            result = @YES;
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

static NSDictionary *OpponentSnapshot(GameFrameSnapshot *frame) {
    Object *player = Get(frame.run, "get_Opponent");
    NSString *side = UnityEnumName(Get(player, "get_CombatantId"));
    if (!BPPHistoryOpponent(player && player != frame.player, side.UTF8String)) return nil;
    NSMutableDictionary *row = [NSMutableDictionary dictionary];
    NSString *hero = UnityEnumName(Get(player, "get_Hero"));
    row[@"hero"] = hero;
    row[@"attributes"] = ReadHistoryPlayerAttributes(player);
    NSDictionary *cards = ReadHistoryLoadout(player);
    if (cards.count) row[@"cards"] = cards;
    Object *sim = UnityStaticProperty(frame.dataClass, "SimPvpOpponent");
    if (UnityIsKind(sim, FindClass("BazaarGameShared.Infra.Messages.GameSimEvents", "SimPvpOpponent")) &&
        BPPHistoryMetadata(hero.UTF8String, UnityEnumName(Get(sim, "get_Hero")).UTF8String)) {
        NSString *name = UnityManagedString(Get(sim, "get_Name"));
        if (name.length) row[@"name"] = name;
        row[@"rank"] = UnityEnumName(Get(sim, "get_Rank"));
        row[@"rating"] = UnityBoxedInt(Get(sim, "get_Rating"));
        row[@"division"] = UnityBoxedInt(Get(sim, "get_Division"));
        row[@"level"] = Counter(sim, "get_Level");
        row[@"prestige"] = Counter(sim, "get_Prestige");
        row[@"wins"] = Counter(sim, "get_Victories");
    }
    return row.count ? [row copy] : nil;
}

static NSDictionary *RankSnapshot(void) {
    Object *cache = UnityStaticFieldObject(FindClass("TheBazaar", "ClientCache"), "Rank");
    if (!UnityUnboxBool(Get(cache, "get_HasData")) || UnityUnboxBool(Get(cache, "get_IsDirty"))) return nil;
    Object *rank = Get(cache, "get_Value");
    if (!UnityIsKind(rank, FindClass("BazaarGameShared.TempoNet.Models", "PlayerRankResponse"))) return nil;
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    snapshot[@"rank"] = UnityEnumName(Get(rank, "get_Rank"));
    snapshot[@"rating"] = UnityBoxedInt(Get(rank, "get_Rating"));
    snapshot[@"points"] = UnityBoxedInt(Get(rank, "get_RankPoints"));
    snapshot[@"division"] = UnityBoxedInt(Get(rank, "get_Division"));
    snapshot[@"season"] = UnityBoxedInt(Get(rank, "get_SeasonID"));
    return snapshot.count ? [snapshot copy] : nil;
}

// Only a changed rating in the same season is evidence of a refresh. Never turn
// an unchanged (possibly stale) cache into a zero delta.
static NSDictionary *WithRefreshedRank(NSDictionary *summary) {
    NSDictionary *before = summary[@"firstRank"];
    if (![summary[@"mode"] isEqual:@"Ranked"] || !before[@"rating"] || !before[@"season"]) return nil;
    NSDictionary *after = RankSnapshot();
    if (![before[@"season"] isEqual:after[@"season"]] || !after[@"rating"] ||
        [before[@"rating"] isEqual:after[@"rating"]]) return nil;
    NSMutableDictionary *result = [summary mutableCopy];
    result[@"endRank"] = after;
    result[@"ratingDelta"] = @([after[@"rating"] longLongValue] - [before[@"rating"] longLongValue]);
    return [result copy];
}

static void RefreshRank(NSDictionary *summary, NSDictionary *updated) {
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        NSString *old = JSON(summary), *next = JSON(updated);
        if (!db || !old || !next || !BPPHistoryRefreshRank(db, [summary[@"id"] UTF8String],
                                                            old.UTF8String, next.UTF8String))
            writeFailed = YES;
    });
}

static NSDictionary *BattleFrame(GameFrameSnapshot *frame, NSNumber *time, NSDictionary *cards) {
    NSMutableDictionary *sample = [@{@"time": time, @"cards": cards} mutableCopy];
    sample[@"attributes"] = ReadHistoryPlayerAttributes(frame.player);
    sample[@"opponent"] = OpponentSnapshot(frame);
    return [sample copy];
}

// A handle proves continuity only for the lifetime of this managed Run.
// No lookup by hero, score, board, account or most recent unfinished row.
void BPPHistoryTick(GameFrameSnapshot *frame) {
    static GCHandle handle;
    static BPPHistoryState state;
    static NSDictionary *summary, *latest;
    static NSMutableArray<NSDictionary *> *battles;
    static NSTimeInterval nextRead, rankDeadline, lastFrame;
    if (state.active && lastFrame && frame.now - lastFrame > 3)
        BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
    lastFrame = frame.now;
    if (!frame.isLowFreq && !frame.endOfRun && (!frame.combat || state.pending)) return;
    BOOL victory = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunVictoryState"));
    BOOL defeat = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunDefeatState"));
    BOOL end = victory || defeat;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        if (state.active) BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        return;
    }
    if (frame.isReplay || !frame.appState) return;
    Object *run = frame.run;
    BOOL same = run && handle && unity.gchandle_get_target(handle) == run;
    BOOL lobby = !frame.changing && frame.settingsAnchorAvailable && !frame.settingsInRun &&
                 !frame.clockInRun && !frame.role && !end;
    if (summary && [summary[@"finished"] boolValue]) {
        if (same && end && !frame.changing && frame.now <= rankDeadline) {
            if (frame.isLowFreq && !summary[@"endRank"]) {
                NSDictionary *updated = WithRefreshedRank(summary);
                if (updated) {
                    RefreshRank(summary, updated);
                    summary = updated;
                }
            }
            return;
        }
        if (same && !lobby) return;
        if (handle) unity.gchandle_free(handle);
        handle = 0;
        summary = nil;
    }
    if (lobby) {
        if (handle) unity.gchandle_free(handle);
        handle = 0;
        summary = latest = nil;
        battles = nil;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
        return;
    }
    if (frame.changing) return;
    if (!frame.inGameScene || UnityUnboxBool(UnityStaticGetter(FindClass("TheBazaar", "AppState"),
                                                               "get_IsSyncingRun"))) {
        if (state.active) BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        return;
    }
    BOOL pvp = !end && frame.combat &&
        UnityIsKind(frame.appState, FindClassIn2("TheBazaar", "", "PVPCombatState"));
    BOOL play = frame.role && !frame.combat;
    if (!end && !pvp && !play) return;
    if (end && (!state.active || !same)) return;
    if (!end && same && frame.now < nextRead && (pvp == state.pending)) return;

    NSNumber *day = Counter(run, "get_Day");
    NSString *hero = UnityEnumName(Get(frame.player, "get_Hero"));
    if (!run || !frame.player || !hero.length || !day.intValue) return;
    NSNumber *wins = Counter(run, "get_Victories"), *losses = Counter(run, "get_Losses");
    NSNumber *hour = Counter(run, "get_Hour");
    BPPHistoryProgress previous = {[summary[@"hero"] UTF8String], [summary[@"day"] intValue],
        [summary[@"wins"] intValue], [summary[@"losses"] intValue]};
    BPPHistoryProgress current = {hero.UTF8String, day.intValue, wins ? wins.intValue : -1,
        losses ? losses.intValue : -1};
    if (state.active && !BPPHistoryContinues(same, previous, current)) {
        if (end) return;
        unity.gchandle_free(handle);
        handle = 0;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
    }
    if (!handle && !(handle = unity.gchandle_new(run, false))) return;
    if (state.pending && day.intValue - [battles.lastObject[@"day"] intValue] > (pvp ? 0 : 1))
        state.pending = false; // missed an entire boundary, leave that result unknown
    BPPHistoryPhase phase = end ? BPPHistoryEnd : pvp ? BPPHistoryPvp : BPPHistoryPlay;
    unsigned actions = BPPHistoryObserve(&state, phase, current.wins, current.losses);
    if (end && !(actions & BPPHistoryFinish)) return;
    nextRead = frame.now + 1;
    NSNumber *now = @((int64_t)(NSDate.date.timeIntervalSince1970 * 1000));
    if (actions & BPPHistoryStart) {
        summary = @{@"id": NSUUID.UUID.UUIDString, @"hero": hero, @"firstSeen": now};
        latest = nil;
        battles = [NSMutableArray array];
    }
    BOOL changed = actions != 0;
    if (!end && (!pvp || (actions & BPPHistoryBattle))) {
        NSDictionary *cards = ReadHistoryLoadout(frame.player);
        NSDictionary *attributes = ReadHistoryPlayerAttributes(frame.player);
        if (cards.count && cards.count >= [latest[@"cards"] count] &&
            (![cards isEqual:latest[@"cards"]] || (attributes && ![attributes isEqual:latest[@"attributes"]]))) {
            NSMutableDictionary *sample = [@{@"cards": cards, @"time": now} mutableCopy];
            sample[@"attributes"] = attributes;
            latest = [sample copy];
            changed = YES;
        }
        if (actions & BPPHistoryBattle) {
            NSMutableDictionary *row = [BattleFrame(frame, now, cards) mutableCopy];
            row[@"id"] = NSUUID.UUID.UUIDString;
            row[@"day"] = day;
            row[@"hour"] = hour;
            row[@"playerRank"] = RankSnapshot();
            row[@"result"] = @"unknown";
            row[@"wins"] = wins;
            row[@"losses"] = losses;
            [battles addObject:[row copy]];
        }
    } else if (pvp && !state.interrupted && !battles.lastObject[@"duringCombat"] &&
               [now longLongValue] - [battles.lastObject[@"time"] longLongValue] >= 1000) {
        // Keep the opening intact. The second sample can include temporary values
        // and an opponent that had not yet loaded on the first frame.
        NSMutableDictionary *row = [battles.lastObject mutableCopy];
        row[@"duringCombat"] = BattleFrame(frame, now, ReadHistoryLoadout(frame.player));
        battles[battles.count - 1] = [row copy];
        changed = YES;
    }
    if ((actions & (BPPHistoryWon | BPPHistoryLost)) && battles.count) {
        NSMutableDictionary *row = [battles.lastObject mutableCopy];
        row[@"result"] = (actions & BPPHistoryWon) ? @"win" : @"loss";
        row[@"resultTime"] = now;
        battles[battles.count - 1] = [row copy];
    }
    NSMutableDictionary *next = [summary mutableCopy];
    next[@"day"] = day;
    next[@"hour"] = hour;
    if (wins) next[@"wins"] = wins;
    if (losses) next[@"losses"] = losses;
    if (!next[@"mode"]) next[@"mode"] = UnityEnumName(Get(run, "get_PlayMode"));
    if (!next[@"gameModeId"]) next[@"gameModeId"] = ReadHistoryGameModeID(run);
    if (!end && !next[@"firstRank"]) next[@"firstRank"] = RankSnapshot();
    next[@"finished"] = @(end);
    if (end) next[@"outcome"] = victory ? @"victory" : @"defeat";
    next[@"count"] = @(battles.count);
    if (changed || ![summary isEqual:next]) {
        next[@"time"] = now;
        int64_t elapsed = now.longLongValue - [next[@"firstSeen"] longLongValue];
        if (elapsed >= 0) next[@"observedDurationMs"] = @(elapsed);
        else [next removeObjectForKey:@"observedDurationMs"];
        summary = [next copy];
        if (end) summary = WithRefreshedRank(summary) ?: summary;
        Checkpoint(summary, latest, [battles copy]);
    }
    if (end) {
        rankDeadline = frame.now + 15;
        latest = nil;
        battles = nil;
    }
}
