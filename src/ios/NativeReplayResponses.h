#pragma once
#import <Foundation/Foundation.h>
#import "NativeReplayGate.h"

// Objective-C boxes comparisons as integers. The panel checks for JSON true.
static inline NSDictionary *NRCheckResponse(NRDenial result, NSString *reason) {
    return @{@"allowed":result==NRAllowed ? @YES : @NO, @"reason":reason};
}

static inline NSDictionary *NRStatusResponse(BOOL supported, double until, double now,
                                             NSArray *rows, NSString *reason, NSString *error) {
    return @{@"supported":supported ? @YES : @NO,
             @"active":until>now ? @YES : @NO,
             @"rows":rows,
             @"playAllowed":reason && !reason.length ? @YES : @NO,
             @"playReason":reason ?: @"", @"error":error ?: @""};
}
