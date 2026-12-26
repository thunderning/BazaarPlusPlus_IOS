#import "DebugLog.h"
#include <assert.h>
#include <stdlib.h>
#include <unistd.h>

static NSString *ReadLog(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

int main(void) {
    @autoreleasepool {
        char temp[] = "/tmp/bpp-debug-XXXXXX";
        assert(mkdtemp(temp));
        NSString *dir = [NSString stringWithUTF8String:temp];
        NSString *path = [dir stringByAppendingPathComponent:@"BPPDebug.log"];
        NSString *prev = [dir stringByAppendingPathComponent:@"BPPDebug.prev.log"];
        NSMutableDictionary *recent = [NSMutableDictionary dictionary];
        NSString *build = @"bpp-ios-test";
        assert(!BPPDebugWrite(NO, dir, build, recent, 1, @"hud", @"off"));
        assert(!ReadLog(path) && !ReadLog(prev));
        assert(BPPDebugWrite(YES, dir, build, recent, 2, nil, @"start"));
        assert(BPPDebugWrite(YES, dir, build, recent, 3, @"h\nud", @"a\rb\nc"));
        assert(!BPPDebugWrite(YES, dir, build, recent, 4, @"h ud", @"a b c"));
        assert(BPPDebugWrite(YES, dir, build, recent, 5, @"h ud", @"changed"));
        assert(BPPDebugWrite(YES, dir, build, recent, 6, @"other", @"a b c"));
        assert(!BPPDebugWrite(YES, dir, build, recent, 32.99, @"h ud", @"a b c"));
        assert(BPPDebugWrite(YES, dir, build, recent, 33, @"h ud", @"a b c"));
        assert(BPPDebugWrite(YES, dir, build, recent, 34, nil, @"toggle"));
        assert(!BPPDebugWrite(NO, dir, build, recent, 35, @"hud", @"off"));
        assert([ReadLog(path) isEqual:@"2.000 [session] build=bpp-ios-test reason=start\n"
            @"3.000 [h ud] a b c\n5.000 [h ud] changed\n6.000 [other] a b c\n"
            @"33.000 [h ud] a b c\n34.000 [session] build=bpp-ios-test reason=toggle\n"]);

        NSMutableData *full = [NSMutableData dataWithContentsOfFile:path];
        [full setLength:256 * 1024];
        assert([full writeToFile:path atomically:NO]);
        assert(!BPPDebugWrite(NO, dir, build, recent, 36, @"hud", @"off"));
        assert(!ReadLog(prev));
        // A failed rename must preserve the entire live log.
        NSFileManager *fm = NSFileManager.defaultManager;
        assert([fm createDirectoryAtPath:prev withIntermediateDirectories:NO attributes:nil error:NULL]);
        assert(!BPPDebugWrite(YES, dir, build, recent, 37, @"hud", @"ok"));
        assert([[NSData dataWithContentsOfFile:path] isEqual:full]);
        assert([fm removeItemAtPath:prev error:NULL]);
        assert(BPPDebugWrite(YES, dir, build, recent, 38, @"hud", @"ok"));
        assert([[NSData dataWithContentsOfFile:prev] isEqual:full]);
        assert([ReadLog(path) isEqual:@"38.000 [session] build=bpp-ios-test reason=rotate\n38.000 [hud] ok\n"]);

        assert(BPPDebugWrite(YES, dir, @"bpp-ios-test token=buildSecret", recent, 39, nil, @"start"));
        assert(BPPDebugWrite(YES, dir, build, recent, 40, @"token=tagSecret",
            @"token=first ACCESS_TOKEN:second authorization: Bearer third bEaReR fourth "
            @"accountId=123 account_id:456 playerName=Alice player_name: Bob"));
        // Distinct secrets must collapse to the same sanitized key before throttling.
        assert(!BPPDebugWrite(YES, dir, build, recent, 41, @"token=otherTag",
            @"token=other ACCESS_TOKEN=value authorization=replaced Bearer another "
            @"accountId=789 account_id=012 playerName=Carol player_name=Dan"));
        assert(BPPDebugWrite(YES, dir, build, recent, 42, @"webhost",
            @"https://host/path?a=1&b=2 HTTP://host/?token=secret https://host/plain stage=loading"));
        assert(BPPDebugWrite(YES, dir, build, recent, 43, @"display",
            @"fps=60 read=60 build=bpp-ios-test reason=start interval=2 tokenCount=3"));
        assert([ReadLog(path) hasSuffix:
            @"39.000 [session] build=bpp-ios-test token=<redacted> reason=start\n"
            @"40.000 [token=<redacted>] token=<redacted> ACCESS_TOKEN=<redacted> authorization=<redacted> "
            @"Bearer <redacted> accountId=<redacted> account_id=<redacted> playerName=<redacted> player_name=<redacted>\n"
            @"42.000 [webhost] https://host/path?<redacted> HTTP://host/?<redacted> https://host/plain stage=loading\n"
            @"43.000 [display] fps=60 read=60 build=bpp-ios-test reason=start interval=2 tokenCount=3\n"]);
        NSString *missingBuilds[] = {nil, @""};
        for (int i = 0; i < 2; ++i) {
            assert(BPPDebugWrite(YES, dir, missingBuilds[i], recent, 44, nil, @"start"));
            assert([ReadLog(path) hasSuffix:@"44.000 [session] build= reason=start\n"]);
            assert([full writeToFile:path atomically:NO]);
            assert(BPPDebugWrite(YES, dir, missingBuilds[i], recent, 45, nil, @"toggle"));
            assert([ReadLog(path) isEqual:@"45.000 [session] build= reason=rotate\n"
                @"45.000 [session] build= reason=toggle\n"]);
        }
        assert([fm removeItemAtPath:dir error:NULL]);
    }
    return 0;
}
