#pragma once
#import <Foundation/Foundation.h>
#import "NativeReplayGate.h"

// Objective-C boxes comparisons as integers. The panel checks for JSON true.
static inline NSDictionary *NRCheckResponse(NRDenial result, NSString *reason) {
    return @{@"allowed":result==NRAllowed ? @YES : @NO, @"reason":reason};
}
