#pragma once
#import <Foundation/Foundation.h>
#import "NativeReplayGate.h"

typedef struct {
    NRPhase phase;
    NRControls controls;
    NSString *pauseTitle, *speedTitle, *status;
} NRBarState;

enum {
    NRFront=1, NRClockEnabled=2, NRReplayEnabled=4, NRExitEnabled=8,
    NRPauseTitle=16, NRSpeedTitle=32, NRStatusText=64
};

// A nil phase label is a clock notification. It never changes the view order.
static inline unsigned NRBarUpdate(NRBarState *bar,NRPhase phase,NSDictionary *clock,NSString *label) {
    BOOL first=!bar->pauseTitle;
    unsigned changes=label && phase!=bar->phase ? NRFront : 0;
    NRControls controls=NRPlaybackControls(phase,[[clock objectForKey:@"active"] boolValue]);
    if (first || bar->controls.clock!=controls.clock) changes|=NRClockEnabled;
    if (first || bar->controls.replay!=controls.replay) changes|=NRReplayEnabled;
    if (first || bar->controls.exit!=controls.exit) changes|=NRExitEnabled;
    NSString *pause=[[clock objectForKey:@"paused"] boolValue] ? @"继续" : @"暂停";
    NSString *speed=[clock objectForKey:@"speed"] ?: @"1×";
    NSString *status=phase==NRPlaying ? [clock objectForKey:@"time"] ?: @"播放中" : label ?: bar->status;
    if (![pause isEqual:bar->pauseTitle]) { bar->pauseTitle=pause; changes|=NRPauseTitle; }
    if (![speed isEqual:bar->speedTitle]) { bar->speedTitle=speed; changes|=NRSpeedTitle; }
    if (status && ![status isEqual:bar->status]) { bar->status=status; changes|=NRStatusText; }
    bar->phase=phase;
    bar->controls=controls;
    return changes;
}
