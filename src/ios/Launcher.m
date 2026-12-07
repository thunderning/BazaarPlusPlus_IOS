#import "CatalogServer.h"
#import "CombatClockView.h"
#import "CombatStatus.h"
#import "GameEncounters.h"
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <mach-o/ldsyms.h>
#import <os/log.h>

@protocol UnityLaunch
+ (id<UnityLaunch>)getInstance;
- (void)setExecuteHeader:(const struct mach_header_64 *)header;
- (void)runUIApplicationMainWithArgc:(int)argc argv:(char **)argv;
@end

static NSString *const HeroPreference = @"BPP.Catalog.Hero";
static const CGFloat CatalogShortcutTarget = 44;
static const CGFloat CatalogShortcutArtwork = 32;

@interface CatalogOverlay : NSObject <WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate>
@property(nonatomic) UITapGestureRecognizer *touchObserver;
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) UIButton *entry;
@property(nonatomic) UIButton *tenWinEntry;

@property(nonatomic) WKWebView *catalogWeb;
@property(nonatomic) UIView *catalogLoadingCover;
@property(nonatomic) UIButton *catalogErrorBack;
@property(nonatomic) UILabel *catalogLoadingStatus;
@property(nonatomic) NSURL *catalogPage;
@property(nonatomic) BOOL catalogReady;
@property(nonatomic) BOOL catalogOpening;

@property(nonatomic) WKWebView *tenWinWeb;
@property(nonatomic) UIView *tenWinLoadingCover;
@property(nonatomic) UIButton *tenWinErrorBack;
@property(nonatomic) UILabel *tenWinLoadingStatus;
@property(nonatomic) NSURL *tenWinPage;
@property(nonatomic) BOOL tenWinReady;
@property(nonatomic) BOOL tenWinOpening;
@property(nonatomic) NSDictionary *tenWinRun;
@property(nonatomic) NSMutableArray<NSDictionary *> *tenWinQueries;

@property(nonatomic) CatalogServer *server;
@property(nonatomic) NSTimeInterval openedAt;
@property(nonatomic) NSNumber *documentMs;
@property(nonatomic) NSUInteger openCount;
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

- (void)showLoadStatus:(NSString *)message forTenWin:(BOOL)tenWin {
    UILabel *label = tenWin ? self.tenWinLoadingStatus : self.catalogLoadingStatus;
    label.text = message;
    os_log_error(OS_LOG_DEFAULT, "BPP catalog load: %{public}@", message);
}

- (NSString *)pageTitleForTenWin:(BOOL)tenWin {
    return tenWin ? @"十胜推荐" : @"图鉴";
}

- (void)install {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyWindowChanged:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(activated:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(memoryWarning:) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    [center addObserver:self selector:@selector(itemTooltipVisibilityChanged:) name:BPPItemTooltipVisibilityChanged object:nil];
    [center addObserver:self selector:@selector(shortcutHudChanged:) name:BPPShortcutHudChanged object:nil];
    [center addObserver:self selector:@selector(combatClockChanged:) name:BPPCombatClockChanged object:nil];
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

- (void)updateCombatClock {
    if (!self.combatClock) return;
    BOOL panelOpen = [self isAnyPanelVisible];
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
        if (show && !panelOpen) {
            [self.window bringSubviewToFront:self.combatClock];
        }
    }];
}

- (BOOL)isAnyPanelVisible {
    return (self.catalogWeb && !self.catalogWeb.hidden) || (self.tenWinWeb && !self.tenWinWeb.hidden);
}

- (void)updateShortcuts {
    BOOL panelOpen = [self isAnyPanelVisible];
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
            [self.window bringSubviewToFront:self.entry];
            if (showTenWin) [self.window bringSubviewToFront:self.tenWinEntry];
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
        [self updateShortcuts];
        return;
    }
    [self closeAll];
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

- (WKWebView *)newWebViewWithConfiguration:(WKWebViewConfiguration *)config {
    WKWebView *web = [[WKWebView alloc] initWithFrame:self.window.bounds configuration:config];
    web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    web.navigationDelegate = self;
    web.opaque = NO;
    web.backgroundColor = [UIColor colorWithRed:.055 green:.039 blue:.027 alpha:1];
    web.pageZoom = 1.0;
    web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    web.scrollView.bounces = NO;
    web.scrollView.bouncesZoom = NO;
    web.scrollView.minimumZoomScale = 1.0;
    web.scrollView.maximumZoomScale = 1.0;
    web.scrollView.zoomScale = 1.0;
    web.scrollView.pinchGestureRecognizer.enabled = NO;
    return web;
}

- (void)attachOverlayView:(UIView *)view {
    [UIView performWithoutAnimation:^{
        view.frame = self.window.bounds;
        [self.window addSubview:view];
        [self.window layoutIfNeeded];
    }];
}

- (UIView *)addLoadingCover:(NSString *)text forTenWin:(BOOL)tenWin {
    UIView *cover = [[UIView alloc] initWithFrame:self.window.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.backgroundColor = [UIColor colorWithRed:.055 green:.039 blue:.027 alpha:1];

    UILabel *label = [UILabel new];
    label.textColor = [UIColor colorWithRed:.95 green:.89 blue:.73 alpha:1];
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    if (tenWin) self.tenWinLoadingStatus = label;
    else self.catalogLoadingStatus = label;

    UIButton *back = [self button:tenWin ? @"×" : @"返回"
                           action:tenWin ? @selector(destroyTenWin) : @selector(destroyCatalog)];
    back.accessibilityLabel = tenWin ? @"关闭" : @"返回";

    [cover addSubview:label];
    [cover addSubview:back];
    UILayoutGuide *safe = cover.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [label.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [label.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [label.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:.8],
        [back.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [back.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [back.widthAnchor constraintEqualToConstant:62],
        [back.heightAnchor constraintEqualToConstant:44],
    ]];
    [UIView performWithoutAnimation:^{
        [self.window addSubview:cover];
        [self.window layoutIfNeeded];
    }];
    return cover;
}

- (WKWebViewConfiguration *)configurationWithScriptKey:(NSString *)key value:(id)initial {
    NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
    if (!self.server) self.server = [[CatalogServer alloc] initWithDirectory:directory];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.ignoresViewportScaleLimits = NO;
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    [config.userContentController addScriptMessageHandler:self name:@"catalog"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:initial options:NSJSONWritingFragmentsAllowed error:nil];
    NSString *literal = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:@"globalThis.%@ = %@; "
        "webkit.messageHandlers.catalog.postMessage({ action: 'document' });",
        key, literal ?: @"null"];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    return config;
}

- (void)open {
    if (!self.window || self.catalogOpening || self.tenWinOpening || [self isAnyPanelVisible]) return;
    if (self.tenWinWeb && !self.tenWinReady) [self destroyTenWin];
    self.openedAt = NSProcessInfo.processInfo.systemUptime;
    self.documentMs = nil;
    self.openCount++;
    if (self.catalogWeb && self.catalogReady) {
        WKWebView *web = self.catalogWeb;
        self.catalogOpening = YES;
        [web evaluateJavaScript:@"globalThis.reopenCatalog()" completionHandler:^(id value, NSError *error) {
            self.catalogOpening = NO;
            if (self.catalogWeb != web) return;
            if (error) {
                [self destroyCatalog];
                [self open];
                return;
            }
            if ([self isAnyPanelVisible]) return;
            [UIView performWithoutAnimation:^{
                web.frame = self.window.bounds;
                [self.window bringSubviewToFront:web];
                web.hidden = NO;
                [self.window layoutIfNeeded];
            }];
            [self updateShortcuts];
        }];
        return;
    }
    if (self.catalogWeb && !self.catalogReady) [self destroyCatalog];
    id hero = [NSUserDefaults.standardUserDefaults stringForKey:HeroPreference] ?: @"";
    WKWebViewConfiguration *config = [self configurationWithScriptKey:@"catalogHero" value:hero];
    self.catalogPage = self.server.pageURL;
    self.catalogReady = NO;
    self.catalogWeb = [self newWebViewWithConfiguration:config];
    [self attachOverlayView:self.catalogWeb];
    self.catalogLoadingCover = [self addLoadingCover:@"正在打开图鉴页面…" forTenWin:NO];
    [self updateShortcuts];
    [self.catalogWeb loadRequest:[NSURLRequest requestWithURL:self.catalogPage]];
}

- (void)openTenWin {
    if (!self.window || self.catalogOpening || self.tenWinOpening || [self isAnyPanelVisible]) return;
    if (self.catalogWeb && !self.catalogReady) [self destroyCatalog];
    NSDictionary *run = ReadTenWinRun();
    self.tenWinRun = run;
    self.tenWinQueries = [NSMutableArray array];
    if (self.tenWinWeb && self.tenWinReady) {
        WKWebView *web = self.tenWinWeb;
        self.tenWinOpening = YES;
        [web callAsyncJavaScript:@"globalThis.reopenTenWin(run);"
            arguments:@{@"run": run} inFrame:nil inContentWorld:WKContentWorld.pageWorld
            completionHandler:^(id value, NSError *error) {
                self.tenWinOpening = NO;
                if (self.tenWinWeb != web) return;
                if (error) {
                    [self destroyTenWin];
                    [self openTenWin];
                    return;
                }
                if ([self isAnyPanelVisible]) return;
                [UIView performWithoutAnimation:^{
                    web.frame = self.window.bounds;
                    [self.window bringSubviewToFront:web];
                    web.hidden = NO;
                    [self.window layoutIfNeeded];
                }];
                [self updateShortcuts];
            }];
        return;
    }
    if (self.tenWinWeb) [self destroyTenWin];
    WKWebViewConfiguration *config = [self configurationWithScriptKey:@"tenWinRun" value:run];
    self.tenWinPage = [NSURL URLWithString:@"ten-win.html" relativeToURL:self.server.pageURL].absoluteURL;
    self.tenWinReady = NO;
    self.tenWinWeb = [self newWebViewWithConfiguration:config];
    [self attachOverlayView:self.tenWinWeb];
    self.tenWinLoadingCover = [self addLoadingCover:@"正在打开十胜推荐…" forTenWin:YES];
    [self updateShortcuts];
    [self.tenWinWeb loadRequest:[NSURLRequest requestWithURL:self.tenWinPage]];
}

- (void)showErrorBackForTenWin:(BOOL)tenWin {
    UIButton *existing = tenWin ? self.tenWinErrorBack : self.catalogErrorBack;
    if (existing) return;
    UIButton *back = [self button:tenWin ? @"×" : @"返回"
                           action:tenWin ? @selector(destroyTenWin) : @selector(destroyCatalog)];
    back.accessibilityLabel = tenWin ? @"关闭" : @"返回";
    if (tenWin) self.tenWinErrorBack = back;
    else self.catalogErrorBack = back;
    [UIView performWithoutAnimation:^{
        [self.window addSubview:back];
        UILayoutGuide *safe = self.window.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [back.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
            [back.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
            [back.widthAnchor constraintEqualToConstant:62],
            [back.heightAnchor constraintEqualToConstant:44],
        ]];
        [self.window layoutIfNeeded];
    }];
}

- (void)recordTenWin:(NSDictionary *)query {
    if (self.tenWinQueries.count == 32) [self.tenWinQueries removeObjectAtIndex:0];
    [self.tenWinQueries addObject:query];
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
        inDomains:NSUserDomainMask].firstObject;
    NSURL *directory = [support URLByAppendingPathComponent:@"BazaarRecommendation" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *record = @{@"build": @BPP_BUILD_MARKER, @"time": @([NSDate date].timeIntervalSince1970),
        @"run": self.tenWinRun, @"queries": self.tenWinQueries};
    NSData *json = [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingPrettyPrinted error:nil];
    [json writeToURL:[directory URLByAppendingPathComponent:@"BPPTenWin.json"] atomically:YES];
}

- (void)saveTiming:(NSDictionary *)timing {
    NSMutableDictionary *sample = [@{@"build": @BPP_BUILD_MARKER, @"open": @(self.openCount),
        @"firstFrameMs": @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000)} mutableCopy];
    if (self.documentMs) sample[@"webKitDocumentMs"] = self.documentMs;
    for (NSString *key in @[@"coreInitMs", @"coreOpenMs", @"bundledCatalogMs", @"gameDatabaseMs",
                            @"gameCatalogMs", @"gameProjectionMs", @"renderMs"]) {
        if ([timing[key] isKindOfClass:NSNumber.class]) sample[key] = timing[key];
    }
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *path = [caches URLByAppendingPathComponent:@"BPPCatalogTimings.json"];
    if (!path) return;
    NSData *previous = [NSData dataWithContentsOfURL:path];
    id saved = previous ? [NSJSONSerialization JSONObjectWithData:previous options:NSJSONReadingMutableContainers error:nil] : nil;
    NSMutableArray *samples = [saved isKindOfClass:NSMutableArray.class] ? saved : [NSMutableArray array];
    if (samples.count >= 24) [samples removeObjectsInRange:NSMakeRange(0, samples.count - 23)];
    [samples addObject:sample];
    NSData *data = [NSJSONSerialization dataWithJSONObject:samples options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToURL:path atomically:YES];
}

- (void)closeCatalog {
    if (self.catalogReady && self.catalogWeb) {
        [self.catalogWeb endEditing:YES];
        [self.catalogErrorBack removeFromSuperview];
        self.catalogErrorBack = nil;
        [self.catalogLoadingCover removeFromSuperview];
        self.catalogLoadingCover = nil;
        self.catalogLoadingStatus = nil;
        [UIView performWithoutAnimation:^{
            self.catalogWeb.hidden = YES;
        }];
        [self updateShortcuts];
    } else {
        [self destroyCatalog];
    }
}

- (void)destroyCatalog {
    self.catalogOpening = NO;
    self.catalogReady = NO;
    [self.catalogWeb.configuration.userContentController removeScriptMessageHandlerForName:@"catalog"];
    [self.catalogWeb stopLoading];
    [self.catalogWeb endEditing:YES];
    self.catalogWeb.navigationDelegate = nil;
    [self.catalogWeb removeFromSuperview];
    self.catalogWeb = nil;
    [self.catalogErrorBack removeFromSuperview];
    self.catalogErrorBack = nil;
    [self.catalogLoadingCover removeFromSuperview];
    self.catalogLoadingCover = nil;
    self.catalogLoadingStatus = nil;
    self.catalogPage = nil;
    [self updateShortcuts];
}

- (void)closeTenWin {
    if (self.tenWinReady && self.tenWinWeb) {
        [self.tenWinWeb endEditing:YES];
        [self.tenWinErrorBack removeFromSuperview];
        self.tenWinErrorBack = nil;
        [self.tenWinLoadingCover removeFromSuperview];
        self.tenWinLoadingCover = nil;
        self.tenWinLoadingStatus = nil;
        [UIView performWithoutAnimation:^{
            self.tenWinWeb.hidden = YES;
        }];
        [self updateShortcuts];
    } else {
        [self destroyTenWin];
    }
}

- (void)destroyTenWin {
    self.tenWinOpening = NO;
    self.tenWinReady = NO;
    [self.tenWinWeb.configuration.userContentController removeScriptMessageHandlerForName:@"catalog"];
    [self.tenWinWeb stopLoading];
    [self.tenWinWeb endEditing:YES];
    self.tenWinWeb.navigationDelegate = nil;
    [self.tenWinWeb removeFromSuperview];
    self.tenWinWeb = nil;
    [self.tenWinErrorBack removeFromSuperview];
    self.tenWinErrorBack = nil;
    [self.tenWinLoadingCover removeFromSuperview];
    self.tenWinLoadingCover = nil;
    self.tenWinLoadingStatus = nil;
    self.tenWinPage = nil;
    self.tenWinRun = nil;
    self.tenWinQueries = nil;
    [self updateShortcuts];
}

- (void)closeAll {
    [self destroyCatalog];
    [self destroyTenWin];
}

- (void)memoryWarning:(NSNotification *)notification {
    if (self.catalogWeb.hidden) [self destroyCatalog];
    if (self.tenWinWeb.hidden) [self destroyTenWin];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL isTenWin = (webView == self.tenWinWeb);
    BOOL isCatalog = (webView == self.catalogWeb);
    NSURL *expected = isTenWin ? self.tenWinPage : isCatalog ? self.catalogPage : nil;
    BOOL local = expected && [action.request.URL isEqual:expected] && action.targetFrame.isMainFrame;
    if (!local && (isTenWin || isCatalog)) {
        UILabel *status = isTenWin ? self.tenWinLoadingStatus : self.catalogLoadingStatus;
        if (status) [self showLoadStatus:[[self pageTitleForTenWin:isTenWin] stringByAppendingString:@"导航被取消"] forTenWin:isTenWin];
    }
    decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    BOOL isTenWin = (webView == self.tenWinWeb);
    BOOL isCatalog = (webView == self.catalogWeb);
    if ((isTenWin || isCatalog) && error.code != NSURLErrorCancelled) {
        [self showLoadStatus:[NSString stringWithFormat:@"%@页面未能打开 (%@ %ld)",
            [self pageTitleForTenWin:isTenWin], error.domain, (long)error.code] forTenWin:isTenWin];
        UIView *cover = isTenWin ? self.tenWinLoadingCover : self.catalogLoadingCover;
        if (!cover) [self showErrorBackForTenWin:isTenWin];
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigation
decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigation.response;
    BOOL isTenWin = (webView == self.tenWinWeb);
    BOOL isCatalog = (webView == self.catalogWeb);
    if (navigation.isForMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response).statusCode != 200) {
        if (isTenWin || isCatalog) {
            [self showLoadStatus:[[self pageTitleForTenWin:isTenWin] stringByAppendingString:@"页面资源无法读取"]
                       forTenWin:isTenWin];
            UIView *cover = isTenWin ? self.tenWinLoadingCover : self.catalogLoadingCover;
            if (!cover) [self showErrorBackForTenWin:isTenWin];
        }
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView == self.catalogWeb) [self destroyCatalog];
    else if (webView == self.tenWinWeb) [self destroyTenWin];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *payload = message.body;
    if (message.webView == self.tenWinWeb) {
        if ([payload[@"action"] isEqual:@"ready"]) {
            self.tenWinReady = YES;
            [UIView performWithoutAnimation:^{
                [self.tenWinErrorBack removeFromSuperview];
                self.tenWinErrorBack = nil;
                [self.tenWinLoadingCover removeFromSuperview];
                self.tenWinLoadingCover = nil;
                self.tenWinLoadingStatus = nil;
            }];
        } else if ([payload[@"action"] isEqual:@"close"]) {
            [self closeTenWin];
        } else if ([payload[@"action"] isEqual:@"cacheTenWin"] &&
                   [payload[@"corpus"] isKindOfClass:NSString.class]) {
            [self.server saveTenWinCorpus:payload[@"corpus"]];
        } else if ([payload[@"action"] isEqual:@"tenWinQuery"] &&
                   [payload[@"query"] isKindOfClass:NSDictionary.class]) {
            [self recordTenWin:payload[@"query"]];
        }
        return;
    }
    if (message.webView != self.catalogWeb) return;
    if ([payload[@"action"] isEqual:@"document"]) {
        self.documentMs = @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000);
    } else if ([payload[@"action"] isEqual:@"timing"] && [payload[@"timing"] isKindOfClass:NSDictionary.class]) {
        [self saveTiming:payload[@"timing"]];
    } else if ([payload[@"action"] isEqual:@"ready"]) {
        self.catalogReady = YES;
        [UIView performWithoutAnimation:^{
            [self.catalogErrorBack removeFromSuperview];
            self.catalogErrorBack = nil;
            [self.catalogLoadingCover removeFromSuperview];
            self.catalogLoadingCover = nil;
            self.catalogLoadingStatus = nil;
        }];
        os_log_info(OS_LOG_DEFAULT, "BPP catalog shared Core active, build %{public}@", @BPP_BUILD_MARKER);
    } else if ([payload[@"action"] isEqual:@"snapshot"]) {
        id revision = payload[@"revision"];
        if ([revision isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:revision])
            os_log_info(OS_LOG_DEFAULT, "BPP catalog using game cache, revision %{public}@", revision);
    } else if ([payload[@"action"] isEqual:@"close"]) {
        id hero = payload[@"hero"];
        if ([hero isKindOfClass:NSString.class] && [hero length] > 0 && [hero length] < 32)
            [NSUserDefaults.standardUserDefaults setObject:hero forKey:HeroPreference];
        [self closeCatalog];
    }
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
