#import "EndOfRunScreenshot.h"
#import "BundleV6.h"
#include <assert.h>
#include <arpa/inet.h>
#include <zlib.h>

static const BPPShotFrame ready = {YES, YES, YES, NO, YES, NO};

static void TestObservation(void) {
    BPPShotState state = {0};
    assert(!BPPShotStart(&state, NO, 0));
    assert(state.phase == BPPShotIdle && BPPShotObserve(&state, 2, ready) == BPPShotNone);
    assert(BPPShotStart(&state, YES, 3));
    assert(!BPPShotStart(&state, YES, 5));
    BPPShotFrame blocked[] = {ready, ready, ready, ready};
    blocked[0].summaryActive = NO;
    blocked[1].revealReady = NO;
    blocked[2].inTransition = YES;
    blocked[3].tooltipVisible = YES;
    for (int i = 0; i < 4; ++i) {
        assert(!BPPShotObserve(&state, 3+i, ready) && state.phase == BPPShotStabilizing);
        assert(!BPPShotObserve(&state, 3.99+i, blocked[i]) && state.phase == BPPShotWaitingReady);
    }
    assert(!BPPShotObserve(&state, 7, ready));
    assert(!BPPShotObserve(&state, 8.499, ready));
    assert(BPPShotObserve(&state, 8.5, ready) == BPPShotCapture);
    assert(state.phase == BPPShotCapturing && !BPPShotObserve(&state, 9, ready));
    assert(BPPShotComplete(&state, 10, BPPShotEncoded) == BPPShotEncoded);
    assert(state.phase == BPPShotFinished && !BPPShotObserve(&state, 15, ready));
    assert(!BPPShotComplete(&state, 16, BPPShotReadFailed) && !BPPShotStart(&state, YES, 16));

    BPPShotFrame left = ready, disabled = ready;
    left.inEndOfRun = NO;
    disabled.enabled = NO;
    for (int i = 0; i < 3; ++i) {
        BPPShotState early = {0};
        assert(BPPShotStart(&early, YES, 0));
        if (i) assert(!BPPShotObserve(&early, 0, ready));
        if (i == 2) assert(BPPShotObserve(&early, 1.5, ready) == BPPShotCapture);
        BPPShotState off = early, expired = early;
        assert(BPPShotObserve(&early, 2, left) == BPPShotLeft);
        assert(BPPShotObserve(&off, 2, disabled) == BPPShotDisabled);
        assert(BPPShotObserve(&expired, 10, ready) == BPPShotTimeout);
        assert(!BPPShotComplete(&early, 3, BPPShotEncoded));
        assert(!BPPShotComplete(&off, 3, BPPShotEncoded));
        assert(!BPPShotComplete(&expired, 11, BPPShotEncoded));
    }
    BPPShotState old = {0}, next = {0};
    assert(BPPShotStart(&old, YES, 0));
    assert(!BPPShotObserve(&old, 8, ready));
    assert(BPPShotObserve(&old, 9.5, ready) == BPPShotCapture);
    BPPShotState late = old, failed = old;
    assert(BPPShotComplete(&late, 10, BPPShotEncoded) == BPPShotTimeout);
    assert(BPPShotComplete(&failed, 9.6, BPPShotReadFailed) == BPPShotReadFailed);
    assert(!BPPShotComplete(&failed, 9.7, BPPShotEncoded));
    assert(BPPShotObserve(&old, 9.6, left) == BPPShotLeft);
    assert(BPPShotStart(&next, YES, 10));
    assert(!BPPShotObserve(&next, 10, ready));
    assert(!BPPShotComplete(&old, 11, BPPShotEncoded));
    assert(BPPShotObserve(&next, 11.5, ready) == BPPShotCapture);
    assert(BPPShotComplete(&next, 12, BPPShotEncodeFailed) == BPPShotEncodeFailed);
    assert(!BPPShotComplete(&next, 13, BPPShotEncoded));
}

static void TestLadder(void) {
    const unsigned edges[] = {1920,1600,1280,1024,768}, quality[] = {90,82,74,66,58,50};
    BPPShotAttempt a;
    for (int i = 0; i < 30; ++i) {
        assert(BPPShotPlan(3840,2160,i,&a));
        assert(a.width == edges[i/6] && a.height == a.width*9/16 && a.quality == quality[i%6]);
        assert(BPPShotPlan(2160,3840,i,&a));
        assert(a.height == edges[i/6] && a.width == a.height*9/16);
    }
    assert(!BPPShotPlan(3840,2160,30,&a) && !BPPShotPlan(0,1,0,&a));
    assert(BPPShotPlan(640,480,5,&a) && a.width == 640 && a.height == 480);
    assert(!BPPShotPlan(640,480,6,&a));
    assert(BPPShotPlan(1600,800,6,&a) && a.width == 1280);
    assert(BPPShotPlan(1700,850,0,&a) && a.width == 1700);
    assert(BPPShotPlan(1700,850,6,&a) && a.width == 1600);
    assert(BPPShotPlan(1,9999,29,&a) && a.width == 1 && a.height == 768);
    NSMutableData *data = [NSMutableData dataWithLength:BPPShotMaxBytes];
    assert(!BPPShotAcceptsJPEG(data) && !BPPShotAcceptsJPEG(nil));
    memcpy(data.mutableBytes, "\xff\xd8", 2);
    assert(BPPShotAcceptsJPEG(data));
    [data increaseLengthBy:1];
    assert(!BPPShotAcceptsJPEG(data));
}

static void TestBundle(NSDictionary *shot) {
    NSDictionary *summary = @{@"serverRunId":@"run-1", @"playerAccountId":@"42",
        @"hero":@"Vanessa", @"mode":@"Normal", @"day":@5, @"hour":@6, @"wins":@4, @"losses":@1,
        @"firstSeen":@1700000000000LL, @"time":@1700000100000LL, @"bundlerVersion":@"0.8.0"};
    NSData *bundle = BPPBundleV6Build(summary, @[], shot, NULL);
    assert(bundle && BPPBundleV6Validate(bundle, NULL));
    const uint8_t *bytes = bundle.bytes;
    uint32_t length;
    memcpy(&length, bytes+12, 4);
    length = ntohl(length);
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:
        [bundle subdataWithRange:NSMakeRange(16,length)] options:0 error:NULL];
    NSDictionary *image = [manifest objectForKey:@"screenshot"];
    NSDictionary *payload = [[manifest objectForKey:@"run"] objectForKey:@"payload"];
    unsigned n = [[payload objectForKey:@"length"] unsignedIntValue];
    assert((image != nil) == (shot != nil));
    if (shot) {
        NSData *jpeg = [shot objectForKey:@"bytes"];
        assert(BPPShotAcceptsJPEG(jpeg));
        assert([[image objectForKey:@"content_type"] isEqual:@"image/jpeg"]);
        assert([[image objectForKey:@"length"] isEqual:@(jpeg.length)]);
        assert([[image objectForKey:@"offset"] isEqual:@(n)]);
        assert([[image objectForKey:@"sha256"] length] == 64);
        for (NSString *key in @[@"width",@"height",@"quality",@"captured_at_ms"])
            assert([[image objectForKey:key] isEqual:[shot objectForKey:key]]);
        assert(!memcmp(bytes+16+length+n, jpeg.bytes, jpeg.length));
    }
    // V6 ends with degradation[3] (ScreenshotOmitted) followed by a reserved nil.
    uint8_t raw[8192];
    z_stream stream = {0};
    stream.next_in = (Bytef *)(bytes+16+length);
    stream.avail_in = n;
    stream.next_out = raw;
    stream.avail_out = sizeof(raw);
    assert(inflateInit2(&stream, 31) == Z_OK && inflate(&stream, Z_FINISH) == Z_STREAM_END);
    assert(stream.total_out >= 2 && raw[stream.total_out-1] == 0xc0);
    assert(raw[stream.total_out-2] == (shot ? 0xc2 : 0xc3));
    assert(inflateEnd(&stream) == Z_OK);
}

#ifdef __APPLE__
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
static NSDictionary *TestEncoding(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    assert(!BPPShotEncodePNG(url, 1, nil));
    const size_t side = 2048;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, side*4, space, kCGImageAlphaNoneSkipLast);
    assert(ctx);
    arc4random_buf(CGBitmapContextGetData(ctx), side*side*4);
    CGImageRef noise = CGBitmapContextCreateImage(ctx);
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    assert(noise && dest);
    CGImageDestinationAddImage(dest, noise, NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest);
    CGImageRelease(noise);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
    assert([[NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL] fileSize] > BPPShotMaxBytes);
    assert(!BPPShotEncodePNG(url, 1, ^BOOL{ return YES; }));
    NSDictionary *shot = BPPShotEncodePNG(url, 1234, nil);
    assert(shot && [shot[@"captured_at_ms"] isEqual:@1234]);
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)shot[@"bytes"], NULL);
    assert(source && CFEqual(CGImageSourceGetType(source), CFSTR("public.jpeg")));
    CGImageRef decoded = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    assert(decoded && CGImageGetWidth(decoded) == [shot[@"width"] unsignedIntegerValue]);
    assert(CGImageGetHeight(decoded) == [shot[@"height"] unsignedIntegerValue]);
    assert(CGImageGetWidth(decoded) <= 1920 && CGImageGetWidth(decoded) == CGImageGetHeight(decoded));
    CGImageRelease(decoded);
    CFRelease(source);
    return shot;
}
#else
static NSDictionary *TestEncoding(NSString *path) {
    // 1x1 black JPEG, generated with System.Drawing.
    NSData *jpeg = [[NSData alloc] initWithBase64EncodedString:
        @"/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQ"
         "ERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQU"
         "FBQUFBQUFBQUFBQUFBT/wAARCAABAAEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAA"
         "AgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6"
         "Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXG"
         "x8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREA"
         "AgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5"
         "OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPE"
         "xcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD8qqKKKAP/2Q==" options:0];
    return @{@"bytes":jpeg, @"content_type":@"image/jpeg", @"width":@1, @"height":@1,
             @"quality":@90, @"captured_at_ms":@1234};
}
#endif

int main(void) {
    @autoreleasepool {
        TestObservation();
        TestLadder();
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([files createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *png = [root stringByAppendingPathComponent:@"bpp-eor-old.png"];
        NSString *other = [root stringByAppendingPathComponent:@"other.png"];
        NSString *keep = [root stringByAppendingPathComponent:@"bpp-eor-other.txt"];
        for (NSString *file in @[png,other,keep])
            assert([@"invalid" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        NSDictionary *shot = TestEncoding(png);
        BPPShotCleanDirectory(root);
        assert(![files fileExistsAtPath:png] && [files fileExistsAtPath:other] && [files fileExistsAtPath:keep]);
        assert([files removeItemAtPath:root error:NULL]);
        TestBundle(shot);
        TestBundle(nil);
    }
    return 0;
}
