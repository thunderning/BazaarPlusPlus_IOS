#import "BundleUploader.h"
#import "BundleOutbox.h"
#ifndef __APPLE__
#include <Block.h>
#endif

static BOOL powerDeferred;

void BPPBundleSetPowerDeferred(BOOL deferred) {
    __atomic_store_n(&powerDeferred, deferred, __ATOMIC_RELAXED);
}

static BOOL PowerDeferred(void) {
    return __atomic_load_n(&powerDeferred, __ATOMIC_RELAXED);
}

enum { Startup = 20, Poll = 180, Batch = 3, MaximumDelay = 1800 };

#if defined(__APPLE__) && !defined(BPP_UPLOAD_TEST)
#import "History.h"
#import "UnityRuntime.h"
static void LogUpload(NSString *message) { BPPDebugLog(@"bundle-upload",message); }

@interface BPPBundleRedirectGuard : NSObject <NSURLSessionTaskDelegate>
@end
@implementation BPPBundleRedirectGuard
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
 willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))complete {
    complete(nil);
}
@end

static NSInteger RetryAfter(NSHTTPURLResponse *response) {
    NSString *value = [response valueForHTTPHeaderField:@"Retry-After"];
    if (!value.length) return 0;
    if ([value rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound)
        return MIN(value.integerValue,MaximumDelay);
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    return (NSInteger)ceil([[formatter dateFromString:value] timeIntervalSinceNow]);
}

static BPPBundleCancel Send(NSURLRequest *request, BPPBundleReply reply) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.HTTPShouldSetCookies = NO;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.timeoutIntervalForResource = 120;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config
        delegate:[BPPBundleRedirectGuard new] delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *body, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
            NSInteger retry = RetryAfter(http);
            dispatch_async(BPPHistoryQueue(), ^{ reply(http.statusCode,body,error,retry); });
        }];
    [task resume];
    [session finishTasksAndInvalidate];
    return ^{ [task cancel]; };
}
#else
static void LogUpload(NSString *message) { (void)message; }
#endif

static NSString *Agent(NSString *version) {
    version = [version stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!version.length) version = @"0.0.0";
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"];
    NSMutableString *token = [NSMutableString string];
    for (NSUInteger i = 0; i < version.length; i++) {
        unichar c = [version characterAtIndex:i];
        [token appendFormat:@"%C",(unichar)([allowed characterIsMember:c] ? c : '-')];
    }
    return [NSString stringWithFormat:@"BazaarPlusPlus/%@ (ios) BundleUpload/%@",token,token];
}

static NSURLRequest *Request(NSData *data, NSString *digest, NSString *agent) {
    NSMutableURLRequest *post = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://mod-api-v6.bazaarplusplus.com/bundles"]];
    post.HTTPMethod = @"POST";
    post.HTTPShouldHandleCookies = NO;
    post.timeoutInterval = 120;
    post.HTTPBody = data;
    [post setValue:@"application/x-bpp-bundle-v6" forHTTPHeaderField:@"Content-Type"];
    [post setValue:@(data.length).stringValue forHTTPHeaderField:@"Content-Length"];
    [post setValue:digest forHTTPHeaderField:@"Content-Digest"];
    [post setValue:agent forHTTPHeaderField:@"User-Agent"];
    return post;
}

typedef enum { Sent, Failed, RetryRow, RetryQueue } Disposition;
static Disposition Classify(NSInteger status, NSData *data, NSDictionary *row, NSString **reason) {
    *reason = status ? [NSString stringWithFormat:@"http_%ld",(long)status] : @"network";
    if (!status || status == 408 || status == 429 || (status >= 500 && status < 600)) return RetryQueue;
    if (status == 400 || status == 411 || status == 413 || status == 415 || status == 422) return Failed;
    id body = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![body isKindOfClass:NSDictionary.class]) body = nil;
    if (status == 200 || status == 201) {
        NSString *expected = status == 201 ? @"stored" : @"duplicate";
        if ([[body objectForKey:@"outcome"] isEqual:expected] &&
            [[body objectForKey:@"bundle_id"] isEqual:[row objectForKey:@"bundle_id"]] &&
            [[body objectForKey:@"run_id"] isEqual:[row objectForKey:@"run_id"]]) {
            *reason = expected;
            return Sent;
        }
        *reason = @"invalid_success_receipt";
        return RetryRow;
    }
    id error = [body objectForKey:@"error"];
    if (![error isKindOfClass:NSDictionary.class]) return RetryRow;
    if (status == 409) {
        id code = [error objectForKey:@"code"];
        if ([code isEqual:@"run_already_bundled"]) { *reason = @"run_already_bundled"; return Sent; }
        if ([code isEqual:@"bundle_id_conflict"]) { *reason = @"bundle_id_conflict"; return Failed; }
        return RetryRow;
    }
    id retryable = [error objectForKey:@"retryable"];
    if ([retryable isKindOfClass:NSNumber.class] &&
        !strcmp([retryable objCType],[@(NO) objCType]) && ![retryable boolValue]) return Failed;
    return RetryRow;
}

static NSInteger BackoffDelay(NSUInteger failures, NSInteger retryAfter) {
    NSInteger delay = Poll << MIN(failures,4u);
    return MIN(MAX(delay,retryAfter),MaximumDelay);
}

@implementation BPPBundleUploader
@synthesize enabled = _enabled;
- (instancetype)initWithRoot:(NSString *)root version:(NSString *)version
                         now:(int64_t)now transport:(BPPBundleTransport)transport {
    if ((self = [super init])) {
        _root = [root copy];
        _agent = [Agent(version) copy];
        _next = now + Startup;
#if defined(__APPLE__) && !defined(BPP_UPLOAD_TEST)
        _transport = transport ?: ^BPPBundleCancel(NSURLRequest *request, BPPBundleReply reply) {
            return Send(request,reply);
        };
#elif defined(__APPLE__)
        _transport = transport;
#else
        if (transport) _transport = Block_copy(transport);
#endif
    }
    return self;
}

- (void)clearCancel {
#ifndef __APPLE__
    if (_cancel) Block_release(_cancel);
#endif
    _cancel = nil;
}
#ifndef __APPLE__
- (void)dealloc {
    [self clearCancel];
    if (_transport) Block_release(_transport);
    [_root release];
    [_agent release];
    [super dealloc];
}
#endif

- (void)setEnabled:(BOOL)enabled {
    _enabled = enabled;
    if (enabled) return;
    _powerDeferred = NO;
    _remaining = 0;
    _generation++;
    _sending = NO;
    if (_cancel) {
        LogUpload(@"cancel=disabled");
        _cancel();
        [self clearCancel];
    }
}

- (void)armAt:(int64_t)now {
    _failures = 0;
    _next = now;
}

- (NSDictionary *)status {
    NSMutableDictionary *status = [NSMutableDictionary dictionaryWithDictionary:BPPBundleOutboxSummary(_root)];
    [status setObject:@(_sending) forKey:@"sending"];
    return status;
}

- (void)finish:(NSDictionary *)row status:(NSInteger)status data:(NSData *)data retryAfter:(NSInteger)retry {
    NSString *bid = [row objectForKey:@"bundle_id"];
    NSString *reason = nil;
    Disposition result = Classify(status,data,row,&reason);
    LogUpload([NSString stringWithFormat:@"http=%ld outcome=%@",(long)status,reason]);
    BOOL saved;
    if (result == Sent) {
        _failures = 0;
        saved = BPPBundleOutboxMarkSent(_root,bid);
    } else if (result == Failed) {
        saved = BPPBundleOutboxMarkFailed(_root,bid,reason);
    } else {
        NSInteger delay = BackoffDelay([[row objectForKey:@"attempts"] unsignedIntegerValue],retry);
        if (result == RetryQueue) {
            NSInteger quiet = BackoffDelay(_failures,retry);
            _failures = MIN(_failures+1,4u);
            _next = _now + quiet;
            _remaining = 0;
            LogUpload([NSString stringWithFormat:@"backoff=%lds",(long)quiet]);
            // Endpoint backoff is shared. Only Retry-After survives a restart or arm.
            delay = MIN(MAX(retry,0),MaximumDelay);
        }
        saved = BPPBundleOutboxRecordRetry(_root,bid,_now+delay,reason);
    }
    if (!saved) {
        LogUpload(@"abort=index");
        _remaining = 0;
    }
}

- (void)tickAt:(int64_t)now inRun:(BOOL)inRun foreground:(BOOL)foreground isPtr:(BOOL)isPtr {
    _now = now;
    if (_inRun && !inRun) [self armAt:now];
    _inRun = inRun;
    if (isPtr && !_ptr && _enabled) LogUpload(@"skip=ptr");
    _ptr = isPtr;
    if (!_enabled || !_transport) return;
    if (PowerDeferred()) {
        _powerDeferred = YES;
        return;
    }
    if (inRun || !foreground || isPtr || _sending) return;
    if (_powerDeferred) {
        _powerDeferred = NO;
        // Wake a sleeping poll without resetting endpoint backoff or an active batch.
        if (!_failures && !_remaining) [self armAt:now];
    }
    if (!_remaining) {
        if (now < _next) return;
        _remaining = Batch;
        _next = now + Poll;
    }
    // Async completions wait for a fresh frame gate before starting the next row.
    while (_remaining && !_sending && _enabled && !PowerDeferred()) {
        _remaining--;
        NSDictionary *row = BPPBundleOutboxNextDue(_root,now);
        if (!row) { _remaining = 0; break; }
        NSString *digest = nil;
        NSData *data = BPPBundleOutboxVerifiedData(_root,row,&digest);
        if (!data) {
            LogUpload(@"skip=invalid_bundle");
            if (!BPPBundleOutboxMarkFailed(_root,[row objectForKey:@"bundle_id"],@"invalid_bundle"))
                _remaining = 0;
            continue;
        }
        _sending = YES;
        NSUInteger generation = ++_generation;
        BPPBundleCancel cancel = _transport(Request(data,digest,_agent),
            ^(NSInteger status, NSData *body, NSError *error, NSInteger retry) {
                if (!self->_sending || self->_generation != generation) return;
                self->_sending = NO;
                [self clearCancel];
#if defined(__APPLE__) && !defined(BPP_UPLOAD_TEST)
                self->_now = (int64_t)NSDate.date.timeIntervalSince1970;
#endif
                [self finish:row status:error ? 0 : status data:body retryAfter:retry];
            });
        if (_sending && generation == _generation && cancel) {
#ifdef __APPLE__
            _cancel = cancel;
#else
            _cancel = Block_copy(cancel);
#endif
        }
    }
}
@end
