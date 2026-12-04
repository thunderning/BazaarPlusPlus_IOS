#import "CatalogServer.h"
#import "GameCatalog.h"
#import "CatalogArtwork.h"
#include <arpa/inet.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

static BOOL SendAll(int client, const void *bytes, NSUInteger length) {
    const char *cursor = bytes;
    while (length) {
        ssize_t count = send(client, cursor, length, 0);
        if (count <= 0) return NO;
        cursor += count;
        length -= (NSUInteger)count;
    }
    return YES;
}

static void Respond(int client, NSString *status, NSString *type, NSData *body, BOOL head, NSString *revision) {
    NSData *header = [[NSString stringWithFormat:
        @"HTTP/1.1 %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\n"
         "Connection: close\r\nX-Content-Type-Options: nosniff\r\n%@\r\n",
        status, type, (unsigned long)body.length, revision ?
        [NSString stringWithFormat:@"ETag: \"%@\"\r\nCache-Control: no-cache\r\n", revision] : @""]
        dataUsingEncoding:NSUTF8StringEncoding];
    if (SendAll(client, header.bytes, header.length) && !head)
        SendAll(client, body.bytes, body.length);
}

static void Serve(int client, NSString *directory, NSString *prefix, NSString *authority,
                  GameCatalog *catalog, CatalogArtwork *artwork) {
    struct timeval timeout = {4, 0};
    int enabled = 1;
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    char buffer[8193] = {0};
    size_t length = 0;
    while (length < sizeof(buffer) - 1 && !strstr(buffer, "\r\n\r\n")) {
        ssize_t count = recv(client, buffer + length, sizeof(buffer) - 1 - length, 0);
        if (count <= 0) return;
        length += (size_t)count;
        buffer[length] = 0;
    }
    if (!strstr(buffer, "\r\n\r\n")) return;
    NSString *request = [[NSString alloc] initWithBytes:buffer length:length encoding:NSUTF8StringEncoding];
    NSArray<NSString *> *lines = [request componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *parts = [lines.firstObject componentsSeparatedByString:@" "];
    if (parts.count != 3) return;
    BOOL head = [parts[0] isEqualToString:@"HEAD"];
    if (!head && ![parts[0] isEqualToString:@"GET"]) return;
    BOOL validHost = NO;
    NSString *knownRevision = nil;
    for (NSString *line in lines) {
        if ([line.lowercaseString hasPrefix:@"host:"]) {
            validHost = [[[line substringFromIndex:5]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] isEqual:authority];
        } else if ([line.lowercaseString hasPrefix:@"x-catalog-revision:"]) {
            knownRevision = [[line substringFromIndex:19]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        }
    }
    if (!validHost) return;
    NSString *path = [parts[1] componentsSeparatedByString:@"?"].firstObject;
    if ([path hasPrefix:prefix]) {
        NSString *relative = [path substringFromIndex:prefix.length];
        if ([relative isEqual:@"current-catalog.json"]) {
            NSString *revision = nil;
            NSData *body = [catalog snapshotAfterRevision:knownRevision currentRevision:&revision];
            if (!revision) {
                Respond(client, @"503 Service Unavailable", @"application/json", NSData.data, head, nil);
            } else {
                Respond(client, body ? @"200 OK" : @"304 Not Modified", @"application/json",
                        body ?: NSData.data, head, revision);
            }
            return;
        }
        if ([relative hasPrefix:@"current-art/"]) {
            NSArray<NSString *> *components = [relative componentsSeparatedByString:@"/"];
            if (!head && components.count == 3 && [[NSUUID alloc] initWithUUIDString:components[1]] &&
                [[NSUUID alloc] initWithUUIDString:components[2]]) {
                BOOL skill = NO;
                NSString *key = [catalog artKeyForCard:components[2] revision:components[1] skill:&skill];
                NSData *image = key ? [artwork imageForKey:key skill:skill revision:components[1]] : nil;
                if (image) {
                    Respond(client, @"200 OK", @"image/png", image, NO, components[1]);
                    return;
                }
            }
            Respond(client, @"404 Not Found", @"text/plain", NSData.data, head, nil);
            return;
        }
        if ([relative rangeOfString:@"^[A-Za-z0-9_./-]+$" options:NSRegularExpressionSearch].location != NSNotFound &&
            ![relative.pathComponents containsObject:@".."] && ![relative hasPrefix:@"/"]) {
            NSString *file = [directory stringByAppendingPathComponent:relative];
            NSDictionary<NSString *, NSString *> *types = @{
                @"html": @"text/html; charset=utf-8", @"css": @"text/css; charset=utf-8",
                @"js": @"text/javascript; charset=utf-8", @"mjs": @"text/javascript; charset=utf-8",
                @"json": @"application/json", @"wasm": @"application/wasm",
                @"webp": @"image/webp", @"png": @"image/png",
            };
            NSData *data = [NSData dataWithContentsOfFile:file options:NSDataReadingMappedIfSafe error:nil];
            if (data) {
                Respond(client, @"200 OK", types[relative.pathExtension] ?: @"application/octet-stream", data, head, nil);
                return;
            }
        }
    }
    Respond(client, @"404 Not Found", @"text/plain", NSData.data, head, nil);
}

@implementation CatalogServer {
    dispatch_source_t _listener;
}

- (instancetype)initWithDirectory:(NSString *)directory {
    self = [super init];
    if (!self) return nil;
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) return nil;
    struct sockaddr_in address = {
        .sin_len = sizeof(address), .sin_family = AF_INET, .sin_port = 0,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    socklen_t size = sizeof(address);
    if (bind(listener, (struct sockaddr *)&address, size) < 0 ||
        listen(listener, 16) < 0 ||
        getsockname(listener, (struct sockaddr *)&address, &size) < 0 ||
        fcntl(listener, F_SETFL, O_NONBLOCK) < 0) {
        close(listener);
        return nil;
    }
    NSString *authority = [NSString stringWithFormat:@"127.0.0.1:%u", ntohs(address.sin_port)];
    NSString *prefix = [NSString stringWithFormat:@"/%@/", NSUUID.UUID.UUIDString];
    _pageURL = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@%@index.html", authority, prefix]];
    dispatch_queue_t queue = dispatch_queue_create("bpp.catalog.listener", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_t requests = dispatch_queue_create("bpp.catalog.requests", DISPATCH_QUEUE_CONCURRENT);
    dispatch_semaphore_t limit = dispatch_semaphore_create(16);
    GameCatalog *catalog = [GameCatalog new];
    CatalogArtwork *artwork = [CatalogArtwork new];
    _listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)listener, 0, queue);
    dispatch_source_set_event_handler(_listener, ^{
        int client;
        while ((client = accept(listener, NULL, NULL)) >= 0) {
            if (dispatch_semaphore_wait(limit, DISPATCH_TIME_NOW)) {
                close(client);
                continue;
            }
            int connection = client;
            dispatch_async(requests, ^{
                @autoreleasepool {
                    Serve(connection, directory, prefix, authority, catalog, artwork);
                    close(connection);
                    dispatch_semaphore_signal(limit);
                }
            });
        }
    });
    dispatch_source_set_cancel_handler(_listener, ^{ close(listener); });
    dispatch_resume(_listener);
    return self;
}

- (void)dealloc {
    if (_listener) dispatch_source_cancel(_listener);
}
@end
