#import "HistoryArchive.h"
#import "HistoryStore.h"
#include <limits.h>
#include <ctype.h>
#include <string.h>

static id DecodeHistory(char *json) {
    if (!json) return nil;
    NSData *data = [NSData dataWithBytesNoCopy:json length:strlen(json) freeWhenDone:NO];
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    sqlite3_free(json);
    return result;
}

static NSString *HistoryFilterHero(NSString *hero) {
    return [hero isEqualToString:@"Hero8"] ? @"TheDragons" : hero;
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
        name = HistoryFilterHero(name);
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

static NSDictionary *RunSummary(sqlite3 *db, NSString *key) {
    sqlite3_stmt *s = NULL;
    NSDictionary *summary = nil;
    if (sqlite3_prepare_v2(db, "SELECT summary FROM runs_v2 WHERE id=?", -1, &s, NULL) == SQLITE_OK &&
        sqlite3_bind_text(s, 1, key.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
        sqlite3_step(s) == SQLITE_ROW) {
        NSData *data = [Column(s, 0) dataUsingEncoding:NSUTF8StringEncoding];
        if (data) summary = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    }
    if (sqlite3_finalize(s) != SQLITE_OK || ![summary isKindOfClass:NSDictionary.class] ||
        ![[summary objectForKey:@"id"] isEqual:key]) return nil;
    return summary;
}

static BOOL AddFavorite(sqlite3 *db, NSString *key, int index) {
    NSDictionary *summary = RunSummary(db, key);
    if (!summary) return NO;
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

// Only the archive supplies game values. The web view identifies a card in the
// unsorted capture and echoes the identity it saw, including the sample time.
static BOOL IntegerInRange(NSNumber *n, int64_t min, int64_t max) {
    return [n isKindOfClass:NSNumber.class] && strcmp(n.objCType, @encode(BOOL)) != 0 && strcmp(n.objCType, "c") != 0 &&
        n.longLongValue >= min && n.longLongValue <= max && [n isEqual:@(n.longLongValue)];
}

NSArray *BPPHistorySocketFlags(NSDictionary *effects, NSNumber *slot, NSString *size) {
    int span = [size isEqual:@"Small"] ? 1 : [size isEqual:@"Medium"] ? 2 : [size isEqual:@"Large"] ? 3 : 0;
    if (!effects.count || !span || !IntegerInRange(slot, 0, 10 - span)) return nil;
    NSMutableOrderedSet *flags = [NSMutableOrderedSet orderedSet];
    for (int i = 0; i < span; ++i) {
        id names = [effects objectForKey:@(slot.intValue + i)];
        if ([names isKindOfClass:NSString.class]) names = @[names];
        for (NSString *name in names)
            if ([name isEqual:@"Heated"] || [name isEqual:@"Chilled"]) [flags addObject:name];
    }
    return flags.count ? flags.array : nil;
}

static NSDictionary *Map(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

NSDictionary *BPPHistoryReplayOpening(const char *path, NSString *run, NSString *battle) {
    if (!path || !run.length || !battle.length) return nil;
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return nil;
    }
    NSString *hero = [RunSummary(db, run) objectForKey:@"hero"];
    NSArray *rows = [Map(DecodeHistory(BPPHistoryDetail(db, run.UTF8String))) objectForKey:@"battles"];
    NSDictionary *match = nil;
    if ([rows isKindOfClass:NSArray.class]) {
        for (id row in rows) {
            if (![battle isEqual:[Map(row) objectForKey:@"id"]]) continue;
            if (match) { sqlite3_close(db); return nil; }
            match = row;
        }
    }
    if (!match) {
        sqlite3_stmt *statement = NULL;
        if (sqlite3_prepare_v2(db, "SELECT battle,hero FROM favorites WHERE run=?", -1, &statement, NULL) == SQLITE_OK &&
            sqlite3_bind_text(statement, 1, run.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK) {
            int step;
            while ((step = sqlite3_step(statement)) == SQLITE_ROW) {
                NSData *data = [Column(statement, 0) dataUsingEncoding:NSUTF8StringEncoding];
                id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
                if (![battle isEqual:[Map(value) objectForKey:@"id"]]) continue;
                if (match) { match = nil; break; }
                match = value;
                hero = Column(statement, 1);
            }
            if (step != SQLITE_DONE) match = nil;
        }
        if (sqlite3_finalize(statement) != SQLITE_OK) match = nil;
    }
    sqlite3_close(db);
    if (!match) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"player", @"opponent"]) {
        NSDictionary *side = [key isEqual:@"player"] ? match : Map([match objectForKey:key]);
        NSMutableDictionary *sample = [NSMutableDictionary dictionaryWithDictionary:@{
            @"cards": Map([side objectForKey:@"cards"]) ?: @{},
            @"attributes": Map([side objectForKey:@"attributes"]) ?: @{}
        }];
        if ([key isEqual:@"player"]) {
            if ([hero isKindOfClass:NSString.class]) [sample setObject:hero forKey:@"hero"];
        } else {
            for (NSString *field in @[@"hero", @"name", @"rank"]) {
                id value = [side objectForKey:field];
                if ([value isKindOfClass:NSString.class]) [sample setObject:value forKey:field];
            }
        }
        [result setObject:sample forKey:key];
    }
    return result;
}

static BOOL EnumToken(NSString *value) {
    if (![value isKindOfClass:NSString.class] || !value.length || value.length > 128) return NO;
    const char *s = value.UTF8String;
    return s && strlen(s) == value.length && !isdigit((unsigned char)*s) &&
        strspn(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") == value.length;
}

static BOOL ValidTooltipCard(NSDictionary *card) {
    NSString *identifier = [card objectForKey:@"id"];
    if (![identifier isKindOfClass:NSString.class] || identifier.length != 36 ||
        ![[NSUUID alloc] initWithUUIDString:identifier]) return NO;
    if (![@[@"Gold", @"Diamond", @"Legendary", @"Bronze", @"Silver"] containsObject:[card objectForKey:@"tier"]])
        return NO;
    NSString *enchantment = [card objectForKey:@"enchantment"];
    if ([[card objectForKey:@"type"] isEqual:@"Item"]) {
        if (![@[@"Small", @"Medium", @"Large"] containsObject:[card objectForKey:@"size"]] ||
            (enchantment && !EnumToken(enchantment))) return NO;
    } else if (enchantment) return NO;
    NSDictionary *values = Map([card objectForKey:@"attributes"]);
    if (!values || values.count > 512) return NO;
    for (NSString *key in values)
        if (!EnumToken(key) || !IntegerInRange([values objectForKey:key], INT32_MIN, INT32_MAX)) return NO;
    for (NSString *key in @[@"tags", @"hiddenTags"]) {
        NSArray *tags = [card objectForKey:key];
        if (tags && (![tags isKindOfClass:NSArray.class] || tags.count > 256)) return NO;
        for (NSString *tag in tags) if (!EnumToken(tag)) return NO;
    }
    return YES;
}

static NSDictionary *TooltipCard(sqlite3 *db, NSString *run, NSDictionary *q) {
    NSNumber *index = [q objectForKey:@"index"], *position = [q objectForKey:@"position"];
    NSString *zone = [q objectForKey:@"zone"], *side = [q objectForKey:@"side"];
    NSString *source = [q objectForKey:@"source"], *frame = [q objectForKey:@"frame"];
    NSString *instance = [q objectForKey:@"instance"], *battleID = [q objectForKey:@"battle"];
    NSNumber *time = [q objectForKey:@"time"];
    if (q.count != 12 || !IntegerInRange(index, 0, INT_MAX) || !IntegerInRange(position, 0, INT_MAX) ||
        !IntegerInRange(time, 1, 9007199254740991LL) ||
        ![instance isKindOfClass:NSString.class] || !instance.length ||
        ![battleID isKindOfClass:NSString.class] ||
        (![zone isEqual:@"board"] && ![zone isEqual:@"skills"]) ||
        (![side isEqual:@"player"] && ![side isEqual:@"opponent"]) ||
        (![frame isEqual:@"opening"] && ![frame isEqual:@"duringCombat"])) return nil;

    NSDictionary *battle = nil;
    if ([source isEqual:@"favorite"]) {
        sqlite3_stmt *s = NULL;
        if (sqlite3_prepare_v2(db, "SELECT battle FROM favorites WHERE run=? AND idx=?", -1, &s, NULL) == SQLITE_OK &&
            sqlite3_bind_text(s, 1, run.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
            sqlite3_bind_int(s, 2, index.intValue) == SQLITE_OK && sqlite3_step(s) == SQLITE_ROW) {
            NSData *data = [NSData dataWithBytes:sqlite3_column_blob(s, 0) length:sqlite3_column_bytes(s, 0)];
            battle = Map([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]);
        }
        if (sqlite3_finalize(s) != SQLITE_OK) return nil;
    } else if ([source isEqual:@"run"]) {
        NSDictionary *detail = Map(DecodeHistory(BPPHistoryDetail(db, run.UTF8String)));
        NSArray *all = [detail objectForKey:@"battles"];
        if (![all isKindOfClass:NSArray.class]) return nil;
        if (!all.count && !index.intValue && !battleID.length && [frame isEqual:@"opening"])
            battle = Map([detail objectForKey:@"latest"]);
        else if (index.unsignedIntegerValue < all.count && battleID.length)
            battle = Map([all objectAtIndex:index.unsignedIntegerValue]);
    }
    if (!battle || ![battleID isEqual:([battle objectForKey:@"id"] ?: @"")]) return nil;
    NSDictionary *sample = [frame isEqual:@"opening"] ? battle : Map([battle objectForKey:frame]);
    if (![time isEqual:[sample objectForKey:@"time"]]) return nil;
    if ([side isEqual:@"opponent"]) sample = Map([sample objectForKey:side]);
    NSArray *cards = [Map([sample objectForKey:@"cards"]) objectForKey:zone];
    if (![cards isKindOfClass:NSArray.class] || position.unsignedIntegerValue >= cards.count) return nil;
    NSDictionary *card = Map([cards objectAtIndex:position.unsignedIntegerValue]);
    NSString *type = [zone isEqual:@"board"] ? @"Item" : @"Skill";
    if (![[card objectForKey:@"type"] isEqual:type] || ![instance isEqual:[card objectForKey:@"instanceId"]] ||
        ![[card objectForKey:@"id"] isEqual:[q objectForKey:@"template"]] || !ValidTooltipCard(card)) return nil;

    // Only project onto the temporary view. Keep raw diagnostics and stored JSON unchanged.
    NSArray *flags = [card objectForKey:@"socketEffects"];
    if (!flags) return card;
    if (![type isEqual:@"Item"] || ![flags isKindOfClass:NSArray.class] || flags.count > 2) return nil;
    NSMutableDictionary *values = [[card objectForKey:@"attributes"] mutableCopy];
    for (NSString *flag in flags) {
        if (![flag isEqual:@"Heated"] && ![flag isEqual:@"Chilled"]) return nil;
        if ([[values objectForKey:flag] intValue] <= 0) [values setObject:@1 forKey:flag];
    }
    NSMutableDictionary *projected = [card mutableCopy];
    [projected setObject:values forKey:@"attributes"];
    return projected;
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
    if ([action isEqual:@"tooltip"]) return valid ? TooltipCard(db, key, request) : nil;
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
        NSUInteger index = [_heroes indexOfObject:HistoryFilterHero(hero)];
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
