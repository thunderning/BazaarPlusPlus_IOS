#import "CombatClockView.h"
#import <math.h>

@implementation CombatClockView {
    UIView *_plaque;
    UIView *_hDivider;
    UIView *_vDivider;
    UILabel *_timeLabel;
    UIButton *_speedButton;
    UILabel *_speedLabel;
    UIButton *_pauseButton;
    UIImageView *_pauseIconView;
    UIImage *_pauseImage;
    UIImage *_playImage;

    NSString *_shownTime;
    NSString *_shownSpeed;
    BOOL _hasShownState;
    BOOL _shownActive;
    BOOL _shownPaused;
    BOOL _shownCanToggle;
    CGRect _lastVaultNorm;
    CGRect _lastBounds;
    UIEdgeInsets _lastSafe;
}

+ (UIImage *)renderPauseIcon:(BOOL)isPlay {
    CGSize size = CGSizeMake(18.0, 18.0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        CGContextSetShadowWithColor(cg, CGSizeMake(0.0, 1.0), 1.5,
            [UIColor colorWithWhite:0.0 alpha:0.85].CGColor);
        [[UIColor colorWithRed:0.969 green:0.910 blue:0.792 alpha:1.0] setFill];
        if (isPlay) {
            UIBezierPath *tri = [UIBezierPath bezierPath];
            [tri moveToPoint:CGPointMake(4.0, 2.5)];
            [tri addLineToPoint:CGPointMake(15.2, 9.0)];
            [tri addLineToPoint:CGPointMake(4.0, 15.5)];
            [tri closePath];
            tri.lineJoinStyle = kCGLineJoinRound;
            [tri fill];
        } else {
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(3.6, 2.5, 3.7, 13.0) cornerRadius:1.1] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(10.7, 2.5, 3.7, 13.0) cornerRadius:1.1] fill];
        }
    }];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;

        _pauseImage = [CombatClockView renderPauseIcon:NO];
        _playImage = [CombatClockView renderPauseIcon:YES];

        _plaque = [UIView new];
        _plaque.backgroundColor = [UIColor colorWithRed:0.14 green:0.085 blue:0.045 alpha:0.90];
        _plaque.layer.cornerRadius = 8.0;
        _plaque.layer.borderWidth = 1.0;
        _plaque.layer.borderColor = [UIColor colorWithRed:0.54 green:0.38 blue:0.20 alpha:0.78].CGColor;
        _plaque.userInteractionEnabled = NO;
        [self addSubview:_plaque];

        UIColor *ruleColor = [UIColor colorWithRed:0.65 green:0.49 blue:0.28 alpha:0.45];
        _hDivider = [UIView new];
        _hDivider.backgroundColor = ruleColor;
        _hDivider.userInteractionEnabled = NO;
        [_plaque addSubview:_hDivider];

        _vDivider = [UIView new];
        _vDivider.backgroundColor = ruleColor;
        _vDivider.userInteractionEnabled = NO;
        [_plaque addSubview:_vDivider];

        _timeLabel = [UILabel new];
        _timeLabel.textAlignment = NSTextAlignmentCenter;
        _timeLabel.font = [UIFont monospacedDigitSystemFontOfSize:24.0 weight:UIFontWeightMedium];
        _timeLabel.adjustsFontSizeToFitWidth = YES;
        _timeLabel.minimumScaleFactor = 0.65;
        _timeLabel.textColor = [UIColor colorWithRed:0.604 green:0.522 blue:0.412 alpha:1.0];
        _timeLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.85];
        _timeLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _timeLabel.text = @"0:00.00";
        [_plaque addSubview:_timeLabel];

        _speedButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _speedButton.backgroundColor = UIColor.clearColor;
        _speedButton.accessibilityLabel = @"战斗倍速";
        [_speedButton addTarget:self action:@selector(speedTapped) forControlEvents:UIControlEventTouchUpInside];
        [_speedButton addTarget:self action:@selector(speedPressed) forControlEvents:UIControlEventTouchDown];
        [_speedButton addTarget:self action:@selector(speedReleased)
               forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addSubview:_speedButton];

        _speedLabel = [UILabel new];
        _speedLabel.textAlignment = NSTextAlignmentCenter;
        _speedLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        _speedLabel.textColor = [UIColor colorWithRed:0.969 green:0.910 blue:0.792 alpha:1.0];
        _speedLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.85];
        _speedLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        _speedLabel.userInteractionEnabled = NO;
        _speedLabel.text = @"1×";
        [_speedButton addSubview:_speedLabel];

        _pauseButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _pauseButton.backgroundColor = UIColor.clearColor;
        _pauseButton.accessibilityLabel = @"暂停或继续战斗";
        [_pauseButton addTarget:self action:@selector(pauseTapped) forControlEvents:UIControlEventTouchUpInside];
        [_pauseButton addTarget:self action:@selector(pausePressed) forControlEvents:UIControlEventTouchDown];
        [_pauseButton addTarget:self action:@selector(pauseReleased)
               forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addSubview:_pauseButton];

        _pauseIconView = [[UIImageView alloc] initWithImage:_pauseImage];
        _pauseIconView.contentMode = UIViewContentModeScaleAspectFit;
        _pauseIconView.userInteractionEnabled = NO;
        [_pauseButton addSubview:_pauseIconView];
    }
    return self;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) return nil;
    if (self.compactHitArea && point.y > MAX(CGRectGetMaxY(_plaque.frame), CGRectGetMinY(_speedButton.frame)+44.0))
        return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == _speedButton || hit == _pauseButton) return hit;
    return nil;
}

- (void)speedTapped {
    if (self.onSpeedTap) self.onSpeedTap();
}

- (void)pauseTapped {
    if (self.onPauseTap) self.onPauseTap();
}

- (void)speedPressed { _speedLabel.alpha = 0.55; }
- (void)speedReleased { _speedLabel.alpha = 1.0; }
- (void)pausePressed { if (_pauseButton.enabled) _pauseIconView.alpha = 0.55; }
- (void)pauseReleased { _pauseIconView.alpha = _pauseButton.enabled ? 1.0 : 0.35; }

- (void)updateWithTime:(NSString *)timeText
                 speed:(NSString *)speedText
                active:(BOOL)active
                paused:(BOOL)paused
        canTogglePause:(BOOL)canToggle {
    NSString *nextTime = timeText.length ? timeText : @"0:00.00";
    if (![_shownTime isEqual:nextTime]) {
        _shownTime = [nextTime copy];
        _timeLabel.text = nextTime;
    }

    NSString *nextSpeed = speedText.length ? speedText : @"1×";
    if (![_shownSpeed isEqual:nextSpeed]) {
        _shownSpeed = [nextSpeed copy];
        _speedLabel.text = nextSpeed;
    }

    if (!_hasShownState || _shownActive != active) {
        UIColor *targetColor = active
            ? [UIColor colorWithRed:0.969 green:0.910 blue:0.792 alpha:1.0]
            : [UIColor colorWithRed:0.604 green:0.522 blue:0.412 alpha:1.0];
        if (_hasShownState) {
            [UIView transitionWithView:_timeLabel duration:0.18
                options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                animations:^{ self->_timeLabel.textColor = targetColor; } completion:nil];
        } else {
            _timeLabel.textColor = targetColor;
        }
        _shownActive = active;
    }

    if (!_hasShownState || _shownPaused != paused) {
        _shownPaused = paused;
        _pauseIconView.image = paused ? _playImage : _pauseImage;
    }

    if (!_hasShownState || _shownCanToggle != canToggle) {
        _shownCanToggle = canToggle;
        _pauseButton.enabled = canToggle;
        _pauseIconView.alpha = canToggle ? 1.0 : 0.35;
    }

    _hasShownState = YES;
}

- (void)layoutForVaultNormRect:(CGRect)vaultNorm
                      inBounds:(CGRect)bounds
                      safeArea:(UIEdgeInsets)safe {
    if (CGRectIsEmpty(vaultNorm) || CGRectIsEmpty(bounds)) return;
    if (CGRectEqualToRect(_lastVaultNorm, vaultNorm) &&
        CGRectEqualToRect(_lastBounds, bounds) &&
        UIEdgeInsetsEqualToEdgeInsets(_lastSafe, safe)) {
        return;
    }
    _lastVaultNorm = vaultNorm;
    _lastBounds = bounds;
    _lastSafe = safe;

    const CGFloat padding = 4.0;
    const CGFloat gap = 5.0;

    CGRect vault = CGRectMake(
        vaultNorm.origin.x * bounds.size.width,
        vaultNorm.origin.y * bounds.size.height,
        vaultNorm.size.width * bounds.size.width,
        vaultNorm.size.height * bounds.size.height
    );
    CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);
    CGFloat availWidth = CGRectGetMaxX(safeRect) - (CGRectGetMaxX(vault) + gap);
    CGFloat width = MIN(116.0, MAX(96.0, availWidth));
    CGFloat left = MIN(MAX(CGRectGetMaxX(vault) + gap, CGRectGetMinX(safeRect)),
        CGRectGetMaxX(safeRect) - width);
    CGFloat plaqueBottom = MIN(CGRectGetMaxY(vault) + 4.0, CGRectGetMaxY(bounds) - 6.0);
    CGFloat plaqueTop = MAX(CGRectGetMinY(safeRect), MIN(CGRectGetMinY(vault) + 2.0, plaqueBottom - 92.0));
    CGFloat plaqueHeight = MAX(plaqueBottom - plaqueTop, 78.0);
    CGFloat viewHeight = MAX(plaqueHeight, CGRectGetMaxY(bounds) - plaqueTop);

    self.frame = CGRectMake(left, plaqueTop, width, viewHeight);
    _plaque.frame = CGRectMake(0.0, 0.0, width, plaqueHeight);

    CGFloat innerLeft = padding;
    CGFloat innerTop = padding;
    CGFloat innerWidth = width - 2.0 * padding;
    CGFloat innerHeight = plaqueHeight - 2.0 * padding;
    CGFloat controlsHeight = innerHeight * 0.42;
    CGFloat timeHeight = innerHeight - controlsHeight;
    CGFloat controlsTop = innerTop + timeHeight;

    _timeLabel.frame = CGRectMake(innerLeft, innerTop, innerWidth, timeHeight);
    _hDivider.frame = CGRectMake(innerLeft, controlsTop - 0.25, innerWidth, 0.5);
    _vDivider.frame = CGRectMake(width * 0.5 - 0.25, controlsTop + padding, 0.5,
        MAX(controlsHeight - 2.0 * padding, 1.0));

    CGFloat hitHeight = MAX(viewHeight - controlsTop, 44.0);
    _speedButton.frame = CGRectMake(0.0, controlsTop, width * 0.5, hitHeight);
    _pauseButton.frame = CGRectMake(width * 0.5, controlsTop, width * 0.5, hitHeight);

    _speedLabel.frame = CGRectMake(innerLeft, 0.0, width * 0.5 - innerLeft, controlsHeight);
    _pauseIconView.frame = CGRectMake(
        (width * 0.5 - innerLeft - 18.0) * 0.5,
        (controlsHeight - 18.0) * 0.5,
        18.0,
        18.0
    );
}

@end
