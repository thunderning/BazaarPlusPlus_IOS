#import <UIKit/UIKit.h>
#import "History.h"
#import "HistoryValues.h"
#import "GameFrameCoordinator.h"
#import "GameEncounters.h"
#import "HistoryState.h"
#import "HistoryStore.h"
#import "HistoryArchive.h"
#import "HistoryServices.h"
#import "HistoryProbe.h"
#import "ReplayTrace.h"
#import "ReplayCapture.h"
#import "CombatStatus.h"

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

// Each capture owns one writer. Its generation advances on the history queue
// only after a successful commit, so a failed save can retry a full snapshot.
@interface BPPCheckpointWriter : NSObject
@property(nonatomic) BPPHistoryLink link;
@end
@implementation BPPCheckpointWriter
@end

static void Checkpoint(BPPCheckpointWriter *writer, NSDictionary *summary, NSDictionary *latest, NSArray *battles) {
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        NSString *head = JSON(summary);
        NSString *body = JSON(@{@"schema": @2, @"latest": latest ?: @{}, @"battles": battles});
        const char *identifier = [summary[@"id"] UTF8String];
        int64_t time = [summary[@"time"] longLongValue];
        BOOL done = [summary[@"finished"] boolValue];
        BPPHistoryLink link = writer.link;
        writeFailed = !db || !head || !body || !(link.run ?
            BPPHistorySaveLinked(db,link,identifier,time,done,head.UTF8String,body.UTF8String) :
            BPPHistorySave(db,identifier,time,done,head.UTF8String,body.UTF8String));
        if (!writeFailed && link.run) {
            link.generation++;
            writer.link = link;
        }
    });
}

// Opt-in, process-local only. The diagnostic ring contains no game identifiers.
// Hold at most one decoded sim, solely to prove object replacement during PvP.
static NSTimeInterval traceUntil, baselineAt;
static GCHandle traceBoard, traceSim;
static NSString *traceBattle, *baselineFailure;
static BOOL newSim, traceWon, sawReplay;
static unsigned traceFrames;
static NSData *projection;
static NSMutableArray<NSString *> *traceLog;

static void TraceNote(NSString *line) {
    if (traceLog.count >= 12) [traceLog removeObjectAtIndex:0];
    [traceLog addObject:line];
}

static void ResetTrace(NSString *reason) {
    if (traceBattle && reason) TraceNote(reason);
    if (traceBoard) unity.gchandle_free(traceBoard);
    if (traceSim) unity.gchandle_free(traceSim);
    traceBoard = traceSim = 0;
    traceBattle = nil;
    projection = nil;
    newSim = sawReplay = NO;
    baselineAt = 0;
    baselineFailure = nil;
    traceFrames = 0;
}

static BOOL TraceBuild(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return [info[@"CFBundleVersion"] isEqual:@"13334"] &&
           [info[@"CFBundleShortVersionString"] isEqual:@"1.0.10"];
}

NSDictionary *BPPHistoryTraceControl(NSString *action) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ([action isEqual:@"traceStart"] && TraceBuild() && now>=traceUntil) {
        ResetTrace(nil);
        traceLog = [NSMutableArray array];
        traceUntil = now + 21600;
    } else if ([action isEqual:@"traceStop"] || now>=traceUntil) {
        ResetTrace(@"停止");
        traceUntil = 0;
    }
    return @{@"active":@(traceUntil>now), @"supported":@(TraceBuild()), @"log":[traceLog copy] ?: @[]};
}

static void TraceBaseline(GameFrameSnapshot *frame) {
    ResetTrace(@"窗口关闭");
    Object *board = BPPCombatBoard(frame.now);
    BOOL known;
    Object *sim = BPPBoardSim(board,&known);
    if (!known || !(traceBoard=unity.gchandle_new(board,false))) {
        baselineFailure = board ? @"战前字段不可用" : @"战前棋盘不可用";
        return;
    }
    if (sim && !(traceSim=unity.gchandle_new(sim,false))) {
        ResetTrace(nil);
        return;
    }
    baselineAt = frame.now;
}

static void ObserveTrace(GameFrameSnapshot *frame, BOOL playing) {
    if (!traceUntil) return;
    if (frame.changing || !frame.isLowFreq) return;
    if (!traceBattle) {
        if (traceBoard && (frame.isReplay || frame.endOfRun || frame.now-baselineAt>15 ||
            (frame.combat && !UnityIsKind(frame.appState,FindClassIn2("TheBazaar","","PVPCombatState")))))
            ResetTrace(nil);
        return;
    }
    if (frame.isReplay && playing) {
        if (!sawReplay) TraceNote(@"原生重播 · 跳过");
        sawReplay = YES;
        if (!projection) ResetTrace(@"错过采录");
        return;
    }
    BOOL pvp = UnityIsKind(frame.appState,FindClassIn2("TheBazaar","","PVPCombatState"));
    if (projection) {
        if (frame.combat && !frame.isReplay) ResetTrace(@"另一场战斗");
        return;
    }
    if (!pvp && !frame.isReplay) {
        ResetTrace(@"未见战后界面");
        return;
    }
    Object *board = BPPCombatBoard(frame.now);
    BOOL known;
    Object *sim = BPPBoardSim(board,&known);
    if (!known || board!=unity.gchandle_get_target(traceBoard)) {
        ResetTrace(@"棋盘变化");
        return;
    }
    Object *old = traceSim ? unity.gchandle_get_target(traceSim) : NULL;
    if (pvp && !frame.isReplay && !newSim && sim && sim!=old) {
        if (traceSim) unity.gchandle_free(traceSim);
        traceSim = unity.gchandle_new(sim,false);
        if (!traceSim) { ResetTrace(@"对象不可用"); return; }
        newSim = YES;
        TraceNote(@"PvP · 新序列");
        return;
    }
    if (newSim && sim!=old) { ResetTrace(@"序列变化"); return; }
    if (!frame.isReplay) return;
    if (!newSim) { ResetTrace(@"未见 PvP 新序列"); return; }
    Object *flag = Get(frame.appState,"get_IsReplaying");
    if (!UnityIsClass(flag,"Boolean") || UnityUnboxBool(flag)) {
        ResetTrace(@"播放状态未知");
        return;
    }
    NSString *reason = nil;
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    projection = BPPProjectSim(sim,frame.appState,&traceFrames,&traceWon,&reason);
    if (!projection) {
        ResetTrace([NSString stringWithFormat:@"拒绝 · %@ · %u 帧",reason,traceFrames]);
        return;
    }
    TraceNote(reason);
    TraceNote([NSString stringWithFormat:@"战后 · %u 帧 %lu 条 %.1f ms",traceFrames,
        (unsigned long)(projection.length/sizeof(BPPTraceEvent)),(NSProcessInfo.processInfo.systemUptime-start)*1000]);
    unity.gchandle_free(traceSim);
    unity.gchandle_free(traceBoard);
    traceBoard = traceSim = 0;
}

static void SaveTrace(NSString *run, NSDictionary *row, BOOL won) {
    if (!traceBattle) return;
    if (!projection || traceWon!=won || ![traceBattle isEqual:row[@"id"]]) {
        ResetTrace(@"缺序列或战果不符");
        return;
    }
    NSData *data = projection;
    unsigned count = traceFrames;
    NSMutableArray *session = traceLog;
    ResetTrace(nil);
    // Ordered after the matching history checkpoint. Failure cannot invalidate history.
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        BOOL saved = !writeFailed && BPPTraceSave(db,run,row[@"id"],[row[@"time"] longLongValue],count,won,data);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (traceLog==session) TraceNote(saved ? @"已保存" : @"写入或校验失败");
        });
    });
}

static const char *replayBlock = "transition";
static NSString *currentRunID; // main thread only, never supplied by WebKit

// No retained Unity references or game callbacks. Invalidate outstanding reads
// across scene changes, even if the user returns to the menu before completion.
static NSTimeInterval menuTick;
static NSUInteger menuEpoch;
static void ObserveMenu(GameFrameSnapshot *frame) {
    BOOL safe = [frame.activeScene isEqual:@"MainMenuScene"] && !frame.changing &&
        !frame.clockInRun && !frame.settingsInRun && !frame.combat && !frame.isReplay &&
        !frame.endOfRun && !frame.role;
    if (menuTick && (!safe || frame.now-menuTick>0.5)) menuEpoch++;
    menuTick = safe ? frame.now : 0;
}

static BOOL CanInspect(void) {
    if (!TraceBuild() || !menuTick || NSProcessInfo.processInfo.systemUptime-menuTick>0.5 ||
        UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return NO;
    ClassInfo *data = FindClass("TheBazaar","Data"), *app = FindClass("TheBazaar","AppState");
    if (!data || !app || !unity.class_is_inited(data) || !unity.class_is_inited(app)) return NO;
    Object *active = UnityStaticGetter(data,"get_HasActiveRun");
    Object *syncing = UnityStaticGetter(app,"get_IsSyncingRun");
    return UnityIsClass(active,"Boolean") && !UnityUnboxBool(active) &&
           UnityIsClass(syncing,"Boolean") && !UnityUnboxBool(syncing);
}

void BPPHistoryRequest(NSDictionary *request, void (^reply)(id, NSString *)) {
    NSUInteger epoch = menuEpoch;
    BOOL inspect = [request[@"action"] isEqual:@"traceInspect"];
    if ([request[@"action"] isEqual:@"traceGate"]) {
        reply(CanInspect() ? @(epoch+1) : @0, nil);
        return;
    }
    if (inspect && !CanInspect()) {
        reply(nil,@"仅限无活动局的大厅");
        return;
    }
    BOOL inspectTrace = [request[@"action"] isEqual:@"traceRecent"] && TraceBuild();
    NSString *current = currentRunID;
    NSString *blocked = [NSString stringWithUTF8String:replayBlock];
    dispatch_async(HistoryQueue(), ^{
        static BPPHistoryArchive *archive;
        sqlite3 *db = Database();
        id result = nil;
        if ([@[@"services", @"uploadChoice", @"ghosts"] containsObject:request[@"action"]]) {
            static BPPHistoryServices *services;
            const char *file = db ? sqlite3_db_filename(db, "main") : NULL;
            if (!services && file) {
                NSString *path = [[NSString stringWithUTF8String:file] stringByAppendingString:@".services"];
                // No supported plugin grant at V6. Do not read website sessions or activate Keychain.
                services = [[BPPHistoryServices alloc] initWithVault:nil path:path];
            }
            result = [services panel:request];
        } else if (db && inspect) {
            result = BPPTraceInspect(db,request[@"run"],request[@"battle"]);
        } else if (db && inspectTrace) {
            result = BPPTraceRecent(db);
        } else if (db && [request[@"action"] isEqual:@"clear"]) {
            if (BPPHistoryClear(db)) {
                archive = nil;
                writeFailed = NO;
                result = @YES;
            }
        } else if (db) {
            if (!archive) archive = [BPPHistoryArchive new];
            NSMutableDictionary *page = [[archive page:request database:db currentRun:current] mutableCopy];
            if ([request[@"action"] isEqual:@"list"]) page[@"writeFailed"] = @(writeFailed);
            if ([request[@"action"] isEqual:@"detail"] || [request[@"action"] isEqual:@"favorites"])
                page[@"replayBlock"] = blocked;
            result = page;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (inspect && (epoch!=menuEpoch || !CanInspect())) {
                reply(nil,@"大厅状态已变化");
                return;
            }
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
        NSDictionary *rank = BPPHistoryOpponentRank(Get(sim,"get_Rank"),Get(sim,"get_Division"),Get(sim,"get_Rating"));
        if (rank) [row addEntriesFromDictionary:rank];
        row[@"level"] = Counter(sim, "get_Level");
        row[@"prestige"] = Counter(sim, "get_Prestige");
        row[@"wins"] = Counter(sim, "get_Victories");
    }
    return row.count ? [row copy] : nil;
}

static NSDictionary *RankSnapshot(void) {
    Object *cache = UnityStaticFieldObject(FindClass("TheBazaar", "ClientCache"), "Rank");
    if (!UnityUnboxBool(Get(cache, "get_HasData")) || UnityUnboxBool(Get(cache, "get_IsDirty"))) return nil;
    return BPPHistoryRank(Get(cache, "get_Value"));
}

// Only a changed rating in the same season is evidence of a refresh. Never turn
// an unchanged (possibly stale) cache into a zero delta.
static NSDictionary *WithRefreshedRank(NSDictionary *summary) {
    NSDictionary *before = summary[@"firstRank"];
    if (![summary[@"mode"] isEqual:@"Ranked"] || ![before isKindOfClass:NSDictionary.class] ||
        ![before[@"source"] isEqual:@"rankResponse"] ||
        !before[@"rating"] || !before[@"season"]) return nil;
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

static BPPProbeCode CachedCandidate(NSData *key, ClassInfo *app, BOOL *empty);
static BPPProbeCode ProfileCandidate(NSData *key);
static NSData *identityKey; // main thread only

static BPPHistoryIdentity IdentitySample(BOOL *empty) {
    return (BPPHistoryIdentity){
        CachedCandidate(identityKey,FindClass("TheBazaar","AppState"),empty),
        ProfileCandidate(identityKey)
    };
}

static void PrepareIdentityKey(void) {
    static BOOL loading;
    if (loading || identityKey) return;
    loading = YES;
    dispatch_async(HistoryQueue(), ^{
        sqlite3 *db = Database();
        const char *file = db ? sqlite3_db_filename(db, "main") : NULL;
        NSString *path = file ? [[NSString stringWithUTF8String:file] stringByAppendingString:@".key"] : nil;
        NSURL *folder = path ? [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent] : nil;
        if (![folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]) path = nil;
        NSData *key = path ? BPPHistoryLocalKey(path) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            identityKey = key;
            loading = NO;
        });
    });
}

// A handle proves continuity only for the lifetime of this managed Run.
// No lookup by hero, score, board, account or most recent unfinished row.
static BOOL objectChanged;
static GCHandle historyHandle;
static NSString *settledSegment; // Only while the same managed Run is retained for rank refresh.
static void RecordHistory(GameFrameSnapshot *frame) {
    // ReplayState also owns the reward screen. Keep the entire state excluded
    // from capture, but report playback only on a positive game read.
    static BOOL playing;
    if (!frame.isReplay || frame.changing) playing = NO;
    else if (frame.isLowFreq) playing = UnityUnboxBool(Get(frame.appState, "get_IsReplaying"));
    replayBlock = BPPHistoryReplayBlock(frame.changing || !frame.activeScene.length || frame.endOfRun,
        frame.isReplay, playing, frame.inGameScene && (frame.combat || frame.clockInRun || frame.role ||
                                               (frame.settingsAnchorAvailable && frame.settingsInRun)));
    static BPPHistoryState state;
    static BPPHistoryEvidence evidence;
    static BPPHistoryIdentity owner;
    static BPPCheckpointWriter *writer;
    static NSDictionary *summary, *latest;
    static NSMutableArray<NSDictionary *> *battles;
    static NSTimeInterval nextRead, rankDeadline, lastFrame;
    if (lastFrame && frame.now - lastFrame > 3) {
        ResetTrace(@"采样中断");
        if (state.active) BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        evidence = (BPPHistoryEvidence){0};
    }
    lastFrame = frame.now;
    if (traceUntil && frame.isLowFreq) {
        if (frame.now>=traceUntil) BPPHistoryTraceControl(@"traceStop");
        else if (!historyHandle || !frame.run || unity.gchandle_get_target(historyHandle)!=frame.run ||
            !frame.inGameScene || state.interrupted) ResetTrace(@"对局中断");
        else ObserveTrace(frame,playing);
    }
    if (!frame.isLowFreq && !frame.endOfRun && (!frame.combat || state.pending)) return;
    BOOL victory = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunVictoryState"));
    BOOL defeat = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunDefeatState"));
    BOOL end = victory || defeat;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        evidence = (BPPHistoryEvidence){0};
        if (state.active) BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        return;
    }
    if (frame.isReplay) return;
    Object *run = frame.run;
    BOOL same = run && historyHandle && unity.gchandle_get_target(historyHandle) == run;
    BOOL lobby = !frame.changing && frame.settingsAnchorAvailable && !frame.settingsInRun &&
                 !frame.clockInRun && !frame.role && !frame.combat && !frame.endOfRun && !end;
    BOOL transition = frame.changing || (!frame.appState && !lobby);
    BOOL empty = NO;
    BPPHistoryIdentity sample = {0};
    BOOL boundary = end || lobby || transition;
    // High-frequency combat frames need no cache inspection until a PvP
    // window actually opens. Repeated settlement frames only refresh rank.
    BOOL readBoundary = boundary && (frame.isLowFreq || (end && state.active));
    if (identityKey && readBoundary) sample = IdentitySample(&empty);
    if (readBoundary)
        BPPHistoryEdge(&evidence, end ? BPPBoundaryEnd : lobby ? BPPBoundaryLobby : BPPBoundaryTransition,
                       sample, empty, frame.now, 0);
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
        if (historyHandle) unity.gchandle_free(historyHandle);
        historyHandle = 0;
        settledSegment = nil;
        summary = nil;
    }
    if (lobby) {
        ResetTrace(@"返回大厅");
        if (historyHandle) unity.gchandle_free(historyHandle);
        historyHandle = 0;
        summary = latest = nil;
        battles = nil;
        currentRunID = nil;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
        return;
    }
    if (transition) return;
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

    if (!boundary && identityKey) {
        sample = IdentitySample(&empty);
        if (!sample.run || !sample.account) evidence = (BPPHistoryEvidence){0};
    }
    NSNumber *day = Counter(run, "get_Day");
    NSString *hero = UnityEnumName(Get(frame.player, "get_Hero"));
    if (!run || !frame.player || !hero.length || !day.intValue) return;
    NSNumber *wins = Counter(run, "get_Victories"), *losses = Counter(run, "get_Losses");
    NSNumber *hour = Counter(run, "get_Hour");
    BPPHistoryProgress previous = {[summary[@"hero"] UTF8String], [summary[@"day"] intValue],
        [summary[@"wins"] intValue], [summary[@"losses"] intValue]};
    BPPHistoryProgress current = {hero.UTF8String, day.intValue, wins ? wins.intValue : -1,
        losses ? losses.intValue : -1};
    BOOL conflict = (owner.account && sample.account && sample.account != owner.account) ||
                    (owner.run && sample.run && sample.run != owner.run);
    // A cache can lead the managed object. Do not stamp the outgoing
    // board with an incoming identity or append it to a different account.
    if (state.active && same && conflict) {
        ResetTrace(@"对局冲突");
        BPPHistoryObserve(&state, BPPHistoryInterrupted, -1, -1);
        return;
    }
    if (state.active && !BPPHistoryContinues(same, previous, current)) {
        ResetTrace(@"对局变化");
        if (end) return;
        if (!same) objectChanged = YES;
        unity.gchandle_free(historyHandle);
        historyHandle = 0;
        currentRunID = nil;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
    }
    if (!historyHandle && !(historyHandle = unity.gchandle_new(run, false))) return;
    if (!state.active) {
        owner = sample;
        writer = [BPPCheckpointWriter new];
        __block NSDictionary *restored = nil;
        if (BPPHistoryEdge(&evidence, BPPBoundaryStart, sample, empty, frame.now, current.day)) {
            // One ordered lookup at a qualified start, after any queued checkpoint.
            // No managed pointer crosses the boundary.
            dispatch_sync(HistoryQueue(), ^{
                BPPHistoryLink link = {sample.run, sample.account, 0};
                restored = BPPHistoryRestore(Database(), &link, hero, current.day, current.wins, current.losses);
                if (restored) writer.link = link;
            });
            if (!restored) evidence.bound = false;
        }
        summary = restored[@"summary"];
        latest = restored[@"latest"];
        battles = [restored[@"battles"] mutableCopy];
        if (summary) {
            currentRunID = summary[@"id"];
            NSDictionary *last = battles.lastObject;
            BOOL duplicate = pvp && [last[@"day"] isEqual:day] && [last[@"result"] isEqual:@"unknown"] &&
                [last[@"wins"] isEqual:wins] && [last[@"losses"] isEqual:losses];
            // Never infer a result across a gap or replace an opening sample.
            state = (BPPHistoryState){true, duplicate, duplicate, current.wins, current.losses};
        }
    }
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
        currentRunID = summary[@"id"];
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
            if ([summary[@"mode"] isEqual:@"Ranked"]) row[@"playerRank"] = RankSnapshot();
            row[@"result"] = @"unknown";
            row[@"wins"] = wins;
            row[@"losses"] = losses;
            [battles addObject:[row copy]];
            if (traceUntil>frame.now) {
                if (traceBattle || !baselineAt || frame.now-baselineAt>15 || !wins || !losses) {
                    TraceNote(baselineFailure ?: @"PvP · 缺战前基线或计分");
                    ResetTrace(nil);
                } else {
                    traceBattle = row[@"id"];
                    TraceNote(@"PvP · 开窗");
                    ObserveTrace(frame,playing);
                }
            }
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
    if (!end && [next[@"mode"] isEqual:@"Ranked"] && !next[@"firstRank"]) next[@"firstRank"] = RankSnapshot();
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
        Checkpoint(writer, summary, latest, [battles copy]);
    }
    if (traceUntil>frame.now) {
        if (actions & (BPPHistoryWon | BPPHistoryLost))
            SaveTrace(currentRunID,battles.lastObject,(actions & BPPHistoryWon)!=0);
        if (end) ResetTrace(@"结算");
        else if (play && !state.pending) TraceBaseline(frame);
        else if (pvp && !traceBattle && traceBoard) ResetTrace(nil);
    }
    if (end) {
        settledSegment = currentRunID;
        currentRunID = nil;
        rankDeadline = frame.now + 15;
        latest = nil;
        battles = nil;
    }
}

// Diagnostic state never enters history.sqlite. All disk operations run on
// the serial history queue. Managed objects and raw scalar values stay on main.
static BPPHistoryProbe *probe; // history queue only
static NSData *samplingKey; // main thread only
static BOOL samplingBusy;
static NSTimeInterval lastSample, nextMaintenance;
static int64_t expiresAt;

static BPPHistoryProbe *OpenProbe(int64_t now) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *support = [files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                         appropriateForURL:nil create:YES error:nil];
    NSURL *folder = [support URLByAppendingPathComponent:@"BazaarPlusPlus" isDirectory:YES];
    NSURL *caches = [files URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask
                        appropriateForURL:nil create:YES error:nil];
    if (!folder || !caches || ![files createDirectoryAtURL:folder withIntermediateDirectories:YES
                                         attributes:nil error:nil] ||
        ![folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]) return nil;
    return [[BPPHistoryProbe alloc] initWithKeyPath:[folder URLByAppendingPathComponent:@"probe.key"].path
        logPath:[caches URLByAppendingPathComponent:@"BPPHistoryProbe.log"].path now:now];
}

void BPPHistoryProbeRequest(NSString *action, void (^reply)(id, NSString *)) {
    dispatch_async(HistoryQueue(), ^{
        int64_t now = (int64_t)NSDate.date.timeIntervalSince1970;
        if (!probe) probe = OpenProbe(now);
        BOOL ok = [probe expire:now];
        if (ok && [action isEqual:@"probeStart"]) ok = [probe start:now];
        else if (ok && [action isEqual:@"probeStop"]) ok = [probe stop:now];
        else if (ok && [action isEqual:@"probeClear"]) ok = [probe clear];
        NSData *key = probe.key;
        int64_t deadline = probe.deadline;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (key != samplingKey) {
                samplingKey = key;
                objectChanged = NO;
                lastSample = 0;
            }
            expiresAt = deadline;
            if (reply) reply(ok ? @{@"active":@(key != nil)} : nil, ok ? nil : @"诊断文件不可用，请重试");
        });
    });
}

// Only box a declared Guid or String field. No object description, fallback
// traversal, deserialization or calls to the message's methods.
static BPPProbeCode ScalarCode(NSData *key, Object *owner, const char *name, char domain) {
    if (!owner) return 0;
    FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(owner),name);
    if (!field || (unity.field_get_flags(field) & 0x50)) return 0;
    const Type *type = unity.field_get_type(field);
    ClassInfo *declared = type ? unity.class_from_type(type) : NULL;
    if (!declared || (declared != FindClass("System","Guid") && declared != FindClass("System","String")))
        return 0;
    Object *value = unity.field_get_value_object(field,owner);
    if (!value || unity.object_get_class(value) != declared) return 0;
    if (UnityIsClass(value,"Guid")) {
        uint32_t alignment = 0;
        if (unity.class_value_size(declared,&alignment) != 16) return 0;
        const void *bytes = unity.object_unbox(value);
        if (!bytes || !memcmp(bytes,(uint8_t[16]){0},16)) return 0;
        return BPPProbeAlias(key,domain,bytes,16);
    }
    int32_t length = unity.string_length(value);
    if (length < 1 || length > 128) return 0;
    return BPPProbeAlias(key,domain,unity.string_chars(value),length * sizeof(uint16_t));
}

static BPPProbeCode CachedCandidate(NSData *key, ClassInfo *app, BOOL *empty) {
    if (!app || !unity.class_is_inited(app)) return 0;
    ClassInfo *expected = FindClass("BazaarGameShared.Infra.Messages","NetMessageRunInitialized");
    FieldInfo *field = unity.class_get_field_from_name(app,"_cachedRunInitialized");
    if (!expected || !field || !(unity.field_get_flags(field) & 0x10) || unity.class_is_valuetype(expected)) return 0;
    const Type *type = unity.field_get_type(field);
    if (!type || unity.class_from_type(type) != expected) return 0;
    Object *cached = NULL;
    unity.field_static_get_value(field,&cached);
    *empty = !cached;
    if (!cached || unity.object_get_class(cached) != expected) return 0;
    return ScalarCode(key,cached,"<RunId>k__BackingField",'r');
}

static BPPProbeCode ProfileCandidate(NSData *key) {
    ClassInfo *cache = FindClass("TheBazaar","ClientCache");
    if (!cache || !unity.class_is_inited(cache)) return 0;
    Object *profile = UnityStaticFieldObject(cache,"Profile");
    BOOL present = NO, dirty = YES;
    if (!UnityFieldBool(profile,"<HasData>k__BackingField",&present) || !present ||
        !UnityFieldBool(profile,"<IsDirty>k__BackingField",&dirty) || dirty) return 0;
    Object *value = UnityFieldObject(profile,"_value");
    if (UnityIsKind(value,FindClass("BazaarGameShared.TempoNet.Models","PlayerProfileResponse")))
        return ScalarCode(key,value,"<AccountId>k__BackingField",'a');
    if (UnityIsKind(value,FindClass("TheBazaar","PlayerProfile")))
        return ScalarCode(key,value,"AccountId",'a');
    return 0;
}

void BPPHistoryTick(GameFrameSnapshot *frame) {
    ObserveMenu(frame);
    RecordHistory(frame);
    if (!frame.isLowFreq || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (frame.now >= nextMaintenance) {
        nextMaintenance = frame.now + 60;
        PrepareIdentityKey();
        BPPHistoryProbeRequest(@"probeStatus",nil);
    }
    if (!samplingKey || samplingBusy || frame.now - lastSample < 1) return;
    int64_t now = (int64_t)NSDate.date.timeIntervalSince1970;
    if (now >= expiresAt || now < expiresAt - 21600) {
        samplingKey = nil;
        BPPHistoryProbeRequest(@"probeStatus",nil);
        return;
    }
    NSData *key = samplingKey;
    BPPProbeSample sample = {.anchor=frame.settingsAnchorAvailable, .rebuilt=objectChanged,
                             .gap=lastSample > 0 && frame.now - lastSample > 3};
    objectChanged = NO;
    lastSample = frame.now;
    // A missing CurrentState does not imply an empty static cache. Probe only
    // initialized, type-checked fields across the transition, never Run getters.
    ClassInfo *app = FindClass("TheBazaar","AppState");
    sample.cached = CachedCandidate(key,app,&sample.cacheEmpty);
    sample.profile = ProfileCandidate(key);
    BOOL lobby = sample.anchor && !frame.settingsInRun && !frame.clockInRun && !frame.role &&
                 !frame.combat && !frame.endOfRun;
    if (frame.changing || frame.isReplay) sample.phase = BPPProbeTransition;
    else if (!frame.appState) sample.phase = lobby ? BPPProbeLobby : BPPProbeTransition;
    else {
        BOOL syncing = UnityUnboxBool(UnityStaticGetter(app,"get_IsSyncingRun"));
        BOOL end = frame.endOfRun || UnityIsKind(frame.appState,FindClass("TheBazaar","EndRunVictoryState")) ||
                   UnityIsKind(frame.appState,FindClass("TheBazaar","EndRunDefeatState"));
        sample.phase = end ? BPPProbeEnd : syncing ? BPPProbeSync : lobby ? BPPProbeLobby :
            !frame.run || !frame.inGameScene ? BPPProbeGap : currentRunID ? BPPProbeRun : BPPProbeUnknown;
        // Local ownership only. In particular a stale currentRunID during a
        // scene change must never be logged against the next managed object.
        if ((sample.phase == BPPProbeRun || end) && frame.run && historyHandle &&
            unity.gchandle_get_target(historyHandle) == frame.run) {
            NSString *segment = currentRunID ?: settledSegment;
            sample.segment = BPPProbeAlias(key,'s',segment.UTF8String,segment.length);
        }
        if (!syncing && !lobby && UnityIsKind(frame.run,FindClass("BazaarGameClient.Domain.Models","Run"))) {
            sample.day = Counter(frame.run,"get_Day").intValue;
            NSString *hero = UnityEnumName(Get(frame.player,"get_Hero"));
            sample.hero = BPPProbeAlias(key,'h',hero.UTF8String,[hero lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
        }
    }
    samplingBusy = YES;
    dispatch_async(HistoryQueue(), ^{
        if (key == probe.key && ![probe record:sample now:now]) [probe stop:now];
        NSData *active = probe.key;
        dispatch_async(dispatch_get_main_queue(), ^{
            samplingBusy = NO;
            if (samplingKey == key && key != active) samplingKey = nil;
        });
    });
}
