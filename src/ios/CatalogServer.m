#import "CatalogServer.h"
#import "GameCatalog.h"
#import "CatalogArtwork.h"

static NSString *const CatalogScheme = @"bpp-catalog";
static NSString *const CatalogHost = @"panel";

@interface CatalogServer ()
@property(nonatomic, readonly) NSString *directory;
@property(nonatomic, readonly) GameCatalog *catalog;
@property(nonatomic, readonly) CatalogArtwork *artwork;
@end

@implementation CatalogServer {
    NSMapTable<id<WKURLSchemeTask>, NSOperation *> *_tasks;
    NSOperationQueue *_artRequests;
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
            body:(NSData *)body revision:(NSString *)revision databaseTime:(NSString *)databaseTime {
    NSMutableDictionary *headers = [@{@"Content-Type": type, @"Cache-Control": @"no-store",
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
    if ([relative isEqual:@"current-encounters.json"]) {
        NSString *revision = nil;
        NSData *body = [self.catalog encountersAfterRevision:[task.request valueForHTTPHeaderField:@"X-Encounter-Revision"]
                                             currentRevision:&revision];
        [self complete:task status:!revision ? 503 : body ? 200 : 304
                   type:@"application/json" body:body revision:revision databaseTime:nil];
        return;
    }
    if ([relative isEqual:@"current-catalog.json"]) {
        NSString *revision = nil;
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        NSData *body = [self.catalog snapshotAfterRevision:[task.request valueForHTTPHeaderField:@"X-Catalog-Revision"]
                                             currentRevision:&revision];
        NSString *databaseTime = [NSString stringWithFormat:@"%.2f", (NSProcessInfo.processInfo.systemUptime - start) * 1000];
        [self complete:task status:!revision ? 503 : body ? 200 : 304
                   type:@"application/json" body:body revision:revision databaseTime:databaseTime];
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
        [self complete:task status:image ? 200 : 404 type:@"image/png" body:image revision:nil databaseTime:nil];
        return;
    }
    NSDictionary<NSString *, NSString *> *types = @{
        @"html": @"text/html; charset=utf-8", @"css": @"text/css; charset=utf-8",
        @"js": @"text/javascript; charset=utf-8", @"mjs": @"text/javascript; charset=utf-8",
        @"json": @"application/json", @"wasm": @"application/wasm",
        @"webp": @"image/webp", @"png": @"image/png",
    };
    NSString *file = [self.directory stringByAppendingPathComponent:relative];
    NSData *body = [NSData dataWithContentsOfFile:file options:NSDataReadingMappedIfSafe error:nil];
    [self complete:task status:body ? 200 : 404 type:types[relative.pathExtension] ?: @"application/octet-stream"
               body:body revision:nil databaseTime:nil];
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSString *relative = [self relativePathForRequest:task.request];
    NSBlockOperation *load = [NSBlockOperation blockOperationWithBlock:^{
        if (relative) [self serve:task path:relative];
        else [self complete:task status:404 type:@"text/plain" body:nil revision:nil databaseTime:nil];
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
