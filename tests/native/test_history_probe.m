#import "HistoryProbe.h"
#include <assert.h>
#include <string.h>

static NSString *readLog(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}
static BPPProbeCode code(NSData *key, char domain, const char *value) {
    return BPPProbeAlias(key,domain,value,strlen(value));
}
// Synthetic equivalence classes only. Neither production aliases nor timestamps
// are needed to replay the restart between two day changes and settlement.
static void replaySegments(NSString *path, NSString *log) {
    int64_t now = 10;
    BPPHistoryProbe *p = [[BPPHistoryProbe alloc] initWithKeyPath:path logPath:log now:now++];
    assert([p start:now++]);
    const int days[] = {1, 3, 2, 2};
    const int candidates[] = {1, 2, 2, 3};
    for (int i = 0; i < 4; ++i) {
        if (i == 2) p = [[BPPHistoryProbe alloc] initWithKeyPath:path logPath:log now:now++];
        BPPProbeSample s = {.phase=BPPProbeRun, .profile=1, .hero=1, .segment=i+1, .cached=candidates[i]};
        for (int day = 0; day < days[i]; day++) {
            assert([p record:(BPPProbeSample){.phase=BPPProbeTransition} now:now++]);
            s.day = 1 + day + (i == 2 ? 2 : 0);
            assert([p record:s now:now++]);
        }
        if (i == 1) continue;
        s.phase = BPPProbeEnd;
        s.segment = 0; // Old trace drops the segment before sampling end.
        assert([p record:s now:now++]);
        s.hero = 0;
        assert([p record:s now:now++]);
    }
    NSString *trace = readLog(log);
    assert([trace componentsSeparatedByString:@"segment-start"].count == 5);
    assert([trace componentsSeparatedByString:@"day-change"].count == 5);
    assert([trace componentsSeparatedByString:@"restart"].count == 2);
    assert(![trace containsString:@"lobby"] && ![trace containsString:@"cache-empty"]);
    // Counterexample: the same candidate can outlive the Run, then be
    // observed under a different profile before the next cache refresh.
    BPPProbeSample stale = {.phase=BPPProbeLobby, .cached=3, .profile=1};
    assert([p record:stale now:now++]);
    stale.profile = 2;
    assert([p record:stale now:now++]);
    assert([readLog(log) containsString:@"lobby+cache-present+profile-change"]);
    assert([p clear]);
}

int main(void) {
    @autoreleasepool {
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([NSFileManager.defaultManager createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *log = [base stringByAppendingPathComponent:@"diagnosis.log"];
        NSString *path = [base stringByAppendingPathComponent:@"private"];
        replaySegments(path, log);
        NSString *local = [base stringByAppendingPathComponent:@"identity"];
        NSData *stable = BPPHistoryLocalKey(local);
        assert(stable.length == 32 && [stable isEqual:BPPHistoryLocalKey(local)]);
        BPPHistoryProbe *probe = [[BPPHistoryProbe alloc] initWithKeyPath:path logPath:log now:1000];
        assert(!probe.key && !readLog(log));
        assert([probe start:1001] && ![probe start:1002]);
        NSData *first = probe.key;
        assert(![stable isEqual:first]);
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
        // The old trace could not distinguish an unread field from an explicitly null cache.
        crossing.cacheEmpty = YES;
        assert([probe record:crossing now:1007]);
        assert([readLog(log) containsString:@"transition+cache-empty"]);
        crossing.cacheEmpty = NO;
        crossing.cached = r;
        crossing.profile = a;
        crossing.phase = BPPProbeLobby;
        assert([probe record:crossing now:1008]);
        assert([readLog(log) containsString:@"lobby+cache-present"]);
        frame.day++;
        frame.rebuilt = YES;
        frame.profile = code(first,'a',"other-account");
        assert([probe record:frame now:1009]);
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
