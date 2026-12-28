#import "DiagnosticExport.h"
#include <assert.h>
#include <stdint.h>
#include <sys/time.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

static uint32_t Read16(const uint8_t *p) {
    return p[0] | (p[1] << 8);
}

static uint32_t Read32(const uint8_t *p) {
    return Read16(p) | (Read16(p + 2) << 16);
}

static NSString *Path(NSString *cache, NSDictionary *result) {
    return [BPPDiagnosticDirectory(cache) stringByAppendingPathComponent:[result objectForKey:@"filename"]];
}

// Walk the directory independently and validate every stored payload and local offset.
static NSDictionary *Extract(NSString *cache, NSDictionary *result) {
    assert([[result objectForKey:@"ok"] boolValue]);
    NSData *zip = [NSData dataWithContentsOfFile:Path(cache, result)];
    assert(zip.length > 22 && zip.length == [[result objectForKey:@"bytes"] unsignedIntegerValue]);
    unsigned char digest[32];
#ifdef __APPLE__
    CC_SHA256(zip.bytes, (CC_LONG)zip.length, digest);
#else
    SHA256(zip.bytes, zip.length, digest);
#endif
    NSMutableString *suffix = [NSMutableString string];
    for (int i = 0; i < 4; i++) [suffix appendFormat:@"%02x", digest[i]];
    assert([suffix isEqual:[result objectForKey:@"sha8"]]);
    NSString *ending = [NSString stringWithFormat:@"-%@.zip", suffix];
    assert([[result objectForKey:@"filename"] hasSuffix:ending]);

    const uint8_t *start = zip.bytes, *end = start + zip.length - 22;
    assert(Read32(end) == 0x06054b50 && Read16(end + 20) == 0);
    assert(Read32(end + 16) + Read32(end + 12) == zip.length - 22);
    const uint8_t *central = start + Read32(end + 16), *local = start, *first = central;
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    for (unsigned i = 0; i < Read16(end + 10); i++) {
        assert(end - central >= 46 && Read32(central) == 0x02014b50);
        assert(local - start == Read32(central + 42) && first - local >= 30);
        assert(Read32(local) == 0x04034b50 && Read16(local + 6) == 0x800 && Read16(local + 8) == 0);
        assert(!memcmp(central + 6, local + 4, 26));
        unsigned len = Read16(local + 26), size = Read32(local + 18);
        assert(size == Read32(local + 22) && !Read16(local + 28));
        assert(end - central >= 46 + len && first - local >= 30LL + len + size);
        assert(!memcmp(central + 46, local + 30, len));
        NSString *name = [[NSString alloc] initWithBytes:local + 30 length:len encoding:NSUTF8StringEncoding];
        local += 30 + len;
        assert(crc32(0, local, size) == Read32(central + 16));
        [entries setObject:[NSData dataWithBytes:local length:size] forKey:name];
        local += size;
        central += 46 + len;
    }
    assert(local == first && central == end && entries.count == Read16(end + 8));
    return entries;
}

static NSString *Summary(NSDictionary *entries) {
    return [[NSString alloc] initWithData:[entries objectForKey:@"summary.txt"] encoding:NSUTF8StringEncoding];
}

static void TestShareLifecycle(void) {
    BPPDiagnosticSession *session = [BPPDiagnosticSession new];
    NSString *sha = nil;
    assert([session phaseResetFeedback:NO sha8:&sha] == BPPDiagnosticIdle && !sha);
    NSUInteger first = [session begin];
    assert(first && ![session begin]);
    // A request to present is not success. Reopening must not clear an active lock.
    assert([session phaseResetFeedback:YES sha8:&sha] == BPPDiagnosticPacking && !sha);
    [session finish:first];
    [session presented:first sha8:@"aaaaaaaa"];
    assert([session phaseResetFeedback:NO sha8:&sha] == BPPDiagnosticFailed && !sha);
    assert([session phaseResetFeedback:YES sha8:NULL] == BPPDiagnosticIdle);

    NSUInteger stalled = [session begin];
    assert(stalled);
    [session timeoutPacking:stalled];
    assert([session phaseResetFeedback:NO sha8:NULL] == BPPDiagnosticFailed);
    NSUInteger next = [session begin];
    assert(next && next != stalled);
    [session timeoutPacking:stalled]; // A stale timer must not fail the retry.
    [session presented:first sha8:@"bbbbbbbb"];
    assert([session phaseResetFeedback:NO sha8:&sha] == BPPDiagnosticPacking && !sha);
    [session presented:next sha8:@"00abc123"];
    [session finish:first];
    [session timeoutPacking:next]; // The sheet can stay open beyond five seconds.
    assert(![session begin]);
    assert([session phaseResetFeedback:YES sha8:&sha] == BPPDiagnosticSharing && [sha isEqual:@"00abc123"]);
    [session finish:next]; // includes cancellation
    [session finish:next];
    [session timeoutPacking:next];
    assert([session phaseResetFeedback:NO sha8:&sha] == BPPDiagnosticExported && [sha isEqual:@"00abc123"]);
    assert([session phaseResetFeedback:YES sha8:&sha] == BPPDiagnosticIdle && !sha);
    assert([session begin]);
}

int main(void) {
    @autoreleasepool {
        TestShareLifecycle();
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *cache = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *directory = BPPDiagnosticDirectory(cache);
        NSString *log = [cache stringByAppendingPathComponent:@"BPPDebug.log"];
        NSString *prev = [cache stringByAppendingPathComponent:@"BPPDebug.prev.log"];
        assert([fm createDirectoryAtPath:cache withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSDictionary *unsafe = @{@"pluginVersion":@"../accountId", @"BPP_BUILD_MARKER":@"Bearer",
            @"CFBundleVersion":@"https://x/?token=SECRET", @"hw.machine":@"playerName",
            @"iOS":@"Authorization", @"fpsMode":@"SECRET", @"other":@"SECRET",
            @"storeVersion":@"1.2\nSECRET", @"supportedMaxVersion":@"player_name", @"versionAdvice":@"Bearer",
            @"latestPluginVersion":@"0.9.2\nSECRET", @"pluginAdvice":@"accessToken",
            @"hookReplay":@"accessToken", @"hookRunMsg":@"account_id", @"hookTooltipDock":@"Authorization",
            @"hookTooltipFade":@"../SECRET", @"memWarnings":@"SECRET", @"prevPeakMB":@"SECRET",
            @"prevInBackground":@"SECRET"};
        NSDictionary *result = BPPDiagnosticExport(cache, BPPDiagnosticSnapshot(cache, NO, YES), unsafe);
        NSDictionary *entries = Extract(cache, result);
        assert(entries.count == 1 && ![[result objectForKey:@"hasLogs"] boolValue]);
        assert([[result objectForKey:@"filename"] hasPrefix:@"BPPDiag-vunknown-"]);
        NSString *summary = Summary(entries);
        assert([summary containsString:@"logEnabled=0"] && [summary containsString:@"BPPDebug.log exists=0"]);
        for (NSString *key in @[@"storeVersion", @"supportedMaxVersion", @"versionAdvice", @"hookReplay",
                                @"hookRunMsg", @"hookTooltipDock", @"hookTooltipFade", @"memWarnings", @"prevPeakMB",
                                @"prevInBackground", @"latestPluginVersion", @"pluginAdvice"])
            assert([summary containsString:[key stringByAppendingString:@"=unknown\n"]]);
        for (NSString *word in @[@"accountid", @"bearer", @"token", @"authorization", @"playername", @"?", @"secret"])
            assert(![summary.lowercaseString containsString:word]);
        assert([[NSData data] writeToFile:log atomically:YES]);
        entries = Extract(cache, BPPDiagnosticExport(cache, BPPDiagnosticSnapshot(cache, NO, YES), @{}));
        assert(entries.count == 1 && [Summary(entries) containsString:@"BPPDebug.log exists=1 bytes=0 truncated=0"]);

        // Foreground interruption, background interruption and explicit termination.
        for (NSArray *flags in @[@[@0, @0], @[@0, @1], @[@1, @1]]) {
            NSNumber *clean = [flags objectAtIndex:0], *background = [flags objectAtIndex:1];
            NSDictionary *state = @{@"prevSessionClean":clean, @"prevInBackground":background};
            NSString *text = Summary(Extract(cache, BPPDiagnosticExport(cache, BPPDiagnosticSnapshot(cache, NO, YES), state)));
            NSString *expected = [NSString stringWithFormat:@"prevSessionClean=%@\nprevInBackground=%@\n", clean, background];
            assert([text containsString:expected]);
        }

        NSMutableData *large = [NSMutableData dataWithLength:512 * 1024 + 7];
        memset(large.mutableBytes, 'a', large.length);
        memcpy((char *)large.mutableBytes + large.length - 4, "tail", 4);
        assert([large writeToFile:log atomically:YES]);
        NSData *before = [@"轮转日志\n" dataUsingEncoding:NSUTF8StringEncoding];
        assert([before writeToFile:prev atomically:YES]);
        NSDictionary *status = BPPDiagnosticSnapshot(cache, YES, NO);
        assert(status.count == 4 && [[status objectForKey:@"logBytes"] unsignedLongValue] == large.length);
        assert([[status objectForKey:@"prevLogBytes"] unsignedLongValue] == before.length);
        NSDictionary *snapshot = BPPDiagnosticSnapshot(cache, YES, YES);
        assert([before writeToFile:log atomically:YES]); // snapshot survives subsequent writes
        NSDictionary *fields = @{@"pluginVersion":@"1.2.3", @"BPP_BUILD_MARKER":@"bpp-ios-ci",
            @"hw.machine":@"iPhone15,2", @"historyRuns":@42, @"pending":@7,
            @"storeVersion":@"1.0.16", @"supportedMaxVersion":@"1.0.15", @"versionAdvice":@"wait-plugin",
            @"latestPluginVersion":@"1.2.4", @"pluginAdvice":@"update-available",
            @"hookReplay":@"ok", @"hookRunMsg":@"degraded-unsupported", @"hookTooltipDock":@"pending",
            @"hookTooltipFade":@"degraded-guard", @"prevSessionClean":@0, @"prevInBackground":@1, @"prevMemWarnings":@2,
            @"prevWebResets":@1, @"prevPeakMB":@987, @"memWarnings":@3, @"webResets":@4, @"footprintMB":@654};
        result = BPPDiagnosticExport(cache, snapshot, fields);
        entries = Extract(cache, result);
        assert([[result objectForKey:@"filename"] hasPrefix:@"BPPDiag-v1.2.3-"]);
        assert([[result objectForKey:@"hasLogs"] boolValue] && [[result objectForKey:@"logEnabled"] boolValue]);
        assert(entries.count == 3 && [[entries objectForKey:@"BPPDebug.prev.log"] isEqual:before]);
        assert([[entries objectForKey:@"BPPDebug.log"] isEqual:[large subdataWithRange:NSMakeRange(7, 524288)]]);
        summary = Summary(entries);
        for (NSString *item in @[@"historyRuns=42", @"pending=7", @"hw.machine=iPhone15,2", @"BPP_BUILD_MARKER=bpp-ios-ci",
                                @"storeVersion=1.0.16", @"supportedMaxVersion=1.0.15", @"versionAdvice=wait-plugin",
                                @"latestPluginVersion=1.2.4", @"pluginAdvice=update-available",
                                @"hookReplay=ok", @"hookRunMsg=degraded-unsupported", @"hookTooltipDock=pending",
                                @"hookTooltipFade=degraded-guard", @"prevSessionClean=0", @"prevInBackground=1", @"prevMemWarnings=2",
                                @"prevWebResets=1", @"prevPeakMB=987", @"memWarnings=3", @"webResets=4", @"footprintMB=654",
                                @"bytes=524295 truncated=1", @"utc=", @"Z\nlocal="])
            assert([summary containsString:item]);
        NSString *sample = [NSProcessInfo.processInfo.environment objectForKey:@"BPP_DIAGNOSTIC_SAMPLE"];
        if (sample) assert([fm copyItemAtPath:Path(cache, result) toPath:sample error:NULL]);

        for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:NULL])
            assert([fm removeItemAtPath:[directory stringByAppendingPathComponent:name] error:NULL]);
        NSString *old = [directory stringByAppendingPathComponent:@"old.zip"];
        assert([before writeToFile:old atomically:YES]);
        struct timeval times[2] = {{1, 0}, {1, 0}};
        assert(!utimes(old.fileSystemRepresentation, times));
        assert([before writeToFile:[directory stringByAppendingPathComponent:@"keep.txt"] atomically:YES]);
        snapshot = BPPDiagnosticSnapshot(cache, NO, YES);
        result = BPPDiagnosticExport(cache, snapshot, fields);
        assert(![fm fileExistsAtPath:old] && [[result objectForKey:@"hasLogs"] boolValue]);
        for (int i = 0; i < 5; i++) {
            NSString *name = [NSString stringWithFormat:@"%d.zip", i];
            assert([before writeToFile:[directory stringByAppendingPathComponent:name] atomically:YES]);
        }
        result = BPPDiagnosticExport(cache, snapshot, @{});
        NSArray *files = [fm contentsOfDirectoryAtPath:directory error:NULL];
        assert(files.count == 4 && [files containsObject:@"keep.txt"] && [fm fileExistsAtPath:Path(cache, result)]);
        assert(![[BPPDiagnosticExport(log, snapshot, fields) objectForKey:@"ok"] boolValue]);
        assert(![[BPPDiagnosticExport(cache, nil, fields) objectForKey:@"ok"] boolValue]);
        assert([fm removeItemAtPath:cache error:NULL]);
    }
    return 0;
}
