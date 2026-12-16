#import "NativeReplayOverlayState.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NRBarState bar={0};
        NSDictionary *clock=@{@"active":@(YES),@"time":@"00:00",@"speed":@"1×"};
        unsigned changes=NRBarUpdate(&bar,NRPlaying,clock,@"播放中");
        assert((changes & NRFront) && bar.controls.clock && !bar.controls.replay);
        assert([bar.pauseTitle isEqual:@"暂停"] && [bar.speedTitle isEqual:@"1×"]);
        assert(!NRBarUpdate(&bar,NRPlaying,clock,nil));
        double next=0;
        int updates=0;
        for (int i=0;i<120;i++) {
            if (!NRClockDue(&next,i/60.)) continue;
            updates++;
            NSDictionary *tick=@{@"active":@(YES),@"time":@(i).stringValue,@"speed":@"1×"};
            assert(NRBarUpdate(&bar,NRPlaying,tick,nil)==NRStatusText);
        }
        assert(updates==20);
        NSDictionary *paused=@{@"active":@(YES),@"paused":@(YES),@"time":bar.status,@"speed":@"0.5×"};
        assert(NRBarUpdate(&bar,NRPlaying,paused,nil)==(NRPauseTitle|NRSpeedTitle));
        assert([bar.pauseTitle isEqual:@"继续"] && [bar.speedTitle isEqual:@"0.5×"]);
        changes=NRBarUpdate(&bar,NRFinished,paused,@"播放结束");
        assert((changes & NRFront) && bar.controls.replay && !bar.controls.clock);
        assert(!NRBarUpdate(&bar,NRFinished,paused,nil));
        assert([bar.status isEqual:@"播放结束"]);
        printf("120 frames, %d time updates, zero clock-driven title, enable or front changes\n",updates);
    }
}
