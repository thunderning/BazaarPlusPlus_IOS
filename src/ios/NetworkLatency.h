#pragma once
#import <Foundation/Foundation.h>
#import "NetworkLatencyMath.h"

@interface BPPNetworkLatency : NSObject
@property(nonatomic, copy) void (^onSample)(BPPLatencySample sample, BOOL stale);
- (void)setVisible:(BOOL)visible;
@end

// Main thread only. The frame coordinator already supplies a low-frequency heartbeat.
BOOL BPPLatencyVisible(void);
void BPPLatencyHeartbeat(void);
