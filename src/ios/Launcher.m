#import "CombatClockView.h"
#import "NetworkLatencyView.h"
#import "HapticsObserver.h"
#import "QoL.h"
#import "OverlayLayoutMath.h"
#import "DisplayTuning.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "NativeReplayOverlay.h"
#import "SessionHealth.h"
#import "CombatStatus.h"
#import "CoreWebHost.h"
#import "GameEncounters.h"
#import "GameFrameCoordinator.h"
#import "PluginBundle.h"
#import <QuartzCore/CADisplayLink.h>
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <math.h>
#import <os/log.h>
#import <os/proc.h>

static BPPRect LayoutRect(CGRect rect) {
    return (BPPRect){rect.origin.x, rect.origin.y, rect.size.width, rect.size.height};
}

static BPPEdgeInsets LayoutInsets(UIEdgeInsets safe) {
    return (BPPEdgeInsets){safe.top, safe.left, safe.bottom, safe.right};
}

static CGRect ViewRect(BPPRect rect) {
    return CGRectMake(rect.x, rect.y, rect.width, rect.height);
}

static const CGFloat CatalogShortcutTarget = 44;
static const CGFloat CatalogShortcutArtwork = 32;
static NSString *const DebugPerfHUDPreference = @"BPPDebugPerfHUDEnabled";
static NSNotificationName const BPPDebugPerfHUDChanged = @"BPPDebugPerfHUDChanged";

@interface BPPDebugPerfHUD : UIView
- (void)start;
- (void)stop;
- (void)layoutInWindow:(UIWindow *)window;
@end

@implementation BPPDebugPerfHUD {
    UILabel *_label;
    CGFloat _minimumContentWidth;
    CADisplayLink *_displayLink;
    CFTimeInterval _lastTimestamp;
    int32_t _lastRenderedFrame;
    BOOL _hasRenderedFrame;
    double _currentFPS;
    uint64_t _peakFootprintBytes;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor colorWithRed:0.06 green:0.05 blue:0.04 alpha:0.78];
    self.layer.cornerRadius = 8.0;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithRed:0.48 green:0.32 blue:0.17 alpha:0.70].CGColor;
    self.layer.masksToBounds = YES;

    _label = [UILabel new];
    _label.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
    _label.textColor = [UIColor colorWithRed:0.96 green:0.90 blue:0.74 alpha:1.0];
    _label.numberOfLines = 2;
    _label.text = @"FPS 120.0  MEM 9999 MB\nPK 9999 MB  LEFT 9999 MB";
    _minimumContentWidth = ceil([_label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width);
    _label.text = @"FPS --  MEM -- MB\nPK -- MB  LEFT -- MB";
    [self addSubview:_label];
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)start {
    if (_displayLink) return;
    _hasRenderedFrame = NO;
    _lastTimestamp = 0;
    _currentFPS = -1;
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self refreshMetrics];
}

- (void)stop {
    [_displayLink invalidate];
    _displayLink = nil;
}

- (void)tick:(CADisplayLink *)link {
    CFTimeInterval elapsed = link.timestamp - _lastTimestamp;
    if (_lastTimestamp && elapsed < 0.5) return;
    int32_t rendered = 0;
    BOOL valid = BindUnity() && UnityReadInt32(
        UnityStaticGetter(FindClass("UnityEngine", "Time"), "get_renderedFrameCount"), &rendered);
    _currentFPS = valid && _hasRenderedFrame ? BPPRenderedFPS(_lastRenderedFrame, rendered, elapsed) : -1;
    _hasRenderedFrame = valid;
    _lastRenderedFrame = rendered;
    _lastTimestamp = link.timestamp;
    [self refreshMetrics];
}

- (void)refreshMetrics {
    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    double memMB = -1.0;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vmInfo, &count) == KERN_SUCCESS) {
        uint64_t footprint = (uint64_t)vmInfo.phys_footprint;
        if (footprint > _peakFootprintBytes) _peakFootprintBytes = footprint;
        memMB = (double)footprint / (1024.0 * 1024.0);
    }
    double peakMB = _peakFootprintBytes > 0 ? (double)_peakFootprintBytes / (1024.0 * 1024.0) : -1.0;
    size_t available = os_proc_available_memory();
    double leftMB = available > 0 ? (double)available / (1024.0 * 1024.0) : -1.0;
    NSString *fpsStr = _currentFPS >= 0.0 ? [NSString stringWithFormat:@"%4.1f", _currentFPS] : @"--";
    NSString *memStr = memMB >= 0.0 ? [NSString stringWithFormat:@"%.0f", memMB] : @"--";
    NSString *pkStr = peakMB >= 0.0 ? [NSString stringWithFormat:@"%.0f", peakMB] : @"--";
    NSString *leftStr = leftMB >= 0.0 ? [NSString stringWithFormat:@"%.0f", leftMB] : @"--";
    _label.text = [NSString stringWithFormat:@"FPS %@  MEM %@ MB\nPK %@ MB  LEFT %@ MB",
                   fpsStr, memStr, pkStr, leftStr];
    [self layoutInWindow:self.window];
}

- (void)layoutInWindow:(UIWindow *)window {
    CGFloat maxWidth = CGFLOAT_MAX;
    CGFloat maxHeight = CGFLOAT_MAX;
    CGPoint origin = self.frame.origin;
    if (window) {
        CGRect bounds = window.bounds;
        UIEdgeInsets safe = window.safeAreaInsets;
        CGFloat safeWidth = MAX(0.0, bounds.size.width - safe.left - safe.right);
        CGFloat safeHeight = MAX(0.0, bounds.size.height - safe.top - safe.bottom);
        maxWidth = MAX(0.0, safeWidth - 16.0);
        maxHeight = MAX(0.0, safeHeight - 16.0);
        origin = CGPointMake(bounds.origin.x + safe.left + MIN(8.0, safeWidth),
                             bounds.origin.y + safe.top + MIN(8.0, safeHeight));
    }

    CGFloat maxContentWidth = window ? MAX(0.0, maxWidth - 16.0) : CGFLOAT_MAX;
    CGSize fit = maxContentWidth > 0.0
        ? [_label sizeThatFits:CGSizeMake(maxContentWidth, CGFLOAT_MAX)] : CGSizeZero;
    CGFloat width = MIN(maxWidth, MAX(_minimumContentWidth, ceil(fit.width)) + 16.0);
    CGFloat height = MIN(maxHeight, ceil(fit.height) + 10.0);
    CGRect frame = CGRectMake(origin.x, origin.y, width, height);
    if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.bounds.size.width < 16.0 || self.bounds.size.height < 10.0) {
        _label.frame = CGRectZero;
    } else {
        _label.frame = CGRectInset(self.bounds, 8.0, 5.0);
    }
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self layoutInWindow:self.window];
}
@end

BOOL BPPDebugPerfHUDIsEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:DebugPerfHUDPreference];
}

void BPPDebugPerfHUDSetEnabled(BOOL enabled) {
    if (BPPDebugPerfHUDIsEnabled() == enabled) return;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:DebugPerfHUDPreference];
    void (^notify)(void) = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:BPPDebugPerfHUDChanged object:nil];
    };
    if (NSThread.isMainThread) notify();
    else dispatch_async(dispatch_get_main_queue(), notify);
}

// Never recognize or arbitrate gestures. Track long presses and drags as well as taps.
@interface BPPActivityObserver : UIGestureRecognizer
@end
@implementation BPPActivityObserver
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BPPHapticsTouchBegan();
    ItemTooltipTouchBegan();
    if (![CoreWebHost sharedHost].isAnyPanelVisible) BPPDisplayTouch(YES);
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.numberOfTouches <= touches.count) self.state = UIGestureRecognizerStateFailed;
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = UIGestureRecognizerStateFailed;
}
- (void)reset {
    [super reset];
    if ([CoreWebHost sharedHost].isAnyPanelVisible) BPPDisplayCancelTouch();
    else BPPDisplayTouch(NO);
}
@end

@interface CatalogOverlay : NSObject
@property(nonatomic) BPPActivityObserver *touchObserver;
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) UIButton *entry;
@property(nonatomic) UIButton *tenWinEntry;
@property(nonatomic) UIButton *historyEntry;
@property(nonatomic) CGRect fightRect;

@property(nonatomic) BOOL itemTooltipVisible;
@property(nonatomic) BOOL hudVisible;
@property(nonatomic) BOOL hudInRun;
@property(nonatomic) CGRect gearNormRect;
@property(nonatomic) BOOL latencyAnchorReady;
@property(nonatomic) CGRect wallClockRect;
@property(nonatomic) BPPClockState clockState;
@property(nonatomic) CGFloat currencyLeftNorm;
@property(nonatomic) NSString *lastLatencyLayout;
@property(nonatomic) NSString *hudLanguage;
@property(nonatomic) BPPNetworkLatencyView *latency;
@property(nonatomic) BOOL resigning;
@property(nonatomic) CombatClockView *combatClock;
@property(nonatomic) BOOL clockVisible;
@property(nonatomic) BOOL clockSavedReplay;
@property(nonatomic) BOOL clockActive;
@property(nonatomic) BOOL clockPaused;
@property(nonatomic) BOOL clockCanToggle;
@property(nonatomic) NSString *clockTime;
@property(nonatomic) NSString *clockSpeed;
@property(nonatomic) CGRect vaultNormRect;
@property(nonatomic) BPPDebugPerfHUD *debugPerfHUD;
@end

@implementation CatalogOverlay
- (void)install {
    BPPHapticsRegisterLifecycle();
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyWindowChanged:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(resign:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(latencyChanged:) name:BPPNetworkLatencyKey object:nil];
    [center addObserver:self selector:@selector(activated:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(itemTooltipVisibilityChanged:) name:BPPItemTooltipVisibilityChanged object:nil];
    [center addObserver:self selector:@selector(shortcutHudChanged:) name:BPPShortcutHudChanged object:nil];
    [center addObserver:self selector:@selector(combatClockChanged:) name:BPPCombatClockChanged object:nil];
    [center addObserver:self selector:@selector(debugPerfHUDChanged:) name:BPPDebugPerfHUDChanged object:nil];
    __weak typeof(self) weakSelf = self;
    [CoreWebHost sharedHost].onPanelVisibilityChanged = ^{
        [weakSelf updateShortcuts];
    };
}

- (void)itemTooltipVisibilityChanged:(NSNotification *)notification {
    self.itemTooltipVisible = [notification.object boolValue];
    [self updateShortcuts];
}

- (void)shortcutHudChanged:(NSNotification *)notification {
    NSDictionary *info = notification.userInfo;
    self.hudVisible = [info[@"visible"] boolValue];
    self.hudInRun = [info[@"inRun"] boolValue];
    self.latencyAnchorReady = [info[@"latencyAnchorReady"] boolValue];
    self.wallClockRect = [info[@"wallClock"] CGRectValue];
    self.clockState = [info[@"clockState"] intValue];
    self.currencyLeftNorm = [info[@"currencyLeftNorm"] doubleValue];
    self.hudLanguage = info[@"language"];
    self.fightRect = [info[@"fightRect"] CGRectValue];
    NSValue *rectValue = info[@"gearRect"];
    self.gearNormRect = [rectValue isKindOfClass:NSValue.class] ? rectValue.CGRectValue : CGRectZero;
    [self updateShortcuts];
}

- (void)combatClockChanged:(NSNotification *)notification {
    NSDictionary *info = notification.userInfo;
    self.clockVisible = [info[@"visible"] boolValue];
    self.clockSavedReplay = [info[@"savedReplay"] boolValue];
    self.clockActive = [info[@"active"] boolValue];
    self.clockPaused = [info[@"paused"] boolValue];
    self.clockCanToggle = [info[@"canToggle"] boolValue];
    self.clockTime = [info[@"time"] isKindOfClass:NSString.class] ? info[@"time"] : @"0:00.00";
    self.clockSpeed = [info[@"speed"] isKindOfClass:NSString.class] ? info[@"speed"] : @"1×";
    NSValue *rectValue = info[@"vaultRect"];
    self.vaultNormRect = [rectValue isKindOfClass:NSValue.class] ? rectValue.CGRectValue : CGRectZero;
    [self updateCombatClock];
    [self updateDebugPerfHUD];
}

- (void)debugPerfHUDChanged:(NSNotification *)notification {
    [self updateDebugPerfHUD];
}

- (void)updateDebugPerfHUD {
    if (!self.debugPerfHUD) return;
    BOOL show = self.window && BPPDebugPerfHUDIsEnabled();
    [UIView performWithoutAnimation:^{
        if (show) {
            [self.debugPerfHUD layoutInWindow:self.window];
            [self.debugPerfHUD start];
            self.debugPerfHUD.hidden = NO;
            if (self.window.subviews.lastObject != self.debugPerfHUD) {
                [self.window bringSubviewToFront:self.debugPerfHUD];
            }
        } else {
            [self.debugPerfHUD stop];
            self.debugPerfHUD.hidden = YES;
        }
    }];
}

- (BOOL)isViewAboveGameContent:(UIView *)view {
    if (!view || !self.window) return YES;
    NSArray<UIView *> *subviews = self.window.subviews;
    NSUInteger index = [subviews indexOfObjectIdenticalTo:view];
    if (index == NSNotFound) return NO;
    for (NSUInteger i = index + 1; i < subviews.count; i++) {
        UIView *above = subviews[i];
        if (above != self.latency && above != self.entry && above != self.tenWinEntry && above != self.historyEntry && above != self.combatClock && above != self.debugPerfHUD &&
            ![above isKindOfClass:NRReplayOverlay.class]) {
            return NO;
        }
    }
    return YES;
}

- (void)updateCombatClock {
    if (!self.combatClock) return;
    BOOL panelOpen = [CoreWebHost sharedHost].isAnyPanelVisible;
    CGRect anchor = self.vaultNormRect;
    if (self.clockSavedReplay && CGRectIsEmpty(anchor)) {
        // The saved board may have no coin vault. Keep the same clock at the safe right edge.
        anchor = CGRectMake(0.98, 0.02, 0.02, 0.22);
    }
    BOOL show = self.window && self.clockVisible && !self.itemTooltipVisible &&
        !panelOpen && !CGRectIsEmpty(anchor);
    [UIView performWithoutAnimation:^{
        self.combatClock.compactHitArea = self.clockSavedReplay;
        if (show) {
            [self.combatClock layoutForVaultNormRect:anchor
                                            inBounds:self.window.bounds
                                            safeArea:self.window.safeAreaInsets];
            [self.combatClock updateWithTime:self.clockTime
                                       speed:self.clockSpeed
                                      active:self.clockActive
                                      paused:self.clockPaused
                              canTogglePause:self.clockCanToggle];
        }
        self.combatClock.hidden = !show;
        if (show && (self.clockSavedReplay ? ![self isViewAboveGameContent:self.combatClock]
                                           : self.window.subviews.lastObject != self.combatClock)) {
            [self.window bringSubviewToFront:self.combatClock];
        }
    }];
}

- (void)updateFightHistory {
    self.historyEntry.hidden = YES;
    if (!self.window || CGRectIsEmpty(self.fightRect) || self.itemTooltipVisible ||
        [CoreWebHost sharedHost].isAnyPanelVisible) return;
    BPPFightHistoryLayoutResult layout = BPPComputeFightHistoryLayout(
        LayoutRect(self.fightRect), LayoutRect(self.window.bounds), LayoutInsets(self.window.safeAreaInsets));
    if (!layout.visible) return;
    self.historyEntry.frame = ViewRect(layout.frame);
    self.historyEntry.hidden = NO;
    [self.window bringSubviewToFront:self.historyEntry];
}

- (void)openFightHistory {
    BPPHapticsTap(HPConfirm);
    [[GameFrameCoordinator sharedCoordinator] requestFightHistory];
}

- (void)updateShortcuts {
    [self updateFightHistory];
    BOOL panelOpen = [CoreWebHost sharedHost].isAnyPanelVisible;
    BOOL eligible = self.window && self.hudVisible && !self.itemTooltipVisible &&
        !panelOpen && !CGRectIsEmpty(self.gearNormRect);

    [UIView performWithoutAnimation:^{
        BPPShortcutsLayoutResult layout = {0};
        if (eligible) {
            layout = BPPComputeShortcutsLayout(LayoutRect(self.gearNormRect),
                LayoutRect(self.window.bounds), LayoutInsets(self.window.safeAreaInsets),
                CatalogShortcutTarget, self.hudInRun);
        }
        BPPLatencyLayout latency = {0};
        if (eligible && self.latencyAnchorReady && !self.resigning &&
            UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
            BPPLatencyPreference(NSUserDefaults.standardUserDefaults)) {
            latency = BPPComputeLatencyLayout(LayoutRect(self.gearNormRect), self.hudInRun, self.clockState,
                LayoutRect(self.wallClockRect), self.currencyLeftNorm, LayoutRect(self.window.bounds),
                LayoutInsets(self.window.safeAreaInsets), layout);
            if (BPPDebugLogIsEnabled()) {
                NSString *line = [NSString stringWithFormat:
                    @"layout inRun=%d clockState=%@ currency=%d x=%.1f y=%.1f valid=%d", self.hudInRun,
                    self.clockState == BPPClockVisible ? @"visible" : self.clockState == BPPClockHidden ? @"hidden" : @"unknown",
                    self.currencyLeftNorm > 0, latency.hit.x, latency.hit.y, latency.valid];
                if (![line isEqual:self.lastLatencyLayout]) BPPDebugLog(@"latency", line);
                self.lastLatencyLayout = line;
            } else self.lastLatencyLayout = nil;
            if (latency.valid && !self.latency) {
                self.latency = [BPPNetworkLatencyView new];
                [self.window addSubview:self.latency];
            }
        }
        [self.latency showLayout:latency language:self.hudLanguage];
        BOOL showCatalog = layout.valid;
        BOOL showTenWin = layout.showTenWin;
        if (showCatalog) self.entry.frame = ViewRect(layout.catalog);
        if (showTenWin) self.tenWinEntry.frame = ViewRect(layout.tenWin);
        self.entry.hidden = !showCatalog;
        self.tenWinEntry.hidden = !showTenWin;
        if (showCatalog && !panelOpen) {
            if (![self isViewAboveGameContent:self.entry]) {
                [self.window bringSubviewToFront:self.entry];
            }
            if (showTenWin && ![self isViewAboveGameContent:self.tenWinEntry]) {
                [self.window bringSubviewToFront:self.tenWinEntry];
            }
        }
    }];
    [self updateCombatClock];
    [self updateDebugPerfHUD];
}

- (BOOL)isGameWindow:(UIWindow *)window {
    return window && window.windowLevel == UIWindowLevelNormal && window.rootViewController != nil;
}

- (void)latencyChanged:(NSNotification *)notification {
    [self updateShortcuts];
}

- (void)resign:(NSNotification *)notification {
    BPPHapticsActivate(NO);
    self.resigning = YES;
    [self.latency showLayout:(BPPLatencyLayout){0} language:nil];
}

- (void)activated:(NSNotification *)notification {
    BPPHapticsActivate(YES);
    self.resigning = NO;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow && [self isGameWindow:window]) {
                [self attach:window];
                return;
            }
        }
    }
    // Unity can still use a non-scene application delegate.
    if ([self isGameWindow:self.window]) {
        [self attach:self.window];
        return;
    }
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if ([delegate respondsToSelector:@selector(window)]) {
        UIWindow *delegateWindow = delegate.window;
        if ([self isGameWindow:delegateWindow]) {
            [self attach:delegateWindow];
            return;
        }
    }
    // attach: refreshes both new and existing windows. A scene may still be transitioning.
    [self updateShortcuts];
}

- (void)keyWindowChanged:(NSNotification *)notification {
    UIWindow *window = notification.object;
    if (![window isKindOfClass:UIWindow.class] || window.windowLevel != UIWindowLevelNormal) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (window.isKeyWindow && [self isGameWindow:window]) [self attach:window];
    });
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor colorWithRed:.98 green:.89 blue:.70 alpha:1] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.backgroundColor = [UIColor colorWithRed:.24 green:.13 blue:.05 alpha:.97];
    button.layer.cornerRadius = 8;
    button.layer.borderWidth = 1;
    button.layer.borderColor = [UIColor colorWithRed:.48 green:.32 blue:.17 alpha:1].CGColor;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIButton *)shortcut:(NSString *)resource title:(NSString *)title action:(SEL)action {
    NSString *artPath = BPPResourcePath([resource stringByAppendingString:@".png"]);
    UIImage *art = artPath ? [UIImage imageWithContentsOfFile:artPath] : nil;
    UIButton *button = [self button:art ? @"" : title action:action];
    button.translatesAutoresizingMaskIntoConstraints = YES;
    button.accessibilityLabel = title;
    button.layer.cornerRadius = 22;
    if (art) {
        button.backgroundColor = UIColor.clearColor;
        button.layer.borderWidth = 0;
        UIImageView *visual = [[UIImageView alloc] initWithImage:art];
        visual.translatesAutoresizingMaskIntoConstraints = NO;
        [button addSubview:visual];
        [NSLayoutConstraint activateConstraints:@[
            [visual.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
            [visual.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
            [visual.widthAnchor constraintEqualToConstant:CatalogShortcutArtwork],
            [visual.heightAnchor constraintEqualToAnchor:visual.widthAnchor],
        ]];
    }
    return button;
}

- (void)attach:(UIWindow *)window {
    if (self.window == window && self.entry.superview == window) {
        [[CoreWebHost sharedHost] attachWindow:window];
        [self updateShortcuts];
        return;
    }
    [[CoreWebHost sharedHost] attachWindow:window];
    [self.latency showLayout:(BPPLatencyLayout){0} language:nil];
    [self.latency removeFromSuperview];
    self.latency = nil;
    [self.entry removeFromSuperview];
    [self.tenWinEntry removeFromSuperview];
    [self.historyEntry removeFromSuperview];
    [self.combatClock removeFromSuperview];
    [self.debugPerfHUD removeFromSuperview];
    [self.touchObserver.view removeGestureRecognizer:self.touchObserver];
    BPPDisplayCancelTouch();
    self.touchObserver = [BPPActivityObserver new];
    self.touchObserver.cancelsTouchesInView = NO;
    self.touchObserver.delaysTouchesBegan = NO;
    self.touchObserver.delaysTouchesEnded = NO;
    [window addGestureRecognizer:self.touchObserver];
    self.window = window;
    self.entry = [self shortcut:@"catalog-shortcut" title:@"图鉴" action:@selector(open)];
    self.tenWinEntry = [self shortcut:@"ten-win-shortcut" title:@"十胜推荐" action:@selector(openTenWin)];
    self.historyEntry = [self button:@"历史对局" action:@selector(openFightHistory)];
    self.historyEntry.translatesAutoresizingMaskIntoConstraints = YES;
    self.combatClock = [CombatClockView new];
    self.combatClock.hidden = YES;
    self.combatClock.onSpeedTap = ^{ BPPHapticsTap(HPTick); BPPCombatStatusCycleSpeed(); };
    self.combatClock.onPauseTap = ^{ BPPHapticsTap(HPConfirm); BPPCombatStatusTogglePause(); };
    self.debugPerfHUD = [BPPDebugPerfHUD new];
    self.debugPerfHUD.hidden = YES;
    [window addSubview:self.entry];
    [window addSubview:self.tenWinEntry];
    [window addSubview:self.historyEntry];
    [window addSubview:self.combatClock];
    [window addSubview:self.debugPerfHUD];
    [self updateShortcuts];
}

- (void)open {
    BPPHapticsTap(HPConfirm);
    [[CoreWebHost sharedHost] openCatalog];
}

- (void)openTenWin {
    BPPHapticsTap(HPConfirm);
    [[CoreWebHost sharedHost] openTenWinWithRun:ReadTenWinRun()];
}
@end

static void BPPInstallPlugin(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        BPPSessionHealthStart();
        static CatalogOverlay *overlay;
        overlay = [CatalogOverlay new];
        [overlay install];
        InstallEncounterTooltips();
        [overlay activated:nil];
        os_log_info(OS_LOG_DEFAULT, "BazaarPlusPlus plugin initialized, build %{public}@", @BPP_BUILD_MARKER);
    });
}

__attribute__((constructor))
static void BPPPluginEntry(void) {
    @autoreleasepool {
        if (!BPPShouldActivateInCurrentProcess()) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            BPPInstallPlugin();
        });
    }
}
