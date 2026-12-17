#pragma once
#import <UIKit/UIKit.h>
#import "NativeReplayGate.h"

@interface NRReplayOverlay : UIView
+ (instancetype)installWithExit:(dispatch_block_t)exit replay:(dispatch_block_t)replay;
- (void)showControls:(NRControls)controls;
- (void)ensureFront;
@end
