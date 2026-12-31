#import <UIKit/UIKit.h>
#import "History.h"
#import "BundleV6.h"
#import "EndOfRunScreenshot.h"
#include <stdatomic.h>
#import "BundleOutbox.h"
#import "BundleUploader.h"
#import "NativeReplay.h"
#import "HistoryValues.h"
#import "GameFrameCoordinator.h"
#import "GameEncounters.h"
#import "HistoryState.h"
#import "HistoryStore.h"
#import "HistoryArchive.h"
#import "HistoryServices.h"
#import "HistoryProbe.h"

// Only immutable values cross this serial boundary. Unity objects stay on the frame thread.
dispatch_queue_t BPPHistoryQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("bpp.history", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

sqlite3 *BPPHistoryDatabase(void) {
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
        if (db) NRPrune(db);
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
    dispatch_async(BPPHistoryQueue(), ^{
        sqlite3 *db = BPPHistoryDatabase();
        NSString *head = JSON(summary);
        NSString *body = JSON(@{@"schema": @2, @"latest": latest ?: @{}, @"battles": battles});
        const char *identifier = [summary[@"id"] UTF8String];
        int64_t time = [summary[@"time"] longLongValue];
        BOOL done = [summary[@"finished"] boolValue];
        BPPHistoryLink link = writer.link;
        writeFailed = !db || !head || !body || !(link.run ?
            BPPHistorySaveLinked(db,link,identifier,time,done,head.UTF8String,body.UTF8String) :
            BPPHistorySave(db,identifier,time,done,head.UTF8String,body.UTF8String));
        if (!writeFailed && done) NRPrune(db);
        if (!writeFailed && link.run) {
            link.generation++;
            writer.link = link;
        }
    });
}

static NSString *currentRunID; // main thread only, never supplied by WebKit

static NSString *LiveAccount(void);
static NSDictionary *LiveGameAuth(void);
static BPPHistoryServices *Services(void) {
    static BPPHistoryServices *services;
    if (!services) {
        sqlite3 *db = BPPHistoryDatabase();
        const char *file = db ? sqlite3_db_filename(db,"main") : NULL;
        if (file) services = [[BPPHistoryServices alloc] initWithVault:nil
            path:[[NSString stringWithUTF8String:file] stringByAppendingString:@".services"]];
    }
    return services;
}

// History queue only. Restoring consent keeps the startup delay.
static BPPBundleUploader *Uploader(void) {
    static BPPBundleUploader *uploader;
    if (!uploader && Services()) {
        uploader = [[BPPBundleUploader alloc] initWithRoot:BPPBundleOutboxDirectory()
            version:@BPP_PLUGIN_VERSION now:(int64_t)NSDate.date.timeIntervalSince1970 transport:nil];
        uploader.enabled = [Services() uploadChoice];
    }
    return uploader;
}

NSDictionary *BPPDiagnosticHistoryCounts(void) {
    dispatch_assert_queue(BPPHistoryQueue());
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    sqlite3 *db = BPPHistoryDatabase();
    sqlite3_stmt *statement = NULL;
    if (db && sqlite3_prepare_v2(db, "SELECT count(*) FROM runs_v2", -1, &statement, NULL) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_ROW) counts[@"historyRuns"] = @(sqlite3_column_int64(statement, 0));
    sqlite3_finalize(statement);
    NSDictionary *status = Uploader().status;
    for (NSString *key in @[@"pending", @"sending", @"done", @"failed"]) {
        if ([status[key] isKindOfClass:NSNumber.class]) counts[key] = status[key];
    }
    return [counts copy];
}

void BPPHistorySyncAccount(void) {
    NSString *account = LiveAccount();
    dispatch_async(BPPHistoryQueue(), ^{ [Services() updateAccount:account]; });
}

#ifdef __APPLE__
@interface BPPHistoryTransport : NSObject <NSURLSessionTaskDelegate>
@end
@implementation BPPHistoryTransport
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

static NSInteger ParseRetryAfter(NSURLResponse *response) {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return 0;
    id raw = [(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Retry-After"];
    if (![raw isKindOfClass:NSString.class]) return 0;
    NSString *text = [(NSString *)raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length || text.length > 10) return 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') return 0;
    }
    long long value = text.longLongValue;
    return value > 0 ? (NSInteger)MIN(value, 86400LL) : 0;
}

static void Fetch(NSURLRequest *request, void (^finish)(NSInteger,NSData *,BOOL,NSInteger)) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:[BPPHistoryTransport new] delegateQueue:nil];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSInteger retryAfter = ParseRetryAfter(response);
        dispatch_async(dispatch_get_main_queue(), ^{
            BPPHistorySyncAccount();
            dispatch_async(BPPHistoryQueue(), ^{ finish(status,data,error != nil,retryAfter); });
        });
    }] resume];
    [session finishTasksAndInvalidate];
}

static void RunGhostQuery(BPPHistoryServices *services, NSString *ticket, BOOL usedCached);

static void RunGhostSessionAndQuery(BPPHistoryServices *services, NSString *ticket, NSDictionary *auth) {
    NSInteger now = (NSInteger)NSDate.date.timeIntervalSince1970;
    if (![services isPullActive:ticket]) return;
    NSURLRequest *sessionReq = auth ? [services ghostSessionRequest:ticket
        gameToken:auth[@"token"] platform:auth[@"platform"] flavor:auth[@"flavor"] authProvider:auth[@"provider"]] : nil;
    if (!sessionReq) {
        [services finishPull:ticket response:nil at:now];
        return;
    }
    Fetch(sessionReq, ^(NSInteger status, NSData *data, BOOL failed, NSInteger retryAfter) {
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"ghost-session",
            [NSString stringWithFormat:@"http=%ld failed=%d", (long)status, failed]);
        NSInteger doneAt = (NSInteger)NSDate.date.timeIntervalSince1970;
        if (![services isPullActive:ticket]) return;
        if (!failed && status == 429) {
            [services noteGhostRateLimitAt:doneAt retryAfter:retryAfter];
            [services finishPull:ticket response:nil at:doneAt];
            return;
        }
        id json = !failed && status == 200 && data ?
            [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![services acceptGhostSession:ticket response:json at:doneAt]) {
            [services finishPull:ticket response:nil at:doneAt];
            return;
        }
        RunGhostQuery(services, ticket, NO);
    });
}

static void RunGhostQuery(BPPHistoryServices *services, NSString *ticket, BOOL usedCached) {
    NSInteger now = (NSInteger)NSDate.date.timeIntervalSince1970;
    if (![services isPullActive:ticket]) return;
    NSURLRequest *queryReq = ([services ghostTokenAt:now] || !usedCached) ? [services ghostRequest:ticket] : nil;
    if (!queryReq || ![queryReq valueForHTTPHeaderField:@"Authorization"]) {
        [services finishPull:ticket response:nil at:now];
        return;
    }
    Fetch(queryReq, ^(NSInteger status, NSData *data, BOOL failed, NSInteger retryAfter) {
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"ghost-query",
            [NSString stringWithFormat:@"http=%ld failed=%d", (long)status, failed]);
        NSInteger doneAt = (NSInteger)NSDate.date.timeIntervalSince1970;
        if (![services isPullActive:ticket]) return;
        if (!failed && status == 200 && data) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            [services finishPull:ticket response:json at:doneAt];
            return;
        }
        if (!failed && (status == 401 || status == 409)) {
            [services clearGhostToken];
            if (usedCached) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSString *liveAccount = LiveAccount();
                    NSDictionary *freshAuth = LiveGameAuth();
                    dispatch_async(BPPHistoryQueue(), ^{
                        [services updateAccount:liveAccount];
                        RunGhostSessionAndQuery(services, ticket, freshAuth);
                    });
                });
                return;
            }
            [services finishPull:ticket response:nil at:doneAt];
            return;
        }
        if (!failed && status == 429) {
            [services noteGhostRateLimitAt:doneAt retryAfter:retryAfter];
        }
        [services finishPull:ticket response:nil at:doneAt];
    });
}
#endif

static void StopSettlementShot(BPPShotAction reason);
static atomic_bool sharingRevoked;

void BPPHistoryRequest(NSDictionary *request, BOOL (^sourceOpen)(void), void (^reply)(id, NSString *)) {
    if (NRRequest(request,sourceOpen,reply)) return;
    NSString *action = request[@"action"];
    BOOL online = [@[@"services",@"uploadChoice",@"ghosts",@"bazaarDbRedeem",@"bazaarDbMarkLinked"] containsObject:action];
    BOOL startGhost = [action isEqual:@"ghosts"] && ![request[@"poll"] isEqual:@YES];
    NSString *account = online ? LiveAccount() : nil;
    NSDictionary *gameAuth = startGhost ? LiveGameAuth() : nil;
    NSString *current = currentRunID;
    dispatch_async(BPPHistoryQueue(), ^{
        static BPPHistoryArchive *archive;
        sqlite3 *db = BPPHistoryDatabase();
        id result = nil;
        if (online) {
            BPPHistoryServices *services = Services();
            [services updateAccount:account];
            BOOL choice = [action isEqual:@"uploadChoice"];
            BPPBundleUploader *uploader = choice || [action isEqual:@"services"] ? Uploader() : nil;
            // Close the capture gate before the service writes the opt-out file.
            if (choice && [request[@"enabled"] isEqual:@NO]) atomic_store(&sharingRevoked, true);
            result = [services panel:request uploadQueue:choice ? nil : uploader.status];
            if (choice && !result) atomic_store(&sharingRevoked, ![services uploadChoice]);
            if (choice && result) {
                uploader.enabled = [services uploadChoice];
                atomic_store(&sharingRevoked, !uploader.enabled);
                if (!uploader.enabled) dispatch_async(dispatch_get_main_queue(), ^{
                    StopSettlementShot(BPPShotDisabled);
                });
                if (uploader.enabled) [uploader armAt:(int64_t)NSDate.date.timeIntervalSince1970];
                result = [services panel:@{@"action":@"services"} uploadQueue:uploader.status];
            }
#ifdef __APPLE__
            if (startGhost && result) {
                NSInteger now = (NSInteger)NSDate.date.timeIntervalSince1970;
                NSString *ticket = [services beginPullAt:now refresh:[request[@"refresh"] isEqual:@YES]];
                if (ticket) {
                    if ([services ghostTokenAt:now]) RunGhostQuery(services, ticket, YES);
                    else RunGhostSessionAndQuery(services, ticket, gameAuth);
                }
                result = [services panel:request];
            } else if ([action isEqual:@"bazaarDbRedeem"]) {
                NSURLRequest *post = [services bazaarDbRedeemRequestWithCode:request[@"code"] account:account];
                NSString *ticket = post ? [services beginBazaarDbLink] : nil;
                if (ticket) {
                    Fetch(post, ^(NSInteger status, __unused NSData *data, BOOL failed, __unused NSInteger retryAfter) {
                        NSString *outcome = [services finishBazaarDbLink:ticket status:status transportError:failed];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            reply(outcome, outcome ? nil : @"绑定已取消");
                        });
                    });
                    return;
                }
                if (![services canLink]) result = @"unavailable";
                else if (post) result = @"already_running";
                else {
                    NSString *code = request[@"code"];
                    NSUInteger length = [code isKindOfClass:NSString.class] ?
                        [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length : 0;
                    result = !length || length > 64 ? @"invalid_or_expired" : @"offline";
                }
            }
#endif
        } else if (db && [request[@"action"] isEqual:@"clear"]) {
            if (BPPHistoryClear(db)) {
                NRClear(db);
                archive = nil;
                writeFailed = NO;
                result = @YES;
            }
        } else if (db) {
            if (!archive) archive = [BPPHistoryArchive new];
            NSMutableDictionary *page = [[archive page:request database:db currentRun:current] mutableCopy];
            if ([request[@"action"] isEqual:@"list"]) page[@"writeFailed"] = @(writeFailed);
            if (page && [request[@"action"] isEqual:@"delete"]) NRDeleteRun(request[@"id"]);
            if (page && [request[@"action"] isEqual:@"remove"]) NRUnfavorite(db,request[@"id"]);
            result = page;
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

static NSDictionary *OpponentSnapshot(GameFrameSnapshot *frame, NSMutableDictionary *extra) {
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
        NSString *opponentID = BPPHistoryOpponentAccount(sim);
        if (!extra[@"accountId"] && BPPBundleV6Identifier(opponentID)) extra[@"accountId"] = opponentID;
        NSString *name = UnityManagedString(Get(sim, "get_Name"));
        if (name.length) row[@"name"] = name;
        NSDictionary *rank = BPPHistoryOpponentRank(Get(sim,"get_Rank"),Get(sim,"get_Division") ?: UnityFieldObject(sim,"<Division>k__BackingField"),Get(sim,"get_Rating"));
        if (rank) [row addEntriesFromDictionary:rank];
        row[@"level"] = Counter(sim, "get_Level");
        row[@"prestige"] = Counter(sim, "get_Prestige");
        row[@"wins"] = Counter(sim, "get_Victories");
    }
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"history", [NSString stringWithFormat:
        @"opponent rank=%@ div=%@ rated=%d", row[@"rank"] ?: @"-", row[@"division"] ?: @"-", row[@"rating"] != nil]);
    return row.count ? [row copy] : nil;
}

static Object *AccountSession(void) {
    return UnityService("TheBazaar.Auth", "AccountSessionCoordinator");
}

static NSNumber *HeroScore(Object *session, NSString *hero) {
    NSString *key = [hero stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if ([key isEqual:@"pygmalion"]) key = @"pygmalien";
    if ([key isEqual:@"hero8"]) key = @"thedragons";
    Object *sdk = UnityFieldObject(session, "_sdk");
    if (!UnityIsKind(sdk, FindClass("Bazaar", "BazaarSdk"))) return nil;
    ClassInfo *type = FindClass("Bazaar", "Hero");
    for (NSString *name in @[@"Vanessa",@"Pygmalien",@"Dooley",@"Mak",@"Stelle",@"Jules",@"Karnok",@"TheDragons"]) {
        if (![key isEqual:name.lowercaseString]) continue;
        Object *value = UnityNamedEnum(type, name.UTF8String);
        const MethodInfo *method = Overload(unity.object_get_class(sdk), "GetHeroRanking", 1, 0, type);
        if (!value || !method) return nil;
        Object *ranking = Call(method, sdk, (void *[]){unity.object_unbox(value)}, NULL);
        NSNumber *score = UnityBoxedInt(Get(ranking, "get_Score"));
        return score && score.intValue >= 0 ? score : nil;
    }
    return nil;
}

static NSDictionary *RankSnapshot(NSString *hero) {
    Object *session = AccountSession();
    Object *rating = Get(session, "get_RatingRanking");
    Object *standing = Get(session, "get_RankStanding") ?: Get(rating, "get_Standing");
    if (standing) {
        Object *rank = Get(standing, "get_Rank");
        NSString *name = UnityIsKind(rank, FindClass("Bazaar", "Rank")) ? UnityEnumName(rank) : nil;
        BOOL legendary = [name isEqual:@"Legendary"];
        Object *progress = Get(standing, "get_Progress");
        NSNumber *division = legendary && !progress ? @0 : UnityBoxedInt(Get(progress, "get_Division"));
        NSNumber *peak = UnityBoxedInt(Get(rating, "get_Score"));
        NSNumber *personal = HeroScore(session, hero);
        NSNumber *score = personal.intValue > 0 ? personal : peak;
        BOOL rated = score.intValue > 0;
        if (name && [@[@"Bronze",@"Silver",@"Gold",@"Diamond",@"Legendary"] containsObject:name] &&
            division && division.intValue >= 0 && division.intValue <= 5) {
            NSMutableDictionary *result = [@{@"rank":name, @"division":division, @"source":@"sdk"} mutableCopy];
            if (BPPDebugLogIsEnabled()) BPPDebugLog(@"rank",
                [NSString stringWithFormat:@"source=sdk rank=%@ division=%@ rating=%@ peak=%@ hero=%d",
                    name, division, rated ? score.stringValue : @"none", peak.stringValue ?: @"none", personal.intValue > 0]);
            if (peak.intValue > 0) result[@"peakRating"] = peak;
            if (personal.intValue > 0) result[@"heroRating"] = @YES;
            if (rated) result[@"rating"] = score;
            return [result copy];
        }
    }
    if (session) BPPDebugLog(@"rank", @"source=sdk valid=0");
    Object *cache = UnityStaticFieldObject(FindClass("TheBazaar", "ClientCache"), "Rank");
    if (!UnityUnboxBool(Get(cache, "get_HasData")) || UnityUnboxBool(Get(cache, "get_IsDirty"))) return nil;
    return BPPHistoryRank(Get(cache, "get_Value"));
}

// Compare changed ratings from one source. Only legacy responses carry a season.
static NSDictionary *WithRefreshedRank(NSDictionary *summary) {
    NSDictionary *before = summary[@"firstRank"];
    if (![summary[@"mode"] isEqual:@"Ranked"] || ![before isKindOfClass:NSDictionary.class] ||
        !before[@"rating"]) return nil;
    BOOL sdk = [before[@"source"] isEqual:@"sdk"];
    if (!sdk && (![before[@"source"] isEqual:@"rankResponse"] || !before[@"season"])) return nil;
    NSDictionary *after = RankSnapshot(summary[@"hero"]);
    if ([before[@"heroRating"] boolValue] != [after[@"heroRating"] boolValue]) return nil;
    if (![before[@"source"] isEqual:after[@"source"]] ||
        (!sdk && ![before[@"season"] isEqual:after[@"season"]]) ||
        !after[@"rating"] || [before[@"rating"] isEqual:after[@"rating"]]) return nil;
    NSMutableDictionary *result = [summary mutableCopy];
    result[@"endRank"] = after;
    result[@"isNewPeak"] = @([after[@"rank"] isEqual:@"Legendary"] && [after[@"heroRating"] boolValue] &&
        BPPHistoryNewPeak([summary[@"mode"] UTF8String], [before[@"rating"] intValue],
                          [after[@"rating"] intValue],
                          before[@"peakRating"] ? [before[@"peakRating"] intValue] : -1,
                          after[@"peakRating"] ? [after[@"peakRating"] intValue] : -1));
    result[@"ratingDelta"] = @([after[@"rating"] longLongValue] - [before[@"rating"] longLongValue]);
    return [result copy];
}

static void RefreshRank(NSDictionary *summary, NSDictionary *updated) {
    dispatch_async(BPPHistoryQueue(), ^{
        sqlite3 *db = BPPHistoryDatabase();
        NSString *old = JSON(summary), *next = JSON(updated);
        if (!db || !old || !next || !BPPHistoryRefreshRank(db, [summary[@"id"] UTF8String],
                                                            old.UTF8String, next.UTF8String))
            writeFailed = YES;
    });
}

static NSDictionary *BattleFrame(GameFrameSnapshot *frame, NSNumber *time, NSDictionary *cards, NSMutableDictionary *extra) {
    NSMutableDictionary *sample = [@{@"time": time, @"cards": cards} mutableCopy];
    sample[@"attributes"] = ReadHistoryPlayerAttributes(frame.player);
    sample[@"opponent"] = OpponentSnapshot(frame,extra);
    if (!extra[@"encounterId"]) {
        Object *value = Get(frame.currentState,"get_CurrentEncounterId");
        NSString *encounter = UnityManagedString(value);
        uint32_t alignment = 0;
        if (value && unity.object_get_class(value) == FindClass("System","Guid") &&
            unity.class_value_size && unity.class_value_size(unity.object_get_class(value),&alignment) == 16) {
            const void *bytes = unity.object_unbox(value);
            if (bytes && memcmp(bytes,(uint8_t[16]){0},16)) encounter = BPPHistoryGuid(bytes);
        }
        extra[@"encounterId"] = encounter;
    }
    return [sample copy];
}

static BPPProbeCode CachedCandidate(NSData *key, ClassInfo *app, BOOL *empty);
static BPPProbeCode ProfileCandidate(NSData *key);
static Object *CachedInitialization(ClassInfo *app, BOOL *empty);
static BPPProbeCode ScalarCode(NSData *key, Object *owner, const char *name, char domain);
static BPPProbeCode ReadScalar(NSData *key, Object *owner, const char *name, char domain, NSString **account);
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
    dispatch_async(BPPHistoryQueue(), ^{
        sqlite3 *db = BPPHistoryDatabase();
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
static void InterruptHistory(BPPHistoryState *state) {
    if (!state->interrupted && BPPDebugLogIsEnabled()) BPPDebugLog(@"history", @"interrupted");
    BPPHistoryObserve(state, BPPHistoryInterrupted, -1, -1);
}

static int StoredCounter(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID())
        return -1;
    int n = [value intValue];
    return n >= 0 && [value isEqual:@(n)] ? n : -1;
}

// Main-thread only. This sidecar is never passed to Checkpoint or the panel.
static NSMutableDictionary *bundleFields;
@interface BPPSettlement : NSObject
@property(nonatomic, copy) NSDictionary *summary, *fields, *image;
@property(nonatomic, copy) NSArray *battles;
@property(nonatomic, strong) BPPEndOfRunScreenshot *shot;
@property(nonatomic) BOOL waitingRank, waitingShot, sharing, sent;
@end
@implementation BPPSettlement
@end

static BPPSettlement *settlement;

// Rank, frame, timeout and worker callbacks converge on main. Detach before
// dispatching immutable snapshots, so late callbacks cannot enqueue twice.
static void FlushSettlement(BPPSettlement *window) {
    if (!window || window.sent || window.waitingShot) return;
    // Keep the original fixed Ranked delay when sharing is off.
    if (window.waitingRank && !(window.sharing && window.summary[@"endRank"])) return;
    window.sent = YES;
    if (settlement == window) settlement = nil;
    NSDictionary *settled = window.summary, *fields = window.fields, *captured = window.image;
    NSArray *battles = window.battles;
    dispatch_async(BPPHistoryQueue(), ^{
        @autoreleasepool {
            NSMutableDictionary *run = [settled mutableCopy];
            run[@"bundlerVersion"] = @BPP_PLUGIN_VERSION;
            for (NSString *key in @[@"serverRunId",@"playerAccountId",@"playerDisplayName",@"attributes"])
                run[key] = fields[key];
            NSMutableArray *rows = [NSMutableArray array];
            NSUInteger remaining = 64*1024*1024;
            for (NSDictionary *battle in battles.reverseObjectEnumerator) {
                NSMutableDictionary *row = [battle mutableCopy];
                NSString *bid = row[@"id"];
                NSDictionary *extra = fields[bid];
                row[@"encounterId"] = extra[@"encounterId"];
                NSMutableDictionary *other = [(row[@"opponent"] ?: row[@"duringCombat"][@"opponent"]) mutableCopy];
                other[@"accountId"] = extra[@"accountId"];
                row[@"opponent"] = other;
                if (remaining && row[@"cards"][@"board"] && row[@"cards"][@"skills"] &&
                    other[@"cards"][@"board"] && other[@"cards"][@"skills"]) {
                    @autoreleasepool {
                        NSArray<NSData *> *parts = NRBundleParts(run[@"id"],bid);
                        NSUInteger size = 0;
                        for (NSData *part in parts) size += part.length;
                        if (size && size <= remaining) {
                            row[@"replayParts"] = parts;
                            remaining -= size;
                        }
                    }
                }
                [rows addObject:row];
            }
            NSDictionary *image = captured && [Services() uploadChoice] ? captured : nil;
            NSData *data = BPPBundleV6Build(run,rows,image,NULL);
            BOOL saved = data && BPPBundleOutboxPut(BPPBundleOutboxDirectory(),data,NULL);
            if (saved) [Uploader() armAt:(int64_t)NSDate.date.timeIntervalSince1970];
            BPPDebugLog(@"bundle", saved ? (image ? @"saved=1 shot=1" : @"saved=1 shot=0")
                                        : data ? @"abort=store" : @"abort=encode");
        }
    });
}

static void StopSettlementShot(BPPShotAction reason) {
    BPPSettlement *window = settlement;
    if (reason == BPPShotDisabled) {
        window.image = nil;
        window.sharing = NO;
    }
    if (!window.waitingShot) return;
    if (window.shot) {
        [window.shot cancel:reason];
    } else {
        // Consent lookup is still queued. Never start a capture after leaving.
        window.waitingShot = NO;
        FlushSettlement(window);
    }
}

static void QueueBundle(NSDictionary *summary, NSArray *battles, NSDictionary *fields, double entered) {
    if (!BPPBundleV6Identifier(fields[@"serverRunId"]) || !BPPBundleV6Identifier(fields[@"playerAccountId"])) {
        BPPDebugLog(@"bundle",@"skip=identity");
        return;
    }
    StopSettlementShot(BPPShotLeft);
    BPPSettlement *window = [BPPSettlement new];
    settlement = window;
    window.summary = summary;
    window.fields = fields;
    window.battles = battles;
    window.waitingShot = YES;
    window.waitingRank = [summary[@"mode"] isEqual:@"Ranked"] && !summary[@"endRank"];
    if (window.waitingRank) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            window.waitingRank = NO;
            FlushSettlement(window);
        });
    }
    __weak BPPSettlement *weakWindow = window;
    dispatch_async(BPPHistoryQueue(), ^{
        BOOL enabled = [Services() uploadChoice];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!window.waitingShot || settlement != window) return;
            if (!enabled || atomic_load(&sharingRevoked)) {
                BPPDebugLog(@"screenshot",@"skip=disabled");
                StopSettlementShot(BPPShotDisabled);
                return;
            }
            window.sharing = YES;
            double remaining = entered + BPPShotWindow - NSProcessInfo.processInfo.systemUptime;
            if (remaining <= 0) {
                BPPDebugLog(@"screenshot",@"skip=timeout");
                StopSettlementShot(BPPShotTimeout);
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining*NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (settlement == weakWindow) StopSettlementShot(BPPShotTimeout);
            });
            window.shot = [[BPPEndOfRunScreenshot alloc] initWithEntry:entered completion:^(NSDictionary *image) {
                BPPSettlement *owner = weakWindow;
                owner.image = image;
                owner.shot = nil;
                owner.waitingShot = NO;
                FlushSettlement(owner);
            }];
        });
    });
}

static void RecordHistory(GameFrameSnapshot *frame, BOOL playback) {
    static BPPHistoryState state;
    static BPPHistoryEvidence evidence;
    static BPPHistoryIdentity owner;
    static BPPCheckpointWriter *writer;
    static NSDictionary *summary, *latest;
    static NSMutableArray<NSDictionary *> *battles;
    static NSTimeInterval nextRead, rankDeadline, lastFrame, enteredEnd;
    if (playback) {
        // Track foreground lobby continuity without sampling the replay Run.
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            evidence = (BPPHistoryEvidence){0};
            if (state.active) InterruptHistory(&state);
        } else if (!state.active) lastFrame = frame.now;
        return;
    }
    if (lastFrame && frame.now - lastFrame > 3) {
        if (state.active) InterruptHistory(&state);
        evidence = (BPPHistoryEvidence){0};
    }
    if (frame.isLowFreq || (lastFrame && frame.now-lastFrame>3))
        NRObserve(frame,state.interrupted || !historyHandle || !frame.run ||
            unity.gchandle_get_target(historyHandle)!=frame.run || (lastFrame && frame.now-lastFrame>3));
    lastFrame = frame.now;
    if (!frame.isLowFreq && !frame.endOfRun && (!frame.combat || state.pending)) return;
    BOOL victory = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunVictoryState"));
    BOOL defeat = UnityIsKind(frame.appState, FindClass("TheBazaar", "EndRunDefeatState"));
    BOOL end = victory || defeat;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        evidence = (BPPHistoryEvidence){0};
        if (state.active) InterruptHistory(&state);
        return;
    }
    if (frame.isReplay) return;
    Object *run = frame.run;
    BOOL same = run && historyHandle && unity.gchandle_get_target(historyHandle) == run;
    // Include loading/transition frames in the ten-second capture budget.
    if (!end || !same) enteredEnd = 0;
    else if (!enteredEnd) enteredEnd = frame.now;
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
                    if ([settlement.summary[@"id"] isEqual:updated[@"id"]]) {
                        settlement.summary = updated;
                        FlushSettlement(settlement);
                    }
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
        bundleFields = nil;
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
        if (state.active) InterruptHistory(&state);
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
        bundleFields = nil;
        InterruptHistory(&state);
        return;
    }
    if (state.active && !BPPHistoryContinues(same, previous, current)) {
        if (end) return;
        if (!same) objectChanged = YES;
        unity.gchandle_free(historyHandle);
        historyHandle = 0;
        currentRunID = nil;
        BPPHistoryObserve(&state, BPPHistoryDetach, -1, -1);
    }
    if (!historyHandle && !(historyHandle = unity.gchandle_new(run, false))) return;
    NSNumber *now = @((int64_t)(NSDate.date.timeIntervalSince1970 * 1000));
    BOOL recovered = NO;
    if (!state.active) {
        owner = sample;
        bundleFields = [NSMutableDictionary dictionary];
        writer = [BPPCheckpointWriter new];
        __block NSDictionary *restored = nil;
        BOOL edge = BPPHistoryEdge(&evidence, BPPBoundaryStart, sample, empty, frame.now, current.day);
        BOOL resume = !summary && evidence.returning && current.wins >= 0 && current.losses >= 0;
        evidence.returning = false;
        if (edge || resume) {
            // One ordered lookup at a qualified start, after any queued checkpoint.
            // No managed pointer crosses the boundary.
            dispatch_sync(BPPHistoryQueue(), ^{
                BPPHistoryLink link = {sample.run, sample.account, 0};
                restored = BPPHistoryRestore(BPPHistoryDatabase(), &link, hero, current.day, current.wins, current.losses);
                // An empty dictionary means the key is unused. Only a verified
                // edge can reserve that key for a new UUID.
                if (!edge && !restored[@"summary"]) restored = nil;
                if (restored) writer.link = link;
            });
            evidence.bound = restored != nil;
        }
        summary = restored[@"summary"];
        latest = restored[@"latest"];
        battles = [restored[@"battles"] mutableCopy];
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"history", [NSString stringWithFormat:
            @"restore %@ run=%d acc=%d edge=%d resume=%d", summary ? @"hit" : @"miss",
            !!sample.run, !!sample.account, edge, resume]);
        if (summary) {
            currentRunID = summary[@"id"];
            NSDictionary *last = battles.lastObject;
            BOOL duplicate = pvp && [last[@"day"] isEqual:day] && [last[@"result"] isEqual:@"unknown"] &&
                [last[@"wins"] isEqual:wins] && [last[@"losses"] isEqual:losses];
            if ([last[@"result"] isEqual:@"unknown"]) {
                BPPHistoryProgress prior = {NULL, StoredCounter(last[@"day"]), StoredCounter(last[@"wins"]),
                    StoredCounter(last[@"losses"])};
                unsigned result = BPPHistoryRecoveredResult(prior, current);
                if (result) {
                    NSMutableDictionary *row = [last mutableCopy];
                    row[@"result"] = result == BPPHistoryWon ? @"win" : @"loss";
                    row[@"resultTime"] = now;
                    battles[battles.count - 1] = [row copy];
                    recovered = YES;
                    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"history", result == BPPHistoryWon ?
                        @"restore win" : @"restore loss");
                }
            }
            state = (BPPHistoryState){true, duplicate, duplicate, current.wins, current.losses};
        }
    }
    // Bind only while this managed Run owns the same sampled identity. A cleared
    // settlement cache may reuse the binding, a different identity invalidates it.
    if (bundleFields && !end && sample.run && sample.account && !bundleFields[@"serverRunId"]) {
        NSString *server = nil;
        Object *cached = CachedInitialization(FindClass("TheBazaar","AppState"),&empty);
        ReadScalar(nil,cached,"<RunId>k__BackingField",'r',&server);
        NSString *account = LiveAccount();
        if (BPPBundleV6Identifier(server) && ![server isEqual:@"00000000-0000-0000-0000-000000000000"] &&
            BPPBundleV6Identifier(account) && ScalarCode(identityKey,cached,"<RunId>k__BackingField",'r') == sample.run) {
            bundleFields[@"serverRunId"] = server;
            bundleFields[@"playerAccountId"] = account;
            bundleFields[@"runAlias"] = @(sample.run);
            bundleFields[@"accountAlias"] = @(sample.account);
        }
    }
    if (bundleFields[@"serverRunId"]) {
        if ((sample.run && ![bundleFields[@"runAlias"] isEqual:@(sample.run)]) ||
            (sample.account && ![bundleFields[@"accountAlias"] isEqual:@(sample.account)])) bundleFields = nil;
        if (bundleFields && !bundleFields[@"playerDisplayName"]) {
            ClassInfo *cache = FindClass("TheBazaar","ClientCache");
            Object *profile = cache && unity.class_is_inited(cache) ? UnityStaticFieldObject(cache,"Profile") : NULL;
            BOOL present = NO;
            if (UnityFieldBool(profile,"<HasData>k__BackingField",&present) && present)
                bundleFields[@"playerDisplayName"] = BPPHistoryProfileName(UnityFieldObject(profile,"_value"));
        }
    }
    if (state.pending && day.intValue - [battles.lastObject[@"day"] intValue] > (pvp ? 0 : 1))
        state.pending = false; // missed an entire boundary, leave that result unknown
    BPPHistoryPhase phase = end ? BPPHistoryEnd : pvp ? BPPHistoryPvp : BPPHistoryPlay;
    unsigned actions = BPPHistoryObserve(&state, phase, current.wins, current.losses);
    if (end && !(actions & BPPHistoryFinish)) return;
    nextRead = frame.now + 1;
    if (actions & BPPHistoryStart) {
        summary = @{@"id": NSUUID.UUID.UUIDString, @"hero": hero, @"firstSeen": now};
        latest = nil;
        currentRunID = summary[@"id"];
        battles = [NSMutableArray array];
    }
    BOOL changed = recovered || actions != 0;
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
            NSMutableDictionary *extra = [NSMutableDictionary dictionary];
            NSMutableDictionary *row = [BattleFrame(frame, now, cards, extra) mutableCopy];
            row[@"id"] = NSUUID.UUID.UUIDString;
            bundleFields[row[@"id"]] = extra;
            row[@"day"] = day;
            row[@"hour"] = hour;
            if ([summary[@"mode"] isEqual:@"Ranked"]) row[@"playerRank"] = RankSnapshot(hero);
            row[@"result"] = @"unknown";
            row[@"wins"] = wins;
            row[@"losses"] = losses;
            [battles addObject:[row copy]];
            if (BPPDebugLogIsEnabled()) BPPDebugLog(@"history", @"pvp recorded");
            NRBegin(currentRunID,row[@"id"],frame);
        }
    } else if (pvp && !state.interrupted && !battles.lastObject[@"duringCombat"] &&
               [now longLongValue] - [battles.lastObject[@"time"] longLongValue] >= 1000) {
        // Keep the opening intact. The second sample can include temporary values
        // and an opponent that had not yet loaded on the first frame.
        NSMutableDictionary *row = [battles.lastObject mutableCopy];
        row[@"duringCombat"] = BattleFrame(frame, now, ReadHistoryLoadout(frame.player), bundleFields[row[@"id"]]);
        battles[battles.count - 1] = [row copy];
        changed = YES;
    }
    if ((actions & (BPPHistoryWon | BPPHistoryLost)) && battles.count) {
        NSMutableDictionary *row = [battles.lastObject mutableCopy];
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"history", (actions & BPPHistoryWon) ? @"win" : @"loss");
        row[@"result"] = (actions & BPPHistoryWon) ? @"win" : @"loss";
        row[@"resultTime"] = now;
        battles[battles.count - 1] = [row copy];
    }
    NSMutableDictionary *next = [summary mutableCopy];
    next[@"day"] = day;
    next[@"hour"] = hour;
    if (wins) next[@"wins"] = wins;
    if (losses) next[@"losses"] = losses;
    if (!next[@"mode"]) {
        NSString *mode = UnityEnumName(Get(run, "get_PlayMode"));
        if (!mode.length || [mode isEqual:@"Unknown"])
            mode = UnityEnumName(UnityStaticGetter(FindClass("TheBazaar", "Data"), "get_SelectedPlayMode"));
        if (mode.length && ![mode isEqual:@"Unknown"]) next[@"mode"] = mode;
    }
    if (!next[@"gameModeId"]) next[@"gameModeId"] = ReadHistoryGameModeID(run);
    if (!end && [next[@"mode"] isEqual:@"Ranked"] && !next[@"firstRank"]) next[@"firstRank"] = RankSnapshot(hero);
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
    if (play && !state.pending && !end) NRBaseline(frame);
    if (end) {
        if (bundleFields) {
            bundleFields[@"attributes"] = ReadHistoryPlayerAttributes(frame.player) ?: latest[@"attributes"];
            QueueBundle(summary,[battles copy],[bundleFields copy],enteredEnd);
            bundleFields = nil;
        }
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
    dispatch_async(BPPHistoryQueue(), ^{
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
static BPPProbeCode ReadScalar(NSData *key, Object *owner, const char *name, char domain, NSString **account) {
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
        if (account) { *account = BPPHistoryGuid(bytes); return 0; }
        return BPPProbeAlias(key,domain,bytes,16);
    }
    int32_t length = unity.string_length(value);
    if (length < 1 || length > 128) return 0;
    if (account) {
        *account = [NSString stringWithCharacters:(const unichar *)unity.string_chars(value) length:length];
        return 0;
    }
    return BPPProbeAlias(key,domain,unity.string_chars(value),length * sizeof(uint16_t));
}

static BPPProbeCode ScalarCode(NSData *key, Object *owner, const char *name, char domain) {
    return ReadScalar(key,owner,name,domain,NULL);
}

static Object *CachedInitialization(ClassInfo *app, BOOL *empty) {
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
    return cached;
}

static BPPProbeCode CachedCandidate(NSData *key, ClassInfo *app, BOOL *empty) {
    return ScalarCode(key,CachedInitialization(app,empty),"<RunId>k__BackingField",'r');
}

static BPPProbeCode ReadProfile(NSData *key, NSString **account) {
    ClassInfo *cache = FindClass("TheBazaar","ClientCache");
    if (!cache || !unity.class_is_inited(cache)) return 0;
    Object *profile = UnityStaticFieldObject(cache,"Profile");
    BOOL present = NO, dirty = YES;
    if (!UnityFieldBool(profile,"<HasData>k__BackingField",&present) || !present) return 0;
    if (!account && (!UnityFieldBool(profile,"<IsDirty>k__BackingField",&dirty) || dirty)) return 0;
    Object *value = UnityFieldObject(profile,"_value");
    if (UnityIsKind(value,FindClass("BazaarGameShared.TempoNet.Models","PlayerProfileResponse")))
        return ReadScalar(key,value,"<AccountId>k__BackingField",'a',account);
    if (UnityIsKind(value,FindClass("TheBazaar","PlayerProfile")))
        return ReadScalar(key,value,"AccountId",'a',account);
    return 0;
}

static BPPProbeCode SdkAccountCandidate(NSData *key) {
    Object *identifier = Get(AccountSession(), "get_AccountId");
    if (!UnityIsClass(identifier, "Int64")) return 0;
    int64_t value = *(const int64_t *)unity.object_unbox(identifier);
    if (value <= 0) return 0;
    NSString *text = [NSString stringWithFormat:@"%lld", (long long)value];
    return BPPProbeAlias(key, 'a', text.UTF8String, text.length);
}

static BPPProbeCode ProfileCandidate(NSData *key) {
    return SdkAccountCandidate(key) ?: ReadProfile(key, NULL);
}

static NSString *LiveAccount(void) {
    if (![NSThread isMainThread] || !BindUnity() || !unity.class_is_inited ||
        !unity.field_get_value_object || !unity.class_value_size || !unity.object_unbox) return nil;
    NSString *account = nil;
    Object *identifier = Get(AccountSession(), "get_AccountId");
    if (UnityIsClass(identifier, "Int64")) {
        int64_t value = *(const int64_t *)unity.object_unbox(identifier);
        if (value > 0) {
            BPPDebugLog(@"account", @"source=sdk present=1");
            return [NSString stringWithFormat:@"%lld", (long long)value];
        }
    }
    ReadProfile(nil,&account);
    if ([account isEqual:@"00000000-0000-0000-0000-000000000000"]) account = nil;
    BPPDebugLog(@"account", account.length ? @"source=legacy present=1" : @"source=none present=0");
    return account;
}

static NSString *TrimmedAuthText(NSString *value) {
    if (!value) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length ? trimmed : nil;
}

static NSString *ManagedAuthFlavor(Object *value) {
    if (!value) return nil;
    NSString *text = UnityManagedString(value) ?: UnityEnumName(value);
    if (!text) {
        const MethodInfo *toString = Method(FindClass("System", "Object"), "ToString", 0);
        if (toString)
            text = UnityManagedString(Call(unity.object_get_virtual_method(value, toString), value, NULL, NULL));
    }
    return TrimmedAuthText(text);
}

static NSDictionary *LiveGameAuth(void) {
    if (![NSThread isMainThread] || !BindUnity()) return nil;
    NSString *sdkToken = TrimmedAuthText(UnityManagedString(Get(AccountSession(), "get_AccessToken")));
    if (sdkToken) return @{@"token":sdkToken, @"provider":@"sdk"};
    Object *inst = UnityStaticGetter(FindClass("TheBazaar", "GameInstance"), "get_Instance");
    if (!inst) return nil;
    Object *provider = Get(inst, "get_AccessTokenProvider")
        ?: Get(inst, "get__accessTokenProvider")
        ?: UnityFieldObject(inst, "_accessTokenProvider")
        ?: UnityFieldObject(inst, "<AccessTokenProvider>k__BackingField");
    if (!provider) return nil;
    Object *tokenObj = Get(provider, "get_AccessToken")
        ?: UnityFieldObject(provider, "AccessToken")
        ?: UnityFieldObject(provider, "<AccessToken>k__BackingField")
        ?: UnityFieldObject(provider, "_accessToken");
    NSString *token = TrimmedAuthText(UnityManagedString(tokenObj));
    if (!token) return nil;
    ClassInfo *dataProvider = FindClass("Core.Data.Providers", "DataProvider");
    if (!dataProvider) return nil;
    NSString *platform = TrimmedAuthText(UnityManagedString(UnityStaticGetter(dataProvider, "GetPlatform")));
    NSString *flavor = ManagedAuthFlavor(UnityStaticGetter(dataProvider, "GetClientFlavor"));
    if (!platform || !flavor) return nil;
    return @{@"token": token, @"platform": platform, @"flavor": flavor};
}

void BPPHistoryTick(GameFrameSnapshot *frame) {
    static dispatch_once_t startup;
    dispatch_once(&startup, ^{
        [BPPEndOfRunScreenshot cleanOnStartup];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                StopSettlementShot(BPPShotLeft);
            }];
    });
    if (frame.isLowFreq && UIApplication.sharedApplication.applicationState == UIApplicationStateActive)
        BPPHistorySyncAccount();
    if (NativeReplayPlaybackActive()) {
        StopSettlementShot(BPPShotLeft);
        RecordHistory(frame, YES);
        NRPlaybackTick(frame);
        return;
    }
    static BOOL wasSpectating;
    BOOL spectating = UnityIsKind(frame.appState, FindClass("TheBazaar", "StartTournamentSpectateAppState")) ||
        UnityUnboxBool(Get(UnityService("Networking", "TournamentSpectatorService"), "get_IsSpectating"));
    if (spectating != wasSpectating) {
        wasSpectating = spectating;
        BPPDebugLog(@"spectate", spectating ? @"enter" : @"exit");
    }
    if (spectating) {
        StopSettlementShot(BPPShotLeft);
        bundleFields = nil;
        NRObserve(frame, YES);
        return;
    }
    if (settlement.waitingShot) {
        if (!frame.endOfRun || frame.isReplay || !historyHandle || !frame.run ||
            unity.gchandle_get_target(historyHandle) != frame.run ||
            UIApplication.sharedApplication.applicationState != UIApplicationStateActive)
            StopSettlementShot(BPPShotLeft);
        else if (atomic_load(&sharingRevoked)) StopSettlementShot(BPPShotDisabled);
        else [settlement.shot observe:frame];
    }
    RecordHistory(frame, NO);
    if (!frame.isLowFreq) return;
    BOOL foreground = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL inRun = frame.settingsInRun || frame.clockInRun || frame.role || frame.combat ||
                 frame.endOfRun || frame.isReplay || frame.changing || !frame.settingsAnchorAvailable;
    BOOL isPtr = NO;
    if (foreground && !inRun) {
        // 13629 returns Bazaar.ServerEnvironment (including Ptr). Older clients expose flavor.
        Object *environment = UnityStaticGetter(FindClass("TheBazaar","Config"),"GetSdkEnvironment");
        NSString *channel = UnityIsKind(environment,FindClass("Bazaar","ServerEnvironment"))
            ? UnityEnumName(environment) : nil;
        if (!channel.length) {
            ClassInfo *provider = FindClass("Core.Data.Providers","DataProvider");
            channel = ManagedAuthFlavor(UnityStaticGetter(provider,"GetClientFlavor"));
        }
        isPtr = [channel.lowercaseString containsString:@"ptr"];
    }
    dispatch_async(BPPHistoryQueue(), ^{
        [Uploader() tickAt:(int64_t)NSDate.date.timeIntervalSince1970
                     inRun:inRun foreground:foreground isPtr:isPtr];
    });
    if (!foreground) return;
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
    dispatch_async(BPPHistoryQueue(), ^{
        if (key == probe.key && ![probe record:sample now:now]) [probe stop:now];
        NSData *active = probe.key;
        dispatch_async(dispatch_get_main_queue(), ^{
            samplingBusy = NO;
            if (samplingKey == key && key != active) samplingKey = nil;
        });
    });
}
