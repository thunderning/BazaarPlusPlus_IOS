#import "BundleOutbox.h"
#import "BundleV6.h"
#include <stdio.h>

static NSString *const Index = @"outbox.json";
static const int64_t Day = 86400000;
static int64_t Now(void) { return (int64_t)(NSDate.date.timeIntervalSince1970 * 1000); }

NSString *BPPBundleOutboxDirectory(void) {
    NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES) firstObject];
    return [support stringByAppendingPathComponent:@"BazaarPlusPlus/bundles"];
}

static BOOL ValidID(NSString *value) {
    return [value isKindOfClass:NSString.class] && value.length == 26 &&
        [value rangeOfString:@"^[0-7][0-9A-HJKMNP-TV-Z]{25}$" options:NSRegularExpressionSearch].length == 26;
}
static NSString *File(NSString *root, NSString *bid) {
    return [root stringByAppendingPathComponent:[bid stringByAppendingString:@".bundle"]];
}
static BOOL Atomic(NSString *file, NSData *bytes) {
    NSString *tmp = [file stringByAppendingString:@".tmp"];
    if (![bytes writeToFile:tmp atomically:NO]) return NO;
    if (!rename(tmp.fileSystemRepresentation,file.fileSystemRepresentation)) return YES;
    [NSFileManager.defaultManager removeItemAtPath:tmp error:NULL];
    return NO;
}
static BOOL Save(NSString *root, NSArray *rows) {
    return Atomic([root stringByAppendingPathComponent:Index],
                  [NSJSONSerialization dataWithJSONObject:rows options:0 error:NULL]);
}

static BOOL State(NSString *state) {
    return [@[@"pending",@"sent",@"failed",@"terminal"] containsObject:state];
}

NSArray *BPPBundleOutboxEntries(NSString *root) {
    if (!root.length) return nil;
    NSString *file = [root stringByAppendingPathComponent:Index];
    if (![NSFileManager.defaultManager fileExistsAtPath:file]) return @[];
    NSData *bytes = [NSData dataWithContentsOfFile:file];
    id rows = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL] : nil;
    if (![rows isKindOfClass:NSArray.class]) return nil;
    for (id row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || !ValidID([row objectForKey:@"bundle_id"]) ||
            !BPPBundleV6Identifier([row objectForKey:@"run_id"]) || !State([row objectForKey:@"state"]) ||
            ![[row objectForKey:@"updated_at_ms"] isKindOfClass:NSNumber.class] ||
            ![[row objectForKey:@"bytes"] isKindOfClass:NSNumber.class]) return nil;
    }
    return rows;
}

NSData *BPPBundleOutboxRead(NSString *root, NSString *bid) {
    if (!ValidID(bid)) return nil;
    for (id row in BPPBundleOutboxEntries(root)) if ([[row objectForKey:@"bundle_id"] isEqual:bid]) {
        NSData *bytes = [NSData dataWithContentsOfFile:File(root,bid)];
        NSDictionary *info = BPPBundleV6Inspect(bytes,NULL);
        return [[info objectForKey:@"sha256Hex"] isEqual:[row objectForKey:@"sha256Hex"]] &&
            [[info objectForKey:@"bundle_id"] isEqual:bid] &&
            [[info objectForKey:@"run_id"] isEqual:[row objectForKey:@"run_id"]] ? bytes : nil;
    }
    return nil;
}

BOOL BPPBundleOutboxSetState(NSString *root, NSString *bid, NSString *state) {
    if (!State(state)) return NO;
    NSMutableArray *rows = [BPPBundleOutboxEntries(root) mutableCopy];
    for (NSUInteger i = 0; i < rows.count; i++) {
        NSMutableDictionary *row = [[rows objectAtIndex:i] mutableCopy];
        if (![[row objectForKey:@"bundle_id"] isEqual:bid]) continue;
        [row setObject:state forKey:@"state"];
        [row setObject:@(Now()) forKey:@"updated_at_ms"];
        [rows replaceObjectAtIndex:i withObject:row];
        return Save(root,rows);
    }
    return NO;
}

BOOL BPPBundleOutboxClean(NSString *root, int64_t now, NSUInteger capacity) {
    NSArray *rows = BPPBundleOutboxEntries(root);
    if (!rows || now < 0) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *keep = [NSMutableArray array];
    NSMutableSet *files = [NSMutableSet set];
    NSUInteger total = 0;
    for (id row in rows) {
        NSString *file = File(root,[row objectForKey:@"bundle_id"]);
        BOOL pending = [[row objectForKey:@"state"] isEqual:@"pending"];
        int64_t updated = [[row objectForKey:@"updated_at_ms"] longLongValue];
        if (updated <= now - (pending ? 14 : 7)*Day || ![fm fileExistsAtPath:file]) continue;
        total += [[row objectForKey:@"bytes"] unsignedIntegerValue];
        [keep addObject:row];
    }
    // Insertion order, evict terminal rows before pending ones.
    for (int pass = 0; pass < 2 && total > capacity; pass++) {
        for (id row in [NSArray arrayWithArray:keep]) {
            if (total <= capacity) break;
            if (!pass && [[row objectForKey:@"state"] isEqual:@"pending"]) continue;
            total -= [[row objectForKey:@"bytes"] unsignedIntegerValue];
            [keep removeObject:row];
        }
    }
    if (keep.count != rows.count && !Save(root,keep)) return NO;
    for (id row in keep) [files addObject:[row objectForKey:@"bundle_id"]];
    // Reap interrupted writes only after committing the new index.
    for (NSString *name in [fm contentsOfDirectoryAtPath:root error:NULL]) {
        NSString *stem = name.stringByDeletingPathExtension;
        if ([name isEqual:@"outbox.json.tmp"] ||
            ([name hasSuffix:@".bundle.tmp"] && ValidID(stem.stringByDeletingPathExtension)) ||
            ([name hasSuffix:@".bundle"] && ValidID(stem) && ![files containsObject:stem])) {
            NSString *path = [root stringByAppendingPathComponent:name];
            BOOL directory = NO;
            if ([fm fileExistsAtPath:path isDirectory:&directory] && !directory &&
                ![fm removeItemAtPath:path error:NULL]) return NO;
        }
    }
    return YES;
}

BOOL BPPBundleOutboxPut(NSString *root, NSData *data, NSError **error) {
    NSDictionary *info = BPPBundleV6Inspect(data,error);
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!info || !root.length || ![fm createDirectoryAtPath:root withIntermediateDirectories:YES
        attributes:nil error:error]) return NO;
#ifdef __APPLE__
    if (![[NSURL fileURLWithPath:root] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:error]) return NO;
#endif
    const NSUInteger limit = 128*1024*1024;
    int64_t now = Now();
    if (!BPPBundleOutboxClean(root,now,limit)) return NO;
    NSMutableArray *rows = [BPPBundleOutboxEntries(root) mutableCopy];
    if (!rows) return NO;
    NSString *bid = [info objectForKey:@"bundle_id"];
    for (id row in rows) {
        if ([[row objectForKey:@"run_id"] isEqual:[info objectForKey:@"run_id"]]) return YES;
        if ([[row objectForKey:@"bundle_id"] isEqual:bid]) return NO;
    }
    NSMutableDictionary *row = [info mutableCopy];
    [row setObject:@"pending" forKey:@"state"];
    [row setObject:@(now) forKey:@"updated_at_ms"];
    [rows addObject:row];
    NSString *file = File(root,bid);
    if (!Atomic(file,data)) return NO;
    if (!Save(root,rows)) { [fm removeItemAtPath:file error:NULL]; return NO; }
    return BPPBundleOutboxClean(root,now,limit);
}
