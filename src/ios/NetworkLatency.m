#import "NetworkLatency.h"
#import <Network/Network.h>
#import <UIKit/UIKit.h>

static __weak BPPNetworkLatency *activeProbe;

@interface BPPNetworkLatency ()
- (void)tick:(BOOL)pathChanged;
@end

BOOL BPPLatencyVisible(void) { return activeProbe != nil; }
void BPPLatencyHeartbeat(void) { [activeProbe tick:NO]; }

// NSURLSession retains its delegate until invalidation. Keep the probe out of that cycle.
@interface BPPLatencyRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation BPPLatencyRedirectDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
        willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
        completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

@implementation BPPNetworkLatency {
    NSURLSession *_session;
    NSURLSessionDataTask *_task;
    nw_path_monitor_t _monitor;
    BPPLatencyState _state;
    BPPLatencySample _sample;
    BOOL _stale;
}

- (void)dealloc {
    if (_monitor) nw_path_monitor_cancel(_monitor);
    [_session invalidateAndCancel];
}

- (void)setVisible:(BOOL)visible {
    if (_state.visible == visible) return;
    if (visible) {
        activeProbe = self;
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.URLCache = nil;
        config.URLCredentialStorage = nil;
        config.HTTPCookieStorage = nil;
        config.HTTPShouldSetCookies = NO;
        config.timeoutIntervalForRequest = config.timeoutIntervalForResource = 5;
        _session = [NSURLSession sessionWithConfiguration:config delegate:[BPPLatencyRedirectDelegate new] delegateQueue:nil];
        _monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(_monitor, dispatch_get_main_queue());
        __weak typeof(self) weakSelf = self;
        __block BOOL initial = YES;
        __weak nw_path_monitor_t source = _monitor;
        nw_path_monitor_set_update_handler(_monitor, ^(nw_path_t path) {
            typeof(self) probe = weakSelf;
            if (!initial && probe && source && probe->_monitor == source) [probe tick:YES];
            initial = NO;
        });
        nw_path_monitor_start(_monitor);
        [self tick:NO];
    } else {
        activeProbe = nil;
        [self tick:NO];
        nw_path_monitor_cancel(_monitor);
        _monitor = nil;
        [_session invalidateAndCancel];
        _session = nil;
    }
}

- (void)tick:(BOOL)pathChanged {
    double now = NSProcessInfo.processInfo.systemUptime;
    int actions = BPPLatencyTick(&_state, now, activeProbe == self, pathChanged);
    if (actions & BPPCancelPing) {
        [_task cancel];
        _task = nil;
    }
    if (actions & BPPResetPing) _sample = (BPPLatencySample){0};
    BOOL stale = BPPLatencyStale(_sample, now);
    if ((actions & BPPResetPing) || stale != _stale) {
        _stale = stale;
        if (self.onSample) self.onSample(_sample, stale);
    }
    if (!(actions & BPPStartPing)) return;
    uint64_t generation = _state.generation;
    NSURL *url = [NSURL URLWithString:@"https://game.playthebazaar.com/"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
    request.HTTPMethod = @"GET";
    __weak typeof(self) weakSelf = self;
    _task = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        double at = NSProcessInfo.processInfo.systemUptime;
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
        BPPLatencySample sample = {.at = at};
        if (error.code == NSURLErrorTimedOut) sample.failure = BPPTimeout;
        else if (error.code == NSURLErrorNotConnectedToInternet) sample.failure = BPPOffline;
        else if (error || !http) sample.failure = BPPTransport;
        else if (http.statusCode < 200 || http.statusCode >= 300) sample.failure = BPPHttpError;
        else sample.ms = BPPLatencyMilliseconds(at - now);
        BPPParseCFRay([http valueForHTTPHeaderField:@"cf-ray"].UTF8String, sample.pop);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) probe = weakSelf;
            if (!probe || activeProbe != probe || generation != probe->_state.generation) return;
            double received = NSProcessInfo.processInfo.systemUptime;
            if (!BPPLatencyFinish(&probe->_state, generation, received, sample)) {
                [probe tick:NO];
                return;
            }
            probe->_task = nil;
            probe->_sample = sample;
            probe->_stale = NO;
            if (probe.onSample) probe.onSample(sample, NO);
            if (probe->_state.nextPing - received < 1) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    if (activeProbe == weakSelf) [weakSelf tick:NO];
                });
            }
        });
    }];
    [_task resume];
}
@end
