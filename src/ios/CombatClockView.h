#import <UIKit/UIKit.h>

@interface CombatClockView : UIView
@property (nonatomic) BOOL compactHitArea;
@property(nonatomic, copy) void (^onSpeedTap)(void);
@property(nonatomic, copy) void (^onPauseTap)(void);

- (void)updateWithTime:(NSString *)timeText
                 speed:(NSString *)speedText
                active:(BOOL)active
                paused:(BOOL)paused
        canTogglePause:(BOOL)canToggle;

- (void)layoutForVaultNormRect:(CGRect)vaultNorm
                      inBounds:(CGRect)bounds
                      safeArea:(UIEdgeInsets)safe;
@end
