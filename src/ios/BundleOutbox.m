#import "BundleOutbox.h"
#import "BundleV6.h"
#include <stdio.h>
#include <unistd.h>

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
    NSMutableArray *entries = [NSMutableArray array];
    for (id row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || !ValidID([row objectForKey:@"bundle_id"]) ||
            !BPPBundleV6Identifier([row objectForKey:@"run_id"]) || !State([row objectForKey:@"state"]) ||
            ![[row objectForKey:@"updated_at_ms"] isKindOfClass:NSNumber.class] ||
            ![[row objectForKey:@"bytes"] isKindOfClass:NSNumber.class]) return nil;
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:row];
        for (NSString *key in @[@"attempts",@"next_due_at"]) {
            id value = [entry objectForKey:key];
            if (![value isKindOfClass:NSNumber.class] || [value longLongValue] < 0)
                [entry setObject:@0 forKey:key];
        }
        [entries addObject:entry];
    }
    return entries;
}

NSData *BPPBundleOutboxVerifiedData(NSString *root, NSDictionary *row, NSString **digest) {
    NSString *bid = [row objectForKey:@"bundle_id"];
    if (!ValidID(bid)) return nil;
    NSString *path = File(root,bid);
    NSUInteger size = [[NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL] fileSize];
    if (!size || size > 8388607 || size != [[row objectForKey:@"bytes"] unsignedIntegerValue]) return nil;
    NSData *bytes = [NSData dataWithContentsOfFile:path];
    NSDictionary *info = BPPBundleV6Inspect(bytes,NULL);
    for (NSString *key in @[@"bytes",@"sha256Hex",@"bundle_id",@"run_id"])
        if (![[info objectForKey:key] isEqual:[row objectForKey:key]]) return nil;
    if (digest) *digest = [info objectForKey:@"contentDigest"];
    return bytes;
}

NSData *BPPBundleOutboxRead(NSString *root, NSString *bid) {
    if (!ValidID(bid)) return nil;
    for (id row in BPPBundleOutboxEntries(root)) if ([[row objectForKey:@"bundle_id"] isEqual:bid]) {
        return BPPBundleOutboxVerifiedData(root,row,NULL);
    }
    return nil;
}

NSDictionary *BPPBundleOutboxSummary(NSString *root) {
    NSUInteger pending = 0, done = 0, failed = 0;
    for (NSDictionary *row in BPPBundleOutboxEntries(root)) {
        NSString *state = [row objectForKey:@"state"];
        if ([state isEqual:@"pending"]) pending++;
        else if ([state isEqual:@"sent"]) done++;
        else failed++;
    }
    return @{@"pending":@(pending), @"done":@(done), @"failed":@(failed)};
}

NSDictionary *BPPBundleOutboxNextDue(NSString *root, int64_t nowSec) {
    NSDictionary *first = nil;
    for (NSDictionary *row in BPPBundleOutboxEntries(root)) {
        if (![[row objectForKey:@"state"] isEqual:@"pending"]) continue;
        int64_t due = [[row objectForKey:@"next_due_at"] longLongValue];
        if (due <= nowSec && (!first || due < [[first objectForKey:@"next_due_at"] longLongValue]))
            first = row;
    }
    return first;
}

static BOOL Update(NSString *root, NSString *bid, NSString *state, int64_t due, NSString *reason) {
    if (!State(state)) return NO;
    NSMutableArray *rows = [BPPBundleOutboxEntries(root) mutableCopy];
    for (NSUInteger i = 0; i < rows.count; i++) {
        NSMutableDictionary *row = [[rows objectAtIndex:i] mutableCopy];
        if (![[row objectForKey:@"bundle_id"] isEqual:bid]) continue;
        [row setObject:state forKey:@"state"];
        if (due >= 0) {
            int64_t count = [[row objectForKey:@"attempts"] longLongValue];
            [row setObject:@(MIN(count, INT32_MAX-1) + 1) forKey:@"attempts"];
        }
        [row setObject:@(MAX(due,0)) forKey:@"next_due_at"];
        [row removeObjectForKey:@"last_error"];
        if (reason.length) [row setObject:[reason substringToIndex:MIN(reason.length,64u)] forKey:@"last_error"];
        [row setObject:@(Now()) forKey:@"updated_at_ms"];
        [rows replaceObjectAtIndex:i withObject:row];
        if (!Save(root,rows)) return NO;
        // A committed receipt survives interruptions during unlink. Clean retries the unlink.
        if ([state isEqual:@"sent"]) unlink(File(root,bid).fileSystemRepresentation);
        return YES;
    }
    return NO;
}

BOOL BPPBundleOutboxSetState(NSString *root, NSString *bid, NSString *state) {
    return Update(root,bid,state,-1,nil);
}
BOOL BPPBundleOutboxMarkSent(NSString *root, NSString *bid) {
    return Update(root,bid,@"sent",-1,nil);
}
BOOL BPPBundleOutboxMarkFailed(NSString *root, NSString *bid, NSString *reason) {
    return Update(root,bid,@"failed",-1,reason);
}
BOOL BPPBundleOutboxRecordRetry(NSString *root, NSString *bid, int64_t due, NSString *reason) {
    return Update(root,bid,@"pending",MAX(due,0),reason);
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
        if ([[row objectForKey:@"state"] isEqual:@"sent"]) {
            if (updated >= now - 7*Day) [keep addObject:row];
            continue;
        }
        if (updated <= now - (pending ? 14 : 7)*Day || ![fm fileExistsAtPath:file]) continue;
        total += [[row objectForKey:@"bytes"] unsignedIntegerValue];
        [keep addObject:row];
    }
    // Insertion order, evict terminal rows before pending ones.
    for (int pass = 0; pass < 2 && total > capacity; pass++) {
        for (id row in [NSArray arrayWithArray:keep]) {
            if (total <= capacity) break;
            if ([[row objectForKey:@"state"] isEqual:@"sent"]) continue;
            if (!pass && [[row objectForKey:@"state"] isEqual:@"pending"]) continue;
            total -= [[row objectForKey:@"bytes"] unsignedIntegerValue];
            [keep removeObject:row];
        }
    }
    if (keep.count != rows.count && !Save(root,keep)) return NO;
    for (id row in keep) if (![[row objectForKey:@"state"] isEqual:@"sent"])
        [files addObject:[row objectForKey:@"bundle_id"]];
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
    [row setObject:@0 forKey:@"attempts"];
    [row setObject:@0 forKey:@"next_due_at"];
    [row setObject:@(now) forKey:@"updated_at_ms"];
    [rows addObject:row];
    NSString *file = File(root,bid);
    if (!Atomic(file,data)) return NO;
    if (!Save(root,rows)) { [fm removeItemAtPath:file error:NULL]; return NO; }
    return BPPBundleOutboxClean(root,now,limit);
}
