#import <UIKit/UIKit.h>

@interface ItemPreviewView : UIView
@property(nonatomic, readonly) UISwitch *upgrade;
@property(nonatomic, readonly) UISwitch *enchant;
- (void)setUpgradeText:(NSString *)text;
- (void)setEnchantmentText:(NSAttributedString *)text;
- (void)resetScroll;
- (void)positionInWindow:(UIWindow *)window description:(CGRect)description;
@end
