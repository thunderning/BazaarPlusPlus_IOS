#import "GameCatalog.h"
#include <sqlite3.h>
#include <sys/stat.h>

static NSString *FileRevision(NSString *path) {
    struct stat info;
    if (stat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) return @"-";
    return [NSString stringWithFormat:@"%llu:%llu:%lld:%ld:%lld:%ld:%lld",
        (unsigned long long)info.st_dev, (unsigned long long)info.st_ino,
        (long long)info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec,
        (long long)info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec, (long long)info.st_size];
}

static NSArray<NSString *> *CacheRevision(NSString *directory) {
    NSMutableArray<NSString *> *revision = [NSMutableArray array];
    for (NSString *file in @[@"GameData.db", @"GameData.db-wal", @"GameData.db-journal", @"manifest.json",
                             @"translations/zh-CN.bytes", @"translations/zh-CN.bytes-wal",
                             @"translations/zh-CN.bytes-journal", @"translations/manifest.json"]) {
        [revision addObject:FileRevision([directory stringByAppendingPathComponent:file])];
    }
    return revision;
}

static NSArray<NSString *> *ArtworkRevision(NSString *documents) {
    NSString *directory = [documents stringByAppendingPathComponent:@"com.unity.addressables"];
    NSArray<NSString *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil];
    NSMutableArray<NSString *> *revisions = [NSMutableArray array];
    for (NSString *file in [files sortedArrayUsingSelector:@selector(compare:)]) {
        if ([file.pathExtension isEqual:@"hash"] || [file.pathExtension isEqual:@"bin"] ||
            [file.pathExtension isEqual:@"json"]) {
            [revisions addObject:file];
            [revisions addObject:FileRevision([directory stringByAppendingPathComponent:file])];
        }
    }
    return revisions;
}

static BOOL Query(NSString *path, const char *sql, BOOL (^consume)(sqlite3_stmt *)) {
    sqlite3 *db = NULL;
    sqlite3_stmt *statement = NULL;
    BOOL complete = NO;
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(db, 250);
        if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
            int step = SQLITE_OK;
            while ((step = sqlite3_step(statement)) == SQLITE_ROW) {
                @autoreleasepool {
                    if (!consume(statement)) break;
                }
            }
            complete = step == SQLITE_DONE;
        }
    }
    sqlite3_finalize(statement);
    sqlite3_close(db);
    return complete;
}

static NSString *ColumnText(sqlite3_stmt *statement, int index) {
    const unsigned char *value = sqlite3_column_text(statement, index);
    return value ? [[NSString alloc] initWithBytes:value length:(NSUInteger)sqlite3_column_bytes(statement, index)
                                          encoding:NSUTF8StringEncoding] : nil;
}

static NSDictionary *ReadTranslations(NSString *directory) {
    NSMutableDictionary *translations = [NSMutableDictionary dictionary];
    BOOL complete = Query([directory stringByAppendingPathComponent:@"translations/zh-CN.bytes"],
                          "SELECT hash, text FROM translation", ^BOOL(sqlite3_stmt *statement) {
        NSString *key = ColumnText(statement, 0);
        NSString *text = ColumnText(statement, 1);
        if (!key || !text) return NO;
        translations[key] = text;
        return YES;
    });
    return complete ? translations : nil;
}

static BOOL ReadRows(NSString *path, const char *sql, NSString *identityKey, Class identityType,
                     void (^consume)(NSDictionary *)) {
    return Query(path, sql, ^BOOL(sqlite3_stmt *statement) {
        const void *bytes = sqlite3_column_blob(statement, 0);
        int length = sqlite3_column_bytes(statement, 0);
        if (!bytes || length <= 0) return NO;
        id row = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)bytes length:(NSUInteger)length freeWhenDone:NO]
                                                 options:0 error:nil];
        if (![row isKindOfClass:NSDictionary.class] || ![row[identityKey] isKindOfClass:identityType]) return NO;
        consume(row);
        return YES;
    });
}

static NSData *ReadSnapshot(NSString *directory, BOOL hasTranslations, NSMutableDictionary *artKeys) {
    NSMutableArray *templates = [NSMutableArray array];
    NSString *dbPath = [directory stringByAppendingPathComponent:@"GameData.db"];
    NSArray *templateKeys = @[@"Id", @"$type", @"ArtKey", @"InternalName", @"Type", @"Size", @"StartingTier",
        @"SpawningEligibility", @"Heroes", @"Tags", @"HiddenTags", @"Quests", @"Localization", @"Tiers",
        @"Abilities", @"Auras", @"Enchantments"];
    __block NSUInteger count = 0;
    if (!ReadRows(dbPath, "SELECT Data FROM cards", @"Id", NSString.class, ^(NSDictionary *card) {
        id type = card[@"$type"];
        if ([type isEqual:@"TCardItem"] || [type isEqual:@"TCardSkill"]) {
            NSMutableDictionary *projection = [NSMutableDictionary dictionary];
            for (NSString *key in templateKeys) {
                if (card[key]) projection[key] = card[key];
            }
            [templates addObject:projection];
            id key = card[@"ArtKey"];
            if ([key isKindOfClass:NSString.class] && [key length] > 0 && [key length] <= 250 &&
                ![card[@"SpawningEligibility"] isEqual:@"Never"]) {
                artKeys[[card[@"Id"] lowercaseString]] = @[key, @([type isEqual:@"TCardSkill"])];
            }
            count++;
        } else if ([card[@"ArtKey"] isKindOfClass:NSString.class]) {
            id localization = card[@"Localization"];
            id title = [localization isKindOfClass:NSDictionary.class] ? localization[@"Title"] : nil;
            [templates addObject:@{@"Id": card[@"Id"], @"ArtKey": card[@"ArtKey"],
                                   @"InternalName": card[@"InternalName"] ?: @"",
                                   @"Localization": @{@"Title": title ?: NSNull.null}}];
        }
    }) || !count) return nil;

    NSDictionary *translations = hasTranslations ? ReadTranslations(directory) : @{};
    if (!translations) return nil;

    return [NSJSONSerialization dataWithJSONObject:@{@"templates": templates, @"translations": translations}
                                           options:NSJSONWritingSortedKeys error:nil];
}

static NSData *ReadEncounters(NSString *directory, BOOL hasTranslations) {
    NSString *path = [directory stringByAppendingPathComponent:@"GameData.db"];
    NSMutableArray *cards = [NSMutableArray array];
    NSMutableArray *modes = [NSMutableArray array];
    NSMutableArray *levelUps = [NSMutableArray array];
    NSArray *sourceKeys = @[@"Id", @"Type", @"InternalName", @"Localization", @"Heroes", @"Tags", @"HiddenTags"];
    NSArray *eventKeys = [sourceKeys arrayByAddingObjectsFromArray:@[@"SelectionContext", @"Abilities", @"Auras", @"Attributes", @"Size", @"StartingTier", @"Tiers"]];
    NSArray *packageKeys = [sourceKeys arrayByAddingObject:@"Abilities"];
    NSMutableSet *textKeys = [NSMutableSet set];
    if (!ReadRows(path, "SELECT Data FROM cards", @"Id", NSString.class, ^(NSDictionary *card) {
        NSMutableDictionary *projected = [NSMutableDictionary dictionary];
        NSString *type = card[@"Type"];
        NSArray *keys = sourceKeys;
        if ([type isEqual:@"Item"] || [type isEqual:@"Skill"] || [type isEqual:@"EventEncounter"] || [type isEqual:@"EncounterStep"]) keys = eventKeys;
        else if ([card[@"HiddenTags"] isKindOfClass:NSArray.class] && [card[@"HiddenTags"] containsObject:@"Package"])
            keys = packageKeys;
        for (NSString *key in keys) if (card[key]) projected[key] = card[key];
        if ([card[@"Enchantments"] isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *facets = [NSMutableDictionary dictionary];
            [card[@"Enchantments"] enumerateKeysAndObjectsUsingBlock:^(NSString *name, id enchantment, BOOL *stop) {
                if (![enchantment isKindOfClass:NSDictionary.class]) return;
                NSMutableDictionary *tags = [NSMutableDictionary dictionary];
                for (NSString *key in @[@"Tags", @"HiddenTags"])
                    if ([enchantment[key] isKindOfClass:NSArray.class]) tags[key] = enchantment[key];
                if (tags.count) facets[name] = tags;
            }];
            if (facets.count) projected[@"Enchantments"] = facets;
        }
        id localization = card[@"Localization"];
        if ([localization isKindOfClass:NSDictionary.class]) {
            NSMutableArray *lines = [NSMutableArray arrayWithArray:@[
                localization[@"Title"] ?: NSNull.null, localization[@"Description"] ?: NSNull.null]];
            if ([localization[@"Tooltips"] isKindOfClass:NSArray.class])
                for (id tooltip in localization[@"Tooltips"])
                    if ([tooltip isKindOfClass:NSDictionary.class] && tooltip[@"Content"]) [lines addObject:tooltip[@"Content"]];
            for (id text in lines) {
                id key = [text isKindOfClass:NSDictionary.class] ? text[@"Key"] : nil;
                if ([key isKindOfClass:NSString.class]) [textKeys addObject:key];
            }
        }
        [cards addObject:projected];
    }) || !cards.count) return nil;
    BOOL hasModes = ReadRows(path, "SELECT Data FROM game_modes", @"Id", NSString.class, ^(NSDictionary *mode) {
        [modes addObject:@{@"Id": mode[@"Id"], @"StandardPrices": mode[@"StandardPrices"] ?: NSNull.null, @"ItemSkillSpawnTierPercantagesByDay":
            mode[@"ItemSkillSpawnTierPercantagesByDay"] ?: NSNull.null}];
    });
    BOOL hasLevels = ReadRows(path, "SELECT Data FROM level_ups", @"Level", NSNumber.class, ^(NSDictionary *level) {
        [levelUps addObject:level];
    });
    NSDictionary *allTranslations = hasTranslations ? ReadTranslations(directory) : @{};
    NSMutableDictionary *translations = [NSMutableDictionary dictionary];
    for (NSString *key in textKeys) if (allTranslations[key]) translations[key] = allTranslations[key];
    return [NSJSONSerialization dataWithJSONObject:@{@"cards": cards, @"modes": hasModes ? modes : @[],
        @"levelUps": hasLevels ? levelUps : @[], @"translations": translations}
                                           options:0 error:nil];
}

@implementation GameCatalog {
    NSArray<NSString *> *_fileRevision;
    NSArray<NSString *> *_artworkRevision;
    NSData *_snapshot;
    NSDictionary<NSString *, NSArray *> *_artKeys;
    NSString *_revision;
    NSArray<NSString *> *_encounterFiles;
    NSData *_encounterSnapshot;
    NSString *_encounterRevision;
}

- (NSData *)encountersAfterRevision:(NSString *)revision currentRevision:(NSString **)currentRevision {
    @synchronized (self) {
        NSString *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                                   inDomains:NSUserDomainMask].firstObject.path;
        if (!documents) return nil;
        NSString *directory = [documents stringByAppendingPathComponent:@"prod/cache"];
        NSArray<NSString *> *before = CacheRevision(directory);
        if ([before[0] isEqual:@"-"] || ![before[2] isEqual:@"-"] || ![before[6] isEqual:@"-"]) return nil;
        if (!_encounterSnapshot || ![_encounterFiles isEqual:before]) {
            NSData *snapshot = ReadEncounters(directory, ![before[4] isEqual:@"-"]);
            if (!snapshot || ![before isEqual:CacheRevision(directory)]) return nil;
            _encounterFiles = before;
            _encounterSnapshot = snapshot;
            _encounterRevision = NSUUID.UUID.UUIDString;
        }
        *currentRevision = _encounterRevision;
        return [revision isEqual:_encounterRevision] ? nil : _encounterSnapshot;
    }
}

- (NSData *)snapshotAfterRevision:(NSString *)revision currentRevision:(NSString **)currentRevision {
    @synchronized (self) {
        NSString *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                                   inDomains:NSUserDomainMask].firstObject.path;
        if (!documents) return nil;
        NSString *directory = [documents stringByAppendingPathComponent:@"prod/cache"];
        NSArray<NSString *> *before = CacheRevision(directory);
        NSArray<NSString *> *artwork = ArtworkRevision(documents);
        if ([before[0] isEqual:@"-"]) return nil;
        if (_snapshot && [before[2] isEqual:@"-"] && [before[6] isEqual:@"-"] && [_fileRevision isEqual:before] &&
            [_artworkRevision isEqual:artwork]) {
            *currentRevision = _revision;
            return [revision isEqual:_revision] ? nil : _snapshot;
        }
        NSMutableDictionary *artKeys = [NSMutableDictionary dictionary];
        NSData *data = ReadSnapshot(directory, ![before[4] isEqual:@"-"], artKeys);
        if (!data || ![before isEqual:CacheRevision(directory)] || ![artwork isEqual:ArtworkRevision(documents)]) return nil;
        if (![_snapshot isEqual:data] || ![_artworkRevision isEqual:artwork]) {
            _revision = NSUUID.UUID.UUIDString;
            _snapshot = data;
            _artKeys = artKeys;
        }
        _fileRevision = before;
        _artworkRevision = artwork;
        *currentRevision = _revision;
        return [revision isEqual:_revision] ? nil : _snapshot;
    }
}

- (NSString *)artKeyForCard:(NSString *)cardID revision:(NSString *)revision skill:(BOOL *)skill {
    @synchronized (self) {
        if (![_revision isEqual:revision]) return nil;
        NSArray *entry = _artKeys[cardID.lowercaseString];
        if (!entry) return nil;
        *skill = [entry[1] boolValue];
        return entry[0];
    }
}

- (void)purgeCachedSnapshots {
    @synchronized (self) {
        _fileRevision = nil;
        _snapshot = nil;
        _encounterFiles = nil;
        _encounterSnapshot = nil;
    }
}
@end
