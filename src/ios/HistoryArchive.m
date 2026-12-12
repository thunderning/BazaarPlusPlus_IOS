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

@implementation BPPHistoryArchive

- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db {
    NSString *action = [request objectForKey:@"action"];
    NSNumber *start = [request objectForKey:@"offset"], *size = [request objectForKey:@"limit"];
    if (!db || ![start isKindOfClass:NSNumber.class] || ![size isKindOfClass:NSNumber.class] ||
        start.integerValue < 0 || start.integerValue > INT_MAX ||
        size.integerValue < 1 || size.integerValue > 100) return nil;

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
        return rows ? @{@"runs": rows, @"heroes": _heroes.array, @"total": @(total)} : nil;
    }

    NSString *key = [request objectForKey:@"id"];
    if (![action isEqual:@"detail"] || ![key isKindOfClass:NSString.class] ||
        key.length != 36 || ![[NSUUID alloc] initWithUUIDString:key]) return nil;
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
        [page addObject:battle];
    }
    return @{@"total": @(all.count), @"battles": page,
             @"latest": all.count ? @{} : [detail objectForKey:@"latest"] ?: @{}};
}
@end
