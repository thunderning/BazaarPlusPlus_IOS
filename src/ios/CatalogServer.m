#import "CatalogServer.h"
#import "GameCatalog.h"
#import "CatalogArtwork.h"

static NSString *const CatalogScheme = @"bpp-catalog";
static NSString *const CatalogHost = @"panel";
static const NSUInteger TenWinCorpusLimit = 8 * 1024 * 1024;

@interface CatalogServer ()
@property(nonatomic, readonly) NSString *directory;
@property(nonatomic, readonly) GameCatalog *catalog;
@property(nonatomic, readonly) CatalogArtwork *artwork;
@end

@implementation CatalogServer {
    NSMapTable<id<WKURLSchemeTask>, id> *_tasks;
    NSOperationQueue *_artRequests;
    dispatch_queue_t _corpusWriteQueue;
}

- (NSURL *)tenWinCacheURL {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
        inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"BPPTenWinCorpus.json"];
}

- (void)saveTenWinCorpus:(NSString *)corpus {
    if (!corpus.length) return;
    NSString *copy = [corpus copy];
    NSURL *target = self.tenWinCacheURL;
    dispatch_async(_corpusWriteQueue, ^{
        NSData *data = [copy dataUsingEncoding:NSUTF8StringEncoding];
        if (!data.length || data.length > TenWinCorpusLimit) return;
        if (![data writeToURL:target atomically:YES])
            NSLog(@"BPP ten-win corpus cache could not be written");
    });
}

- (void)purgeMemoryCaches {
    [self.catalog purgeCachedSnapshots];
}

- (instancetype)initWithDirectory:(NSString *)directory {
    self = [super init];
    if (self) {
        _directory = [directory copy];
        _pageURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@://%@/index.html", CatalogScheme, CatalogHost]];
        _catalog = [GameCatalog new];
        _artwork = [CatalogArtwork new];
        _tasks = [NSMapTable strongToStrongObjectsMapTable];
        _artRequests = [NSOperationQueue new];
        _artRequests.maxConcurrentOperationCount = 4;
        _artRequests.qualityOfService = NSQualityOfServiceUserInitiated;
        _corpusWriteQueue = dispatch_queue_create("com.bazaar.bpp.tenwin-corpus",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    }
    return self;
}

- (NSString *)relativePathForRequest:(NSURLRequest *)request {
    NSURL *url = request.URL;
    if (![request.HTTPMethod isEqual:@"GET"] || ![url.scheme isEqual:CatalogScheme] ||
        ![url.host isEqual:CatalogHost] || url.port || url.user || url.password) return nil;
    NSString *path = url.path;
    if (![path hasPrefix:@"/"] || path.length < 2) return nil;
    NSString *relative = [path substringFromIndex:1];
    if ([relative hasPrefix:@"/"] ||
        [relative rangeOfString:@"^[A-Za-z0-9_./-]+$" options:NSRegularExpressionSearch].location == NSNotFound ||
        [relative.pathComponents containsObject:@".."]) return nil;
    return relative;
}

- (void)complete:(id<WKURLSchemeTask>)task status:(NSInteger)status type:(NSString *)type
            body:(NSData *)body revision:(NSString *)revision databaseTime:(NSString *)databaseTime
       cacheable:(BOOL)cacheable {
    NSString *cacheControl = (cacheable && status == 200 && body.length > 0)
        ? @"public, max-age=31536000, immutable" : @"no-store";
    NSMutableDictionary *headers = [@{@"Content-Type": type, @"Cache-Control": cacheControl,
        @"Content-Length": @(body.length).stringValue, @"X-Content-Type-Options": @"nosniff"} mutableCopy];
    if (revision) headers[@"ETag"] = [NSString stringWithFormat:@"\"%@\"", revision];
    if (databaseTime) headers[@"X-Catalog-Database-Ms"] = databaseTime;
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:task.request.URL
        statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self->_tasks objectForKey:task]) return;
        [self->_tasks removeObjectForKey:task];
        [task didReceiveResponse:response];
        if (body.length) [task didReceiveData:body];
        [task didFinish];
    });
}

- (void)serve:(id<WKURLSchemeTask>)task path:(NSString *)relative {
    if ([relative isEqual:@"cached-ten-win.json"]) {
        NSData *body = [NSData dataWithContentsOfURL:self.tenWinCacheURL options:NSDataReadingMappedIfSafe error:nil];
        if (body.length > TenWinCorpusLimit) body = nil;
        [self complete:task status:body ? 200 : 404 type:@"application/json" body:body revision:nil databaseTime:nil cacheable:NO];
        return;
    }
    if ([relative isEqual:@"current-encounters.json"]) {
        NSString *revision = nil;
        NSData *body = [self.catalog encountersAfterRevision:[task.request valueForHTTPHeaderField:@"X-Encounter-Revision"]
                                             currentRevision:&revision];
        [self complete:task status:!revision ? 503 : body ? 200 : 304
                   type:@"application/json" body:body revision:revision databaseTime:nil cacheable:NO];
        return;
    }
    if ([relative isEqual:@"current-catalog.json"]) {
        NSString *revision = nil;
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        NSData *body = [self.catalog snapshotAfterRevision:[task.request valueForHTTPHeaderField:@"X-Catalog-Revision"]
                                             currentRevision:&revision];
        NSString *databaseTime = [NSString stringWithFormat:@"%.2f", (NSProcessInfo.processInfo.systemUptime - start) * 1000];
        [self complete:task status:!revision ? 503 : body ? 200 : 304
                   type:@"application/json" body:body revision:revision databaseTime:databaseTime cacheable:NO];
        return;
    }
    if ([relative hasPrefix:@"current-art/"]) {
        NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
        NSData *image = nil;
        if (parts.count == 3 && [[NSUUID alloc] initWithUUIDString:parts[1]] &&
            [[NSUUID alloc] initWithUUIDString:parts[2]]) {
            BOOL skill = NO;
            NSString *key = [self.catalog artKeyForCard:parts[2] revision:parts[1] skill:&skill];
            if (key) image = [self.artwork imageForKey:key skill:skill revision:parts[1]];
        }
        [self complete:task status:image ? 200 : 404 type:@"image/png" body:image revision:nil databaseTime:nil cacheable:YES];
        return;
    }
    static NSDictionary<NSString *, NSString *> *types;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        types = @{
            @"html": @"text/html; charset=utf-8", @"css": @"text/css; charset=utf-8",
            @"js": @"text/javascript; charset=utf-8", @"mjs": @"text/javascript; charset=utf-8",
            @"json": @"application/json", @"wasm": @"application/wasm",
            @"webp": @"image/webp", @"png": @"image/png", @"dat": @"application/octet-stream",
        };
    });
    NSString *file = [self.directory stringByAppendingPathComponent:relative];
    NSData *body = [NSData dataWithContentsOfFile:file options:NSDataReadingMappedIfSafe error:nil];
    [self complete:task status:body ? 200 : 404 type:types[relative.pathExtension] ?: @"application/octet-stream"
               body:body revision:nil databaseTime:nil cacheable:YES];
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSString *relative = [self relativePathForRequest:task.request];
    if ([relative isEqual:@"remote-ten-win.json"]) {
        NSURL *url = [NSURL URLWithString:@"https://cdn.bazaarplusplus.com/metrics/v6/builds/latest.json"];
        NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
        NSURLSessionDataTask *load = [NSURLSession.sharedSession dataTaskWithRequest:request
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
                BOOL valid = !error && http.statusCode == 200 && data.length > 0 && data.length <= TenWinCorpusLimit;
                [self complete:task status:valid ? 200 : 502 type:@"application/json"
                    body:valid ? data : nil revision:nil databaseTime:nil cacheable:NO];
            }];
        [_tasks setObject:load forKey:task];
        [load resume];
        return;
    }
    NSBlockOperation *load = [NSBlockOperation blockOperationWithBlock:^{
        if (relative) [self serve:task path:relative];
        else [self complete:task status:404 type:@"text/plain" body:nil revision:nil databaseTime:nil cacheable:NO];
    }];
    [_tasks setObject:load forKey:task];
    if ([relative hasPrefix:@"current-art/"]) {
        [_artRequests addOperation:load];
    } else {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [load start]; });
    }
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {
    [[_tasks objectForKey:task] cancel];
    [_tasks removeObjectForKey:task];
}
@end
