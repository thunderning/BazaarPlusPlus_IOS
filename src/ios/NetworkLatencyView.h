#pragma once
#import <UIKit/UIKit.h>
#import "OverlayLayoutMath.h"

@interface BPPNetworkLatencyView : UIControl
- (void)showLayout:(BPPLatencyLayout)layout language:(NSString *)language;
@end
