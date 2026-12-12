#import "HistoryProbe.h"
#include <assert.h>
#include <string.h>

static NSString *readLog(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}
static BPPProbeCode code(NSData *key, char domain, const char *value) {
    return BPPProbeAlias(key,domain,value,strlen(value));
}
int main(void) {
    @autoreleasepool {
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([NSFileManager.defaultManager createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *log = [base stringByAppendingPathComponent:@"diagnosis.log"];
        NSString *path = [base stringByAppendingPathComponent:@"private"];
        BPPHistoryProbe *probe = [[BPPHistoryProbe alloc] initWithKeyPath:path logPath:log now:1000];
        assert(!probe.key && !readLog(log));
        assert([probe start:1001] && ![probe start:1002]);
        NSData *first = probe.key;
        BPPProbeCode r = code(first,'r',"private-run-id");
        BPPProbeCode a = code(first,'a',"private-profile-id");
        assert(r && a && r != a && r != code(first,'a',"private-run-id"));
        assert(!BPPProbeAlias(first,'r',NULL,0));
        probe = [[BPPHistoryProbe alloc] initWithKeyPath:path logPath:log now:1003];
        assert(probe.key && r == code(probe.key,'r',"private-run-id") && a == code(probe.key,'a',"private-profile-id"));
        assert([readLog(log) containsString:@"restart"]);
        BPPProbeSample frame = {.phase=BPPProbeRun, .day=1, .hero=code(first,'h',"Vanessa"),
                                .cached=r, .profile=a, .segment=code(first,'s',"local-uuid")};
        assert([probe record:frame now:1004]);
        NSString *initial = readLog(log);
        assert([initial containsString:@"run"] && [initial containsString:@"data=-"]);
        assert([probe record:frame now:1005] && [initial isEqual:readLog(log)]);
        BPPProbeSample crossing = {.phase=BPPProbeTransition};
        assert([probe record:crossing now:1006]);
        frame.day++;
        frame.rebuilt = YES;
        frame.profile = code(first,'a',"other-account");
        assert([probe record:frame now:1007]);
        NSString *changed = readLog(log);
        assert([changed containsString:@"day-change"] && [changed containsString:@"rebuild"] &&
               [changed containsString:@"profile-change"]);
        frame.phase = BPPProbeGap;
        frame.cached = frame.profile = frame.rebuilt = 0;
        assert([probe record:frame now:1015]);
        NSString *gap = readLog(log);
        assert([gap containsString:@"gap"] && [gap containsString:@"cached=- profile=-"]);
        assert(![gap containsString:@"private"] && ![gap containsString:@"Vanessa"] &&
               ![gap containsString:@"local-uuid"] && ![gap containsString:@"other-account"]);
        for (int i = 0; i < 500; ++i) {
            frame.phase = i % 2 ? BPPProbeLobby : BPPProbeEnd;
            assert([probe record:frame now:1016+i]);
        }
        assert(readLog(log).length <= 32768 && [readLog(log) hasPrefix:@"1001 start\n"]);
        assert([probe stop:1516] && !probe.key && ![NSFileManager.defaultManager fileExistsAtPath:path]);
        assert([probe start:1517] && r != code(probe.key,'r',"private-run-id"));
        assert(![readLog(log) containsString:@"restart"]);
        assert([probe expire:1517 + 21600] && !probe.key && readLog(log));
        assert([probe expire:1517 + 86400] && !readLog(log));
        assert([NSFileManager.defaultManager removeItemAtPath:base error:NULL]);
        puts("Opt-in, aliases, session continuity, rotation, TTL and deletion passed");
    }
}
