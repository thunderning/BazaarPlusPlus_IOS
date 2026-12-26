#import "BundleUploader.h"
#import "BundleOutbox.h"
#import "BundleV6.h"
#include <assert.h>
#ifndef __APPLE__
#include <Block.h>
#endif

static NSString *root;
static NSInteger http, retry;
static id response;
static NSUInteger calls, cancelled;
static BOOL hold;
static BPPBundleReply delayed;
static NSData *JSON(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
}
static NSDictionary *First(void) { return [BPPBundleOutboxEntries(root) firstObject]; }
static int64_t Value(NSString *key) { return [[First() objectForKey:key] longLongValue]; }
static NSString *Path(NSDictionary *row) {
    return [root stringByAppendingPathComponent:[[row objectForKey:@"bundle_id"] stringByAppendingString:@".bundle"]];
}
static NSData *Build(NSString *run) {
    return BPPBundleV6Build(@{@"serverRunId":run,@"playerAccountId":@"42",@"playerDisplayName":@"Player",
        @"hero":@"Vanessa",@"mode":@"Ranked",@"firstSeen":@1700000000000LL,@"time":@1700000100000LL,
        @"day":@5,@"hour":@6,@"wins":@4,@"losses":@1,@"bundlerVersion":@"1.0"},@[],nil,NULL);
}
static void Reset(int count) {
    [NSFileManager.defaultManager removeItemAtPath:root error:NULL];
    calls = cancelled = retry = 0;
    hold = NO;
    http = 201;
    response = nil;
    for (int i = 0; i < count; i++)
        assert(BPPBundleOutboxPut(root,Build([NSString stringWithFormat:@"run-%d",i]),NULL));
}

static BPPBundleUploader *Pump(void) {
    return [[BPPBundleUploader alloc] initWithRoot:root version:@" 1.2/3 +x\r\n: " now:100
        transport:^BPPBundleCancel(NSURLRequest *request, BPPBundleReply reply) {
            calls++;
            assert([request.URL.absoluteString isEqual:@"https://mod-api-v6.bazaarplusplus.com/bundles"]);
            assert([request.HTTPMethod isEqual:@"POST"] && !request.HTTPShouldHandleCookies);
            assert(request.timeoutInterval == 120 && ![request valueForHTTPHeaderField:@"Authorization"]);
            assert([[request valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/x-bpp-bundle-v6"]);
            assert([[request valueForHTTPHeaderField:@"Content-Length"] isEqual:@(request.HTTPBody.length).stringValue]);
            assert([[request valueForHTTPHeaderField:@"User-Agent"] isEqual:@"BazaarPlusPlus/1.2-3-+x--- (ios) BundleUpload/1.2-3-+x---"]);
            NSDictionary *info = BPPBundleV6Inspect(request.HTTPBody,NULL);
            NSString *digest = [request valueForHTTPHeaderField:@"Content-Digest"];
            assert([digest isEqual:[info objectForKey:@"contentDigest"]] && [digest hasPrefix:@"sha-256=:"] && [digest hasSuffix:@":"]);
            if (hold) {
#ifdef __APPLE__
                delayed = reply;
#else
                delayed = Block_copy(reply);
#endif
                return ^{ cancelled++; };
            }
            NSMutableDictionary *receipt = [NSMutableDictionary dictionaryWithDictionary:info];
            [receipt setObject:http == 201 ? @"stored" : @"duplicate" forKey:@"outcome"];
            if ([response isKindOfClass:NSDictionary.class]) [receipt addEntriesFromDictionary:response];
            NSData *data = [response isKindOfClass:NSData.class] ? response : JSON(receipt);
            NSError *error = http < 0 ? [NSError errorWithDomain:NSURLErrorDomain code:http userInfo:nil] : nil;
            reply(error ? 201 : http,data,error,retry);
            return nil;
        }];
}
static void Tick(BPPBundleUploader *p, int64_t now) {
    [p tickAt:now inRun:NO foreground:YES isPtr:NO];
}
static void Start(BPPBundleUploader *p) { p.enabled = YES; Tick(p,120); }
static void Expect(BPPBundleUploader *p, int pending, int done, int failed, BOOL sending) {
    NSDictionary *expected = @{@"pending":@(pending),@"done":@(done),@"failed":@(failed),@"sending":@(sending)};
    if (![p.status isEqual:expected])
        NSLog(@"http=%ld calls=%lu status=%@ expected=%@ reason=%@",(long)http,(unsigned long)calls,p.status,expected,[First() objectForKey:@"last_error"]);
    assert([p.status isEqual:expected]);
}
static void Classifications(void) {
    for (NSNumber *status in @[@200,@201,@409]) {
        Reset(1);
        http = status.integerValue;
        if (http == 409) response = @{@"error":@{@"code":@"run_already_bundled"}};
        BPPBundleUploader *p = Pump();
        Start(p);
        Expect(p,0,1,0,NO);
        assert(calls == 1 && ![NSFileManager.defaultManager fileExistsAtPath:Path(First())]);
        assert(BPPBundleOutboxPut(root,Build(@"run-0"),NULL));
        int64_t end = Value(@"updated_at_ms")+7*86400000LL;
        assert(BPPBundleOutboxClean(root,end,0));
        Tick(p,300);
        Expect(p,0,1,0,NO);
        assert(calls == 1 && BPPBundleOutboxClean(root,end+1,0) && !First());
    }
    for (NSNumber *status in @[@400,@411,@413,@415,@422,@409,@403]) {
        Reset(2);
        http = status.integerValue;
        response = http == 409 ? @{@"error":@{@"code":@"bundle_id_conflict"}} :
                   @{@"error":@{@"retryable":(http == 403 ? @(NO) : @(YES))}};
        BPPBundleUploader *p = Pump();
        Start(p);
        Expect(p,0,0,2,NO);
        assert(calls == 2 && [First() objectForKey:@"last_error"]);
    }
    for (NSArray *test in @[
        @[@200,@{@"outcome":@"stored"}], @[@201,@{@"outcome":@"duplicate"}],
        @[@200,@{@"bundle_id":@"other"}], @[@201,@{@"run_id":@"other"}],
        @[@201,[@"{" dataUsingEncoding:NSUTF8StringEncoding]], @[@200,JSON(@[])],
        @[@409,@{@"code":@"run_already_bundled"}], @[@409,@{@"code":@"bundle_id_conflict"}],
        @[@409,@{@"error":@{@"code":@"other"}}], @[@302,@{}], @[@204,@{}],
        @[@401,@{@"error":@{@"retryable":@(YES)}}], @[@403,@{@"retryable":@(NO)}],
        @[@403,@{@"error":@{@"retryable":@0}}], @[@403,@{@"error":@{@"retryable":@"false"}}], @[@403,@{@"error":[NSNull null]}]]) {
        Reset(2);
        http = [[test firstObject] integerValue];
        response = [test lastObject];
        BPPBundleUploader *p = Pump();
        Start(p);
        Expect(p,2,0,0,NO);
        assert(calls == 2 && Value(@"attempts") == 1 && Value(@"next_due_at") == 300);
        Tick(p,300);
        assert(calls == 4 && Value(@"attempts") == 2 && Value(@"next_due_at") == 660);
    }
    for (NSNumber *status in @[@408,@429,@500,@503,@599,@0,@(NSURLErrorTimedOut),@(NSURLErrorNotConnectedToInternet)]) {
        Reset(3);
        http = status.integerValue;
        response = @{@"error":@{@"retryable":@(NO)}};
        BPPBundleUploader *p = Pump();
        Start(p);
        Expect(p,3,0,0,NO);
        Tick(p,299);
        assert(calls == 1 && Value(@"attempts") == 1);
        Tick(p,300);
        Tick(p,659);
        assert(calls == 2);
        Tick(p,660);
        assert(calls == 3);
    }
}

static void PowerResume(void) {
    Reset(4);
    BPPBundleUploader *p = Pump();
    Start(p); // Batch exhausted at 120. The next regular poll is at 300.
    assert(calls == 3);
    BPPBundleSetPowerDeferred(YES);
    Tick(p,121);
    Expect(p,1,3,0,NO);
    BPPBundleSetPowerDeferred(NO);
    Tick(p,122);
    assert(calls == 4);
    Expect(p,0,4,0,NO);

    Reset(4);
    p = Pump();
    Start(p);
    BPPBundleSetPowerDeferred(YES);
    Tick(p,121);
    BPPBundleSetPowerDeferred(NO);
    [p tickAt:122 inRun:NO foreground:NO isPtr:NO];
    [p tickAt:123 inRun:NO foreground:YES isPtr:YES];
    assert(calls == 3);
    Tick(p,124);
    assert(calls == 4);

    // A power transition must not clear endpoint backoff for the other due row.
    Reset(2);
    p = Pump();
    http = 429;
    retry = 550;
    Start(p);
    BPPBundleSetPowerDeferred(YES);
    Tick(p,300);
    BPPBundleSetPowerDeferred(NO);
    http = 201;
    Tick(p,301);
    Tick(p,669);
    assert(calls == 1);
    Tick(p,670);
    Expect(p,0,2,0,NO);
}

static void Schedule(void) {
    Reset(4);
    BPPBundleUploader *p = Pump();
    assert(!p.enabled);
    Tick(p,100);
    p.enabled = YES;
    Tick(p,119);
    [p tickAt:120 inRun:NO foreground:NO isPtr:NO];
    [p tickAt:121 inRun:NO foreground:YES isPtr:YES];
    [p tickAt:122 inRun:YES foreground:YES isPtr:NO];
    assert(!calls);
    BPPBundleSetPowerDeferred(YES);
    Tick(p,123);
    assert(!calls);
    Expect(p,4,0,0,NO);
    BPPBundleSetPowerDeferred(NO);
    Tick(p,123);
    Tick(p,302);
    assert(calls == 3);
    Tick(p,303);
    Expect(p,0,4,0,NO);

    Reset(2);
    p = Pump();
    retry = 550;
    http = 429;
    Start(p);
    Tick(p,669);
    assert(calls == 1 && Value(@"next_due_at") == 670);
    [p armAt:200];
    http = 201;
    Tick(p,200);
    Expect(p,1,1,0,NO);
    [p tickAt:669 inRun:YES foreground:YES isPtr:NO];
    Tick(p,670);
    Expect(p,0,2,0,NO);

    Reset(1);
    p = Pump();
    http = 503;
    retry = NSIntegerMax;
    Start(p);
    Tick(p,1919);
    assert(calls == 1 && Value(@"next_due_at") == 1920);
    Tick(p,1920);
    assert(calls == 2);
    Reset(1);
    p = Pump();
    http = 401;
    retry = 4000;
    Start(p);
    assert(Value(@"next_due_at") == 1920);

    Reset(2);
    p = Pump();
    hold = YES;
    Start(p);
    BPPBundleSetPowerDeferred(YES);
    Tick(p,500);
    assert(!cancelled);
    Expect(p,2,0,0,YES);
    BPPBundleSetPowerDeferred(NO);
    assert(calls == 1);
    p.enabled = NO;
    p.enabled = NO;
    Tick(p,501);
    Expect(p,2,0,0,NO);
    assert(cancelled == 1 && calls == 1);
    hold = NO;
    p.enabled = YES;
    [p armAt:502];
    Tick(p,502);
    delayed(400,nil,nil,0);
#ifndef __APPLE__
    Block_release(delayed);
#endif
    delayed = nil;
    Expect(p,0,2,0,NO);
}
static void Disk(void) {
    for (NSString *key in @[@"bytes",@"sha256Hex",@"run_id",@"bundle_id",@"missing",@"broken"]) {
        Reset(2);
        NSMutableArray *rows = [BPPBundleOutboxEntries(root) mutableCopy];
        NSMutableDictionary *row = [[rows firstObject] mutableCopy];
        NSString *file = Path(row);
        if ([key isEqual:@"missing"]) assert([NSFileManager.defaultManager removeItemAtPath:file error:NULL]);
        else if ([key isEqual:@"broken"]) {
            NSMutableData *data = [NSMutableData dataWithContentsOfFile:file];
            ((char *)data.mutableBytes)[data.length-1] ^= 1;
            assert([data writeToFile:file atomically:YES]);
        } else {
            if ([key isEqual:@"bundle_id"]) {
                [row setObject:BPPBundleV6ULID(1234) forKey:key];
                assert([NSFileManager.defaultManager moveItemAtPath:file toPath:Path(row) error:NULL]);
            } else [row setObject:[key isEqual:@"bytes"] ? (id)@1 : @"bad" forKey:key];
            [rows replaceObjectAtIndex:0 withObject:row];
            assert([JSON(rows) writeToFile:[root stringByAppendingPathComponent:@"outbox.json"] atomically:YES]);
        }
        BPPBundleUploader *p = Pump();
        Start(p);
        Expect(p,0,1,1,NO);
        assert(calls == 1);
    }
    Reset(1);
    NSMutableDictionary *old = [First() mutableCopy];
    [old removeObjectsForKeys:@[@"attempts",@"next_due_at",@"last_error"]];
    NSString *index = [root stringByAppendingPathComponent:@"outbox.json"];
    assert([JSON(@[old]) writeToFile:index atomically:YES]);
    assert([First() objectForKey:@"attempts"] && !Value(@"attempts") && BPPBundleOutboxNextDue(root,0));
    [old setObject:@(INT32_MAX) forKey:@"attempts"];
    assert([JSON(@[old]) writeToFile:index atomically:YES]);
    assert(BPPBundleOutboxRecordRetry(root,[old objectForKey:@"bundle_id"],999,@"busy"));
    assert(Value(@"attempts") == INT32_MAX && !BPPBundleOutboxNextDue(root,998));
    assert(BPPBundleOutboxNextDue(root,999));
    assert([NSFileManager.defaultManager removeItemAtPath:Path(old) error:NULL]);
    assert(BPPBundleOutboxClean(root,Value(@"updated_at_ms"),SIZE_MAX) && !First());
}
int main(void) {
    @autoreleasepool {
        root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        Classifications();
        PowerResume();
        Schedule();
        Disk();
        Reset(0);
    }
    return 0;
}
