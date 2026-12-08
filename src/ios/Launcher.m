#import "CombatClockView.h"
#import "CombatStatus.h"
#import "CoreWebHost.h"
#import "GameEncounters.h"
#import <UIKit/UIKit.h>
#import <mach-o/ldsyms.h>
#import <os/log.h>

@protocol UnityLaunch
+ (id<UnityLaunch>)getInstance;
- (void)setExecuteHeader:(const struct mach_header_64 *)header;
- (void)runUIApplicationMainWithArgc:(int)argc argv:(char **)argv;
@end

static const CGFloat CatalogShortcutTarget = 44;
static const CGFloat CatalogShortcutArtwork = 32;

@interface CatalogOverlay : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic) UITapGestureRecognizer *touchObserver;
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) UIButton *entry;
@property(nonatomic) UIButton *tenWinEntry;

@property(nonatomic) BOOL itemTooltipVisible;
@property(nonatomic) BOOL hudVisible;
@property(nonatomic) BOOL hudInRun;
@property(nonatomic) CGRect gearNormRect;
@property(nonatomic) CombatClockView *combatClock;
@property(nonatomic) BOOL clockVisible;
@property(nonatomic) BOOL clockActive;
@property(nonatomic) BOOL clockPaused;
@property(nonatomic) BOOL clockCanToggle;
@property(nonatomic) NSString *clockTime;
@property(nonatomic) NSString *clockSpeed;
@property(nonatomic) CGRect vaultNormRect;
@end

@implementation CatalogOverlay
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    if (recognizer == self.touchObserver) ItemTooltipTouchBegan();
    return NO;
}

- (void)install {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyWindowChanged:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(activated:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(itemTooltipVisibilityChanged:) name:BPPItemTooltipVisibilityChanged object:nil];
    [center addObserver:self selector:@selector(shortcutHudChanged:) name:BPPShortcutHudChanged object:nil];
    [center addObserver:self selector:@selector(combatClockChanged:) name:BPPCombatClockChanged object:nil];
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
    NSValue *rectValue = info[@"gearRect"];
    self.gearNormRect = [rectValue isKindOfClass:NSValue.class] ? rectValue.CGRectValue : CGRectZero;
    [self updateShortcuts];
}

- (void)combatClockChanged:(NSNotification *)notification {
    NSDictionary *info = notification.userInfo;
    self.clockVisible = [info[@"visible"] boolValue];
    self.clockActive = [info[@"active"] boolValue];
    self.clockPaused = [info[@"paused"] boolValue];
    self.clockCanToggle = [info[@"canToggle"] boolValue];
    self.clockTime = [info[@"time"] isKindOfClass:NSString.class] ? info[@"time"] : @"0:00.00";
    self.clockSpeed = [info[@"speed"] isKindOfClass:NSString.class] ? info[@"speed"] : @"1×";
    NSValue *rectValue = info[@"vaultRect"];
    self.vaultNormRect = [rectValue isKindOfClass:NSValue.class] ? rectValue.CGRectValue : CGRectZero;
    [self updateCombatClock];
}

- (BOOL)isViewAboveGameContent:(UIView *)view {
    if (!view || !self.window) return YES;
    NSArray<UIView *> *subviews = self.window.subviews;
    NSUInteger index = [subviews indexOfObjectIdenticalTo:view];
    if (index == NSNotFound) return NO;
    for (NSUInteger i = index + 1; i < subviews.count; i++) {
        UIView *above = subviews[i];
        if (above != self.entry && above != self.tenWinEntry && above != self.combatClock) {
            return NO;
        }
    }
    return YES;
}

- (void)updateCombatClock {
    if (!self.combatClock) return;
    BOOL panelOpen = [CoreWebHost sharedHost].isAnyPanelVisible;
    BOOL show = self.window && self.clockVisible && !self.itemTooltipVisible &&
        !panelOpen && !CGRectIsEmpty(self.vaultNormRect);
    [UIView performWithoutAnimation:^{
        if (show) {
            [self.combatClock layoutForVaultNormRect:self.vaultNormRect
                                            inBounds:self.window.bounds
                                            safeArea:self.window.safeAreaInsets];
            [self.combatClock updateWithTime:self.clockTime
                                       speed:self.clockSpeed
                                      active:self.clockActive
                                      paused:self.clockPaused
                              canTogglePause:self.clockCanToggle];
        }
        self.combatClock.hidden = !show;
        if (show && !panelOpen && self.window.subviews.lastObject != self.combatClock) {
            [self.window bringSubviewToFront:self.combatClock];
        }
    }];
}

- (void)updateShortcuts {
    BOOL panelOpen = [CoreWebHost sharedHost].isAnyPanelVisible;
    BOOL showCatalog = self.window && self.hudVisible && !self.itemTooltipVisible &&
        !panelOpen && !CGRectIsEmpty(self.gearNormRect);
    BOOL showTenWin = showCatalog && self.hudInRun;
    [UIView performWithoutAnimation:^{
        if (showCatalog) {
            CGRect bounds = self.window.bounds;
            CGRect gear = CGRectMake(
                self.gearNormRect.origin.x * bounds.size.width,
                self.gearNormRect.origin.y * bounds.size.height,
                self.gearNormRect.size.width * bounds.size.width,
                self.gearNormRect.size.height * bounds.size.height);
            CGRect safe = UIEdgeInsetsInsetRect(bounds, self.window.safeAreaInsets);
            CGFloat target = MAX(CatalogShortcutTarget, MAX(gear.size.width, gear.size.height));
            CGFloat gap = 4.0;
            CGFloat catX = MIN(MAX(CGRectGetMidX(gear) - target * 0.5, CGRectGetMinX(safe)),
                CGRectGetMaxX(safe) - target);
            CGFloat catY = MAX(CGRectGetMinY(safe), CGRectGetMaxY(gear) + gap);
            CGRect catFrame = CGRectMake(catX, catY, target, target);
            CGFloat twRight = MIN(CGRectGetMinX(gear), CGRectGetMinX(catFrame)) - gap;
            CGFloat twX = MAX(CGRectGetMinX(safe), twRight - target);
            CGFloat twY = MIN(MAX(CGRectGetMidY(gear) - target * 0.5, CGRectGetMinY(safe)),
                CGRectGetMaxY(safe) - target);
            CGRect twFrame = CGRectMake(twX, twY, target, target);
            self.entry.frame = catFrame;
            self.tenWinEntry.frame = twFrame;
        }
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
}

- (BOOL)isGameWindow:(UIWindow *)window {
    return window && window.windowLevel == UIWindowLevelNormal && window.rootViewController != nil;
}

- (void)activated:(NSNotification *)notification {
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
    if ([self isGameWindow:self.window]) [self attach:self.window];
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
    NSString *artPath = [NSBundle.mainBundle pathForResource:resource ofType:@"png" inDirectory:@"BPPCatalog"];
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
    [self.entry removeFromSuperview];
    [self.tenWinEntry removeFromSuperview];
    [self.combatClock removeFromSuperview];
    [self.touchObserver.view removeGestureRecognizer:self.touchObserver];
    self.touchObserver = [UITapGestureRecognizer new];
    self.touchObserver.delegate = self;
    self.touchObserver.cancelsTouchesInView = NO;
    self.touchObserver.delaysTouchesBegan = NO;
    self.touchObserver.delaysTouchesEnded = NO;
    [window addGestureRecognizer:self.touchObserver];
    self.window = window;
    self.entry = [self shortcut:@"catalog-shortcut" title:@"图鉴" action:@selector(open)];
    self.tenWinEntry = [self shortcut:@"ten-win-shortcut" title:@"十胜推荐" action:@selector(openTenWin)];
    self.combatClock = [CombatClockView new];
    self.combatClock.hidden = YES;
    self.combatClock.onSpeedTap = ^{ BPPCombatStatusCycleSpeed(); };
    self.combatClock.onPauseTap = ^{ BPPCombatStatusTogglePause(); };
    [window addSubview:self.entry];
    [window addSubview:self.tenWinEntry];
    [window addSubview:self.combatClock];
    [self updateShortcuts];
}

- (void)open {
    [[CoreWebHost sharedHost] openCatalog];
}

- (void)openTenWin {
    [[CoreWebHost sharedHost] openTenWinWithRun:ReadTenWinRun()];
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle bundleWithURL:[NSBundle.mainBundle.privateFrameworksURL
            URLByAppendingPathComponent:@"UnityFramework.framework"]];
        NSError *error = nil;
        if (!bundle.isLoaded && ![bundle loadAndReturnError:&error]) {
            os_log_error(OS_LOG_DEFAULT, "UnityFramework load failed: %{public}@", error);
            return 1;
        }
        Class<UnityLaunch> unityClass = (Class<UnityLaunch>)bundle.principalClass;
        id<UnityLaunch> unity = [unityClass getInstance];
        if (!unity) return 1;
        static CatalogOverlay *overlay;
        overlay = [CatalogOverlay new];
        [overlay install];
        InstallEncounterTooltips();
        [unity setExecuteHeader:&_mh_execute_header];
        [unity runUIApplicationMainWithArgc:argc argv:argv];
    }
    return 0;
}
