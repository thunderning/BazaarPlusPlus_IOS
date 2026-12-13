#import "HistoryArchive.h"
#import "HistoryStore.h"
#include <limits.h>
#include <string.h>

static id DecodeHistory(char *json) {
    if (!json) return nil;
    NSData *data = [NSData dataWithBytesNoCopy:json length:strlen(json) freeWhenDone:NO];
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    sqlite3_free(json);
    return result;
}

// The statement owns the UTF-8 buffer until the callback returns. Retain only
// distinct hero names. An absent hero still belongs in the unfiltered archive.
static int HeroKey(void *context, const char *runID, const char *summary, int bytes) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytesNoCopy:(void *)summary length:bytes freeWhenDone:NO];
        id row = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![row isKindOfClass:NSDictionary.class]) return -1;
        if (![[row objectForKey:@"id"] isEqual:[NSString stringWithUTF8String:runID]]) return -1;
        NSString *name = [row objectForKey:@"hero"];
        if (![name isKindOfClass:NSString.class] || !name.length) return 0;
        NSMutableOrderedSet *names = (__bridge NSMutableOrderedSet *)context;
        [names addObject:name];
        return (int)[names indexOfObject:name] + 1;
    }
}

// The connection is serialized. Source arrays are append-only, so (run, index)
// identifies even 0.5.7 battles without UUIDs across later checkpoints.
static BOOL Change(sqlite3 *db, const char *sql, NSString *run, int index, NSString *text, NSString *hero) {
    sqlite3_stmt *s = NULL;
    BOOL ok = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, run.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
        sqlite3_bind_int(s, 2, index) == SQLITE_OK &&
        (!text || sqlite3_bind_text(s, 3, text.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK) &&
        (!hero || (sqlite3_bind_text(s, 4, hero.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
                   sqlite3_bind_int64(s, 5, (int64_t)(NSDate.date.timeIntervalSince1970 * 1000)) == SQLITE_OK)) &&
        sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1;
    return sqlite3_finalize(s) == SQLITE_OK && ok;
}

static NSString *Column(sqlite3_stmt *s, int column) {
    const char *text = (const char *)sqlite3_column_text(s, column);
    return text ? [NSString stringWithUTF8String:text] : nil;
}

static NSDictionary *Favorites(sqlite3 *db, int start, int size) {
    sqlite3_stmt *s = NULL;
    if (sqlite3_prepare_v2(db, "SELECT count(*) FROM favorites", -1, &s, NULL) != SQLITE_OK) return nil;
    int64_t total = sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int64(s, 0) : -1;
    if (sqlite3_finalize(s) != SQLITE_OK || total < 0) return nil;
    const char *sql = "SELECT run,idx,hero,battle,note,added FROM favorites "
                      "ORDER BY added DESC,run DESC,idx DESC LIMIT ? OFFSET ?";
    NSMutableArray *rows = [NSMutableArray array];
    BOOL ok = sqlite3_prepare_v2(db, sql, -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_int(s, 1, size) == SQLITE_OK && sqlite3_bind_int(s, 2, start) == SQLITE_OK;
    int rc = SQLITE_ERROR;
    while (ok && (rc = sqlite3_step(s)) == SQLITE_ROW) {
        NSString *run = Column(s, 0), *hero = Column(s, 2), *note = Column(s, 4);
        NSData *data = [Column(s, 3) dataUsingEncoding:NSUTF8StringEncoding];
        id battle = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (!run || !hero || !note || ![battle isKindOfClass:NSDictionary.class]) break;
        [rows addObject:@{@"id": run, @"index": @(sqlite3_column_int(s, 1)), @"hero": hero,
                          @"battle": battle, @"note": note, @"added": @(sqlite3_column_int64(s, 5))}];
    }
    return sqlite3_finalize(s) == SQLITE_OK && rc == SQLITE_DONE
        ? @{@"runs": rows, @"total": @(total), @"heroes": @[]} : nil;
}

static NSDictionary *Marks(sqlite3 *db, NSString *run) {
    sqlite3_stmt *s = NULL;
    NSMutableDictionary *marks = [NSMutableDictionary dictionary];
    BOOL ok = sqlite3_prepare_v2(db, "SELECT idx,note FROM favorites WHERE run=?", -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, run.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK;
    int rc = SQLITE_ERROR;
    while (ok && (rc = sqlite3_step(s)) == SQLITE_ROW) {
        NSString *note = Column(s, 1);
        if (!note) break;
        [marks setObject:note forKey:@(sqlite3_column_int(s, 0))];
    }
    return sqlite3_finalize(s) == SQLITE_OK && rc == SQLITE_DONE ? marks : nil;
}

static BOOL AddFavorite(sqlite3 *db, NSString *key, int index) {
    sqlite3_stmt *s = NULL;
    NSDictionary *summary = nil;
    if (sqlite3_prepare_v2(db, "SELECT summary FROM runs_v2 WHERE id=?", -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, key.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_ROW) {
        NSData *data = [Column(s, 0) dataUsingEncoding:NSUTF8StringEncoding];
        if (data) summary = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    }
    if (sqlite3_finalize(s) != SQLITE_OK || ![summary isKindOfClass:NSDictionary.class] ||
        ![[summary objectForKey:@"id"] isEqual:key]) return NO;
    NSString *hero = [summary objectForKey:@"hero"];
    NSDictionary *detail = DecodeHistory(BPPHistoryDetail(db, key.UTF8String));
    if (![detail isKindOfClass:NSDictionary.class]) return NO;
    NSArray *all = [detail objectForKey:@"battles"];
    if (![all isKindOfClass:NSArray.class] || (NSUInteger)index >= all.count) return NO;
    id battle = [all objectAtIndex:index];
    if (![battle isKindOfClass:NSDictionary.class]) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:battle options:0 error:NULL];
    NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    return json && Change(db, "INSERT INTO favorites(run,idx,battle,hero,added) VALUES(?,?,?,?,?)",
                          key, index, json, [hero isKindOfClass:NSString.class] ? hero : @"");
}

@implementation BPPHistoryArchive

- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db {
    return [self page:request database:db currentRun:nil];
}

- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db currentRun:(NSString *)current {
    NSString *action = [request objectForKey:@"action"];
    if (!db) return nil;
    NSString *key = [request objectForKey:@"id"];
    BOOL valid = [key isKindOfClass:NSString.class] && key.length == 36 && [[NSUUID alloc] initWithUUIDString:key];
    if ([action isEqual:@"delete"]) {
        if (!valid || [key isEqual:current]) return nil;
        sqlite3_stmt *s = NULL;
        BOOL ok = sqlite3_prepare_v2(db, "DELETE FROM runs_v2 WHERE id=?", -1, &s, NULL) == SQLITE_OK &&
            sqlite3_bind_text(s, 1, key.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
            sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1;
        return sqlite3_finalize(s) == SQLITE_OK && ok ? @{} : nil;
    }
    if ([action isEqual:@"favorite"] || [action isEqual:@"remove"] || [action isEqual:@"note"]) {
        NSNumber *index = [request objectForKey:@"index"];
        if (!valid || ![index isKindOfClass:NSNumber.class] || index.intValue < 0 ||
            ![index isEqual:@(index.intValue)]) return nil;
        if ([action isEqual:@"remove"])
            return Change(db, "DELETE FROM favorites WHERE run=? AND idx=?", key, index.intValue, nil, nil) ? @{} : nil;
        if ([action isEqual:@"note"]) {
            NSString *note = [request objectForKey:@"note"];
            if (![note isKindOfClass:NSString.class]) return nil;
            note = [[note stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (note.length > 500 || !note.UTF8String ||
                strlen(note.UTF8String) != [note lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return nil;
            return Change(db, "UPDATE favorites SET note=?3 WHERE run=?1 AND idx=?2",
                          key, index.intValue, note, nil) ? @{@"note": note} : nil;
        }
        return AddFavorite(db, key, index.intValue) ? @{} : nil;
    }
    NSNumber *start = [request objectForKey:@"offset"], *size = [request objectForKey:@"limit"];
    if (![start isKindOfClass:NSNumber.class] || ![size isKindOfClass:NSNumber.class] ||
        start.integerValue < 0 || start.integerValue > INT_MAX ||
        size.integerValue < 1 || size.integerValue > 100) return nil;

    if ([action isEqual:@"favorites"]) return Favorites(db, start.intValue, size.intValue);
    if ([action isEqual:@"list"]) {
        NSString *hero = [request objectForKey:@"hero"];
        if (![hero isKindOfClass:NSString.class]) return nil;
        if ([[request objectForKey:@"refresh"] isEqual:@(YES)]) {
            NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSet];
            if (!BPPHistoryStartArchive(db, HeroKey, (__bridge void *)names)) return nil;
            _heroes = [names copy];
        }
        if (!_heroes) return nil;
        NSUInteger index = [_heroes indexOfObject:hero];
        if (hero.length && index == NSNotFound)
            return @{@"runs": @[], @"heroes": _heroes.array, @"total": @0};
        int64_t total = 0;
        int filter = hero.length ? (int)index + 1 : 0;
        NSArray *rows = DecodeHistory(BPPHistoryPage(db, filter, start.intValue, size.intValue, &total));
        if (![rows isKindOfClass:NSArray.class]) return nil;
        NSMutableArray *visible = [NSMutableArray array];
        for (NSDictionary *row in rows) {
            if (![row isKindOfClass:NSDictionary.class]) return nil;
            NSString *run = [row objectForKey:@"id"];
            if (![run isKindOfClass:NSString.class]) return nil;
            NSDictionary *marks = Marks(db, run);
            if (!marks) return nil;
            NSMutableDictionary *item = [row mutableCopy];
            [item setObject:@(marks.count > 0) forKey:@"favorite"];
            [item setObject:@([current isEqual:run]) forKey:@"current"];
            [visible addObject:item];
        }
        return @{@"runs": visible, @"heroes": _heroes.array, @"total": @(total)};
    }

    if (![action isEqual:@"detail"] || !valid) return nil;
    NSDictionary *marks = Marks(db, key);
    if (!marks) return nil;
    // Both formats append battles in capture order within one JSON document.
    NSDictionary *detail = DecodeHistory(BPPHistoryDetail(db, key.UTF8String));
    if (![detail isKindOfClass:NSDictionary.class]) return nil;
    NSArray *all = [detail objectForKey:@"battles"] ?: @[];
    if (![all isKindOfClass:NSArray.class]) return nil;
    NSMutableArray *page = [NSMutableArray array];
    for (NSInteger i = (NSInteger)all.count - 1 - start.integerValue;
         i >= 0 && page.count < size.unsignedIntegerValue; --i) {
        id battle = [all objectAtIndex:i];
        if (![battle isKindOfClass:NSDictionary.class]) return nil;
        NSMutableDictionary *row = [battle mutableCopy];
        NSString *note = [marks objectForKey:@(i)];
        [row setObject:@(i) forKey:@"index"];
        [row setObject:@(note != nil) forKey:@"favorite"];
        [row setObject:note ?: @"" forKey:@"note"];
        [page addObject:row];
    }
    return @{@"total": @(all.count), @"battles": page,
             @"latest": all.count ? @{} : [detail objectForKey:@"latest"] ?: @{}};
}
@end

NSDictionary *BPPHistoryRestore(sqlite3 *db, BPPHistoryLink *link, NSString *hero,
                                int day, int wins, int losses) {
    char *row, *head, *body;
    int match = BPPHistoryFind(db, link, &row, &head, &body);
    if (match <= 0) return match == 0 ? @{} : nil;
    NSString *key = [NSString stringWithUTF8String:row];
    sqlite3_free(row);
    NSDictionary *summary = DecodeHistory(head), *detail = DecodeHistory(body);
    if (![summary isKindOfClass:NSDictionary.class] || ![detail isKindOfClass:NSDictionary.class] ||
        ![[summary objectForKey:@"id"] isEqual:key] || ![[summary objectForKey:@"hero"] isEqual:hero] ||
        ![[summary objectForKey:@"finished"] isEqual:@(NO)] ||
        ![[detail objectForKey:@"schema"] isEqual:@2]) return nil;
    for (NSString *field in @[@"firstSeen", @"time", @"day", @"wins", @"losses", @"count"]) {
        NSNumber *value = [summary objectForKey:field];
        if (![value isKindOfClass:NSNumber.class] || value.longLongValue < 0) return nil;
    }
    if ([[summary objectForKey:@"day"] longLongValue] > day ||
        [[summary objectForKey:@"wins"] longLongValue] > wins ||
        [[summary objectForKey:@"losses"] longLongValue] > losses) return nil;
    NSArray *battles = [detail objectForKey:@"battles"];
    NSDictionary *latest = [detail objectForKey:@"latest"];
    if (![latest isKindOfClass:NSDictionary.class] ||
        ([latest objectForKey:@"cards"] && ![[latest objectForKey:@"cards"] isKindOfClass:NSDictionary.class]) ||
        ![battles isKindOfClass:NSArray.class] || ![[summary objectForKey:@"count"] isEqual:@(battles.count)])
        return nil;
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *battle in battles) {
        if (![battle isKindOfClass:NSDictionary.class]) return nil;
        NSString *identifier = [battle objectForKey:@"id"];
        if (![identifier isKindOfClass:NSString.class] || !identifier.length || [seen containsObject:identifier] ||
            ![[battle objectForKey:@"day"] isKindOfClass:NSNumber.class]) return nil;
        [seen addObject:identifier];
    }
    return @{@"summary": summary, @"latest": latest, @"battles": battles};
}
