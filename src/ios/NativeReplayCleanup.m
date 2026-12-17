#import "NativeReplayCleanup.h"
#include <string.h>

static BOOL UUID(NSString *value) {
    return [value isKindOfClass:NSString.class] && value.length == 36 &&
        [[NSUUID alloc] initWithUUIDString:value] != nil;
}

static NSString *Column(sqlite3_stmt *statement, int index) {
    const char *value = (const char *)sqlite3_column_text(statement, index);
    return value ? [NSString stringWithUTF8String:value] : nil;
}

static NSInteger NewestFirst(id left, id right, void *context) {
    (void)context;
    NSComparisonResult date = [[right objectForKey:@"date"] compare:[left objectForKey:@"date"]];
    if (date != NSOrderedSame) return date;
    int order = strcmp([[right objectForKey:@"battle"] UTF8String], [[left objectForKey:@"battle"] UTF8String]);
    return order ?: strcmp([[right objectForKey:@"path"] UTF8String], [[left objectForKey:@"path"] UTF8String]);
}

static BOOL Prune(sqlite3 *db, NSString *root, BOOL clear, NSString *unfavoritedRun) {
    NSFileManager *files = NSFileManager.defaultManager;
    if (!root || !db || !sqlite3_get_autocommit(db)) return NO;
    if (![files fileExistsAtPath:root]) return YES;

    NSMutableDictionary *protected = [NSMutableDictionary dictionary];
    NSMutableSet *unreadableFavorites = [NSMutableSet set];
    sqlite3_stmt *statement = NULL;
    int step;
    if (unfavoritedRun) {
        if (sqlite3_prepare_v2(db, "SELECT 1 FROM runs_v2 WHERE id=?", -1, &statement, NULL) != SQLITE_OK)
            return NO;
        step = sqlite3_bind_text(statement, 1, unfavoritedRun.UTF8String, -1, SQLITE_TRANSIENT);
        if (step == SQLITE_OK) step = sqlite3_step(statement);
        if (sqlite3_finalize(statement) != SQLITE_OK || (step != SQLITE_ROW && step != SQLITE_DONE)) return NO;
        if (step == SQLITE_ROW) unfavoritedRun = nil;
    }
    if (sqlite3_prepare_v2(db, "SELECT run,battle FROM favorites", -1, &statement, NULL) != SQLITE_OK) return NO;
    while ((step = sqlite3_step(statement)) == SQLITE_ROW) {
        NSString *run = Column(statement, 0);
        if (!UUID(run)) continue;
        NSData *data = [Column(statement, 1) dataUsingEncoding:NSUTF8StringEncoding];
        id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![value isKindOfClass:NSDictionary.class]) {
            [unreadableFavorites addObject:run];
            continue;
        }
        NSString *battle = [value objectForKey:@"id"];
        if (!UUID(battle)) continue;
        NSMutableSet *ids = [protected objectForKey:run];
        if (!ids) {
            ids = [NSMutableSet set];
            [protected setObject:ids forKey:run];
        }
        [ids addObject:battle];
    }
    if (sqlite3_finalize(statement) != SQLITE_OK || step != SQLITE_DONE) return NO;

    NSArray *dirs = [files contentsOfDirectoryAtPath:root error:NULL];
    if (!dirs) return NO;
    NSMutableArray *inventory = [NSMutableArray array];
    NSMutableArray *visited = [NSMutableArray array];
    BOOL ok = YES;
    for (NSString *run in dirs) {
        if (!UUID(run) || [unreadableFavorites containsObject:run]) continue;
        NSString *folder = [root stringByAppendingPathComponent:run];
        if (![[[files attributesOfItemAtPath:folder error:NULL] fileType] isEqual:NSFileTypeDirectory]) continue;
        NSSet *favorites = [protected objectForKey:run];
        BOOL discard = clear || [run isEqual:unfavoritedRun];
        if (discard && !favorites.count) {
            if (![files removeItemAtPath:folder error:NULL]) ok = NO;
            continue;
        }
        NSArray *names = [files contentsOfDirectoryAtPath:folder error:NULL];
        if (!names) { ok = NO; continue; }
        if (discard) [visited addObject:folder];
        for (NSString *name in names) {
            NSString *battle = name.stringByDeletingPathExtension.stringByDeletingPathExtension;
            if (![name hasSuffix:@".mpack.gz"] || !UUID(battle)) continue;
            NSString *path = [folder stringByAppendingPathComponent:name];
            NSDictionary *attrs = [files attributesOfItemAtPath:path error:NULL];
            if (![attrs.fileType isEqual:NSFileTypeRegular] || !attrs.fileModificationDate) continue;
            [inventory addObject:@{@"path":path, @"battle":battle, @"discard":@(discard),
                @"date":attrs.fileModificationDate, @"favorite":@([favorites containsObject:battle])}];
        }
    }
    [inventory sortUsingFunction:NewestFirst context:NULL];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-30 * 86400];
    NSUInteger rank = 0;
    for (NSDictionary *record in inventory) {
        BOOL favorite = [[record objectForKey:@"favorite"] boolValue];
        BOOL discard = [[record objectForKey:@"discard"] boolValue];
        if (!discard || favorite) {
            BOOL recent = rank++ < 200 || [[record objectForKey:@"date"] compare:cutoff] != NSOrderedAscending;
            if (favorite || recent) continue;
        }
        NSString *path = [record objectForKey:@"path"];
        if (![files removeItemAtPath:path error:NULL]) { ok = NO; continue; }
        NSString *sidecar = [path.stringByDeletingPathExtension.stringByDeletingPathExtension
            stringByAppendingPathExtension:@"json"];
        if ([files fileExistsAtPath:sidecar] && ![files removeItemAtPath:sidecar error:NULL]) ok = NO;
    }
    for (NSString *folder in visited) {
        NSArray *names = [files contentsOfDirectoryAtPath:folder error:NULL];
        if (names && !names.count && ![files removeItemAtPath:folder error:NULL]) ok = NO;
    }
    return ok;
}


BOOL NRPruneAt(sqlite3 *db, NSString *root) {
    return Prune(db,root,NO,nil);
}

BOOL NRClearAt(sqlite3 *db, NSString *root) {
    return Prune(db,root,YES,nil);
}

BOOL NRUnfavoriteAt(sqlite3 *db, NSString *root, NSString *run) {
    return Prune(db,root,NO,run);
}
