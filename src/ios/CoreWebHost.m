#import "CoreWebHost.h"
#import "CatalogServer.h"
#import <os/log.h>

NSNotificationName const BPPWebHostDidResetNotification = @"BPPWebHostDidResetNotification";

static NSString *const HeroPreference = @"BPP.Catalog.Hero";
static const NSTimeInterval LobbyEvictDelay = 2.0;

typedef NS_ENUM(NSInteger, BPPHostPanel) {
    BPPHostPanelNone = 0,
    BPPHostPanelCatalog = 1,
    BPPHostPanelTenWin = 2,
};

static UIImage *PlateImage(NSString *name) {
    static NSMutableDictionary<NSString *, UIImage *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });
    UIImage *cached = cache[name];
    if (cached) return cached;
    NSString *path = [NSBundle.mainBundle pathForResource:name ofType:@"png" inDirectory:@"BPPCatalog/art"];
    UIImage *raw = path ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!raw || !raw.CGImage) return nil;
    UIImage *scaled = [UIImage imageWithCGImage:raw.CGImage scale:40.0 / 7.0 orientation:UIImageOrientationUp];
    UIImage *resizable = [scaled resizableImageWithCapInsets:UIEdgeInsetsMake(7.0, 7.0, 7.0, 7.0)
                                                resizingMode:UIImageResizingModeStretch];
    if (resizable) cache[name] = resizable;
    return resizable;
}

static CGRect CloseButtonFrameForTenWin(BOOL tenWin, CGRect bounds, UIEdgeInsets safe, UIFont *font) {
    if (tenWin) {
        CGFloat top = MAX(8.0, safe.top);
        CGFloat left = MAX(12.0, safe.left);
        CGFloat right = MAX(12.0, safe.right);
        CGFloat contentW = MAX(bounds.size.width - left - right, 0.0);
        CGFloat rail = MIN(MAX(contentW * 0.27, 144.0), 260.0);
        CGFloat w = MIN(MAX(rail * 0.29, 44.0), 68.0);
        CGFloat h = MAX(44.0, bounds.size.height * 0.12);
        return CGRectMake(bounds.size.width - right - w, top, w, h);
    }
    CGFloat inset = MIN(MAX(bounds.size.width * 0.014, 8.0), 16.0);
    CGFloat top = MAX(inset, safe.top);
    CGFloat right = MAX(inset, safe.right);
    CGFloat textW = [@"返回" sizeWithAttributes:@{
        NSFontAttributeName: font ?: [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold]
    }].width;
    CGFloat w = ceil(textW) + 42.0;
    CGFloat h = 40.0;
    return CGRectMake(bounds.size.width - right - w, top, w, h);
}

@interface BPPLoadingCoverView : UIView
@property(nonatomic) BOOL tenWin;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UILabel *statusLabel;
@end

@implementation BPPLoadingCoverView
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    UIEdgeInsets safe = self.safeAreaInsets;
    self.closeButton.frame = CloseButtonFrameForTenWin(self.tenWin, bounds, safe, self.closeButton.titleLabel.font);
    CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);
    CGSize fit = [self.statusLabel sizeThatFits:CGSizeMake(safeRect.size.width * 0.8, safeRect.size.height)];
    self.statusLabel.frame = CGRectMake(
        CGRectGetMidX(safeRect) - fit.width * 0.5,
        CGRectGetMidY(safeRect) - fit.height * 0.5,
        fit.width,
        fit.height
    );
}
@end

@interface CoreWebHost () <WKScriptMessageHandler, WKNavigationDelegate>
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) CatalogServer *server;
@property(nonatomic) WKWebsiteDataStore *dataStore;
@property(nonatomic) WKWebView *webView;
@property(nonatomic) NSURL *hostURL;
@property(nonatomic) BOOL hostLoaded;
@property(nonatomic) BOOL pendingRunEncounters;

@property(nonatomic) BPPHostPanel activePanel;
@property(nonatomic) BOOL catalogReady;
@property(nonatomic) BOOL catalogOpening;
@property(nonatomic) BOOL tenWinReady;
@property(nonatomic) BOOL tenWinOpening;
@property(nonatomic) NSDictionary *tenWinRun;
@property(nonatomic) NSMutableArray<NSDictionary *> *tenWinQueries;

@property(nonatomic) UIView *loadingCover;
@property(nonatomic) UIButton *errorBack;
@property(nonatomic) UILabel *loadingStatus;

@property(nonatomic) NSTimeInterval openedAt;
@property(nonatomic) NSNumber *documentMs;
@property(nonatomic) NSUInteger openCount;

@property(nonatomic) BOOL inRun;
@property(nonatomic) NSTimeInterval lobbyTransitionAt;
@property(nonatomic) dispatch_queue_t logQueue;
@end

@implementation CoreWebHost

+ (instancetype)sharedHost {
    static CoreWebHost *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [CoreWebHost new]; });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
        _server = [[CatalogServer alloc] initWithDirectory:directory];
        _hostURL = [NSURL URLWithString:@"host.html" relativeToURL:_server.pageURL].absoluteURL;
        _dataStore = WKWebsiteDataStore.nonPersistentDataStore;
        _logQueue = dispatch_queue_create("com.bazaar.bpp.host-logs",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(memoryWarning:)
                                                   name:UIApplicationDidReceiveMemoryWarningNotification
                                                 object:nil];
    }
    return self;
}

- (BOOL)isAnyPanelVisible {
    return self.activePanel != BPPHostPanelNone;
}

- (WKWebView *)encounterWebView {
    return self.hostLoaded ? self.webView : nil;
}

- (NSString *)pageTitleForTenWin:(BOOL)tenWin {
    return tenWin ? @"十胜推荐" : @"图鉴";
}

- (void)showLoadStatus:(NSString *)message {
    self.loadingStatus.text = message;
    os_log_error(OS_LOG_DEFAULT, "BPP catalog load: %{public}@", message);
}

- (UIButton *)fallbackButton:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor colorWithRed:.98 green:.89 blue:.70 alpha:1] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.backgroundColor = [UIColor colorWithRed:.24 green:.13 blue:.05 alpha:.97];
    button.layer.cornerRadius = 8;
    button.layer.borderWidth = 1;
    button.layer.borderColor = [UIColor colorWithRed:.48 green:.32 blue:.17 alpha:1].CGColor;
    button.translatesAutoresizingMaskIntoConstraints = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIButton *)plateCloseButtonForTenWin:(BOOL)tenWin action:(SEL)action {
    UIImage *normal = PlateImage(@"control-normal");
    UIImage *selected = PlateImage(@"control-selected");
    if (!normal) {
        UIButton *fallback = [self fallbackButton:tenWin ? @"×" : @"返回" action:action];
        fallback.accessibilityLabel = tenWin ? @"关闭" : @"返回";
        return fallback;
    }
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:tenWin ? @"×" : @"返回" forState:UIControlStateNormal];
    UIColor *normalColor = tenWin
        ? [UIColor colorWithRed:0.949 green:0.894 blue:0.776 alpha:1.0]
        : [UIColor colorWithRed:0.961 green:0.890 blue:0.729 alpha:1.0];
    UIColor *activeColor = [UIColor colorWithRed:1.0 green:0.953 blue:0.839 alpha:1.0];
    [button setTitleColor:normalColor forState:UIControlStateNormal];
    [button setTitleColor:activeColor forState:UIControlStateHighlighted];
    button.titleLabel.font = [UIFont systemFontOfSize:tenWin ? 28.0 : 17.0 weight:UIFontWeightSemibold];
    [button setBackgroundImage:normal forState:UIControlStateNormal];
    if (selected) [button setBackgroundImage:selected forState:UIControlStateHighlighted];
    button.accessibilityLabel = tenWin ? @"关闭" : @"返回";
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)clearCovers {
    [self.errorBack removeFromSuperview];
    self.errorBack = nil;
    [self.loadingCover removeFromSuperview];
    self.loadingCover = nil;
    self.loadingStatus = nil;
}

- (void)showLoadingCover:(NSString *)text forTenWin:(BOOL)tenWin {
    [self clearCovers];
    if (!self.window) return;
    BPPLoadingCoverView *cover = [[BPPLoadingCoverView alloc] initWithFrame:self.window.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.backgroundColor = [UIColor colorWithRed:.055 green:.039 blue:.027 alpha:1];
    cover.tenWin = tenWin;

    UILabel *label = [UILabel new];
    label.textColor = [UIColor colorWithRed:.95 green:.89 blue:.73 alpha:1];
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.text = text;
    self.loadingStatus = label;

    UIButton *back = [self plateCloseButtonForTenWin:tenWin action:@selector(cancelPendingPanel)];
    cover.statusLabel = label;
    cover.closeButton = back;

    [cover addSubview:label];
    [cover addSubview:back];
    self.loadingCover = cover;
    [UIView performWithoutAnimation:^{
        [self.window addSubview:cover];
        [cover setNeedsLayout];
        [cover layoutIfNeeded];
    }];
}

- (void)showErrorBackForTenWin:(BOOL)tenWin {
    if (self.errorBack || !self.window) return;
    UIButton *back = [self plateCloseButtonForTenWin:tenWin action:@selector(cancelPendingPanel)];
    back.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.errorBack = back;
    [UIView performWithoutAnimation:^{
        back.frame = CloseButtonFrameForTenWin(tenWin, self.window.bounds, self.window.safeAreaInsets,
            back.titleLabel.font);
        [self.window addSubview:back];
    }];
}

- (void)ensureWebView {
    if (self.webView) {
        if (self.window && self.webView.superview != self.window) {
            [UIView performWithoutAnimation:^{
                self.webView.frame = self.window.bounds;
                [self.window addSubview:self.webView];
                if (self.loadingCover) [self.window bringSubviewToFront:self.loadingCover];
            }];
        }
        return;
    }
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.ignoresViewportScaleLimits = NO;
    config.websiteDataStore = self.dataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    [config.userContentController addScriptMessageHandler:self name:@"catalog"];
    NSString *script = @"webkit.messageHandlers.catalog.postMessage({ action: 'document' });";
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

    CGRect frame = self.window ? self.window.bounds : CGRectZero;
    WKWebView *web = [[WKWebView alloc] initWithFrame:frame configuration:config];
    web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    web.navigationDelegate = self;
    web.opaque = NO;
    web.hidden = YES;
    web.backgroundColor = [UIColor colorWithRed:.055 green:.039 blue:.027 alpha:1];
    web.pageZoom = 1.0;
    web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    web.scrollView.bounces = NO;
    web.scrollView.bouncesZoom = NO;
    web.scrollView.minimumZoomScale = 1.0;
    web.scrollView.maximumZoomScale = 1.0;
    web.scrollView.zoomScale = 1.0;
    web.scrollView.pinchGestureRecognizer.enabled = NO;

    self.webView = web;
    self.hostLoaded = NO;
    self.catalogReady = NO;
    self.catalogOpening = NO;
    self.tenWinReady = NO;
    self.tenWinOpening = NO;
    if (self.window) {
        [UIView performWithoutAnimation:^{
            web.frame = self.window.bounds;
            [self.window addSubview:web];
            if (self.loadingCover) [self.window bringSubviewToFront:self.loadingCover];
        }];
    }
    [web loadRequest:[NSURLRequest requestWithURL:self.hostURL]];
}

- (void)resetWebView {
    self.activePanel = BPPHostPanelNone;
    self.hostLoaded = NO;
    self.catalogReady = NO;
    self.catalogOpening = NO;
    self.tenWinReady = NO;
    self.tenWinOpening = NO;
    self.tenWinRun = nil;
    self.tenWinQueries = nil;
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"catalog"];
    [self.webView stopLoading];
    [self.webView endEditing:YES];
    self.webView.navigationDelegate = nil;
    [self.webView removeFromSuperview];
    self.webView = nil;
    [self clearCovers];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
}

- (void)attachWindow:(UIWindow *)window {
    if (self.window == window) {
        if (self.webView && window && self.webView.superview != window) {
            [self ensureWebView];
        }
        return;
    }
    [self closeAll];
    self.window = window;
    if (self.webView && window) [self ensureWebView];
}

- (void)setInRun:(BOOL)inRun {
    if (inRun) {
        _inRun = YES;
        self.lobbyTransitionAt = 0;
        return;
    }
    if (_inRun) {
        _inRun = NO;
        self.lobbyTransitionAt = NSProcessInfo.processInfo.systemUptime;
        return;
    }
    if (self.lobbyTransitionAt > 0 && self.activePanel == BPPHostPanelNone &&
        NSProcessInfo.processInfo.systemUptime - self.lobbyTransitionAt >= LobbyEvictDelay) {
        self.lobbyTransitionAt = 0;
        self.pendingRunEncounters = NO;
        if (self.webView) {
            [self resetWebView];
            [self.server purgeMemoryCaches];
            [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
        }
    }
}

- (void)invokeEnsureEncounters {
    if (!self.hostLoaded || !self.webView) return;
    [self.webView evaluateJavaScript:@"globalThis.ensureEncounters?.()" completionHandler:nil];
}

- (void)ensureHostForRun {
    self.pendingRunEncounters = YES;
    if (!self.webView) {
        [self ensureWebView];
    } else if (self.hostLoaded) {
        [self invokeEnsureEncounters];
    }
}

- (void)revealPanelWebView {
    if (!self.window || !self.webView || self.activePanel == BPPHostPanelNone) return;
    [UIView performWithoutAnimation:^{
        self.webView.frame = self.window.bounds;
        [self.window bringSubviewToFront:self.webView];
        self.webView.hidden = NO;
        if (self.loadingCover) [self.window bringSubviewToFront:self.loadingCover];
        if (self.errorBack) [self.window bringSubviewToFront:self.errorBack];
        [self.window layoutIfNeeded];
    }];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
}

- (void)invokeOpenCatalog {
    if (!self.hostLoaded || !self.webView || self.activePanel != BPPHostPanelCatalog || self.catalogOpening) return;
    WKWebView *web = self.webView;
    BOOL wasReady = self.catalogReady;
    NSString *hero = [NSUserDefaults.standardUserDefaults stringForKey:HeroPreference] ?: @"";
    self.catalogOpening = YES;
    [web callAsyncJavaScript:@"await globalThis.openCatalog(hero);"
        arguments:@{@"hero": hero} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            self.catalogOpening = NO;
            if (self.webView != web || self.activePanel != BPPHostPanelCatalog) return;
            if (error) {
                if (wasReady) {
                    [self resetWebView];
                    [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
                    [self openCatalog];
                    return;
                }
                [self showLoadStatus:[NSString stringWithFormat:@"图鉴页面未能打开 (%@ %ld)",
                    error.domain, (long)error.code]];
                if (!self.loadingCover) [self showErrorBackForTenWin:NO];
                return;
            }
            [self revealPanelWebView];
        }];
}

- (void)invokeOpenTenWin {
    if (!self.hostLoaded || !self.webView || self.activePanel != BPPHostPanelTenWin || self.tenWinOpening) return;
    WKWebView *web = self.webView;
    BOOL wasReady = self.tenWinReady;
    NSDictionary *run = self.tenWinRun ?: @{};
    self.tenWinOpening = YES;
    [web callAsyncJavaScript:@"await globalThis.openTenWin(run);"
        arguments:@{@"run": run} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            self.tenWinOpening = NO;
            if (self.webView != web || self.activePanel != BPPHostPanelTenWin) return;
            if (error) {
                if (wasReady) {
                    [self resetWebView];
                    [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
                    [self openTenWinWithRun:run];
                    return;
                }
                [self showLoadStatus:[NSString stringWithFormat:@"十胜推荐页面未能打开 (%@ %ld)",
                    error.domain, (long)error.code]];
                if (!self.loadingCover) [self showErrorBackForTenWin:YES];
                return;
            }
            [self revealPanelWebView];
        }];
}

- (void)openCatalog {
    if (!self.window || self.catalogOpening || self.tenWinOpening || self.isAnyPanelVisible) return;
    self.openedAt = NSProcessInfo.processInfo.systemUptime;
    self.documentMs = nil;
    self.openCount++;
    self.activePanel = BPPHostPanelCatalog;
    if (!self.catalogReady) [self showLoadingCover:@"正在打开图鉴页面…" forTenWin:NO];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
    [self ensureWebView];
    if (self.hostLoaded) [self invokeOpenCatalog];
}

- (void)openTenWinWithRun:(NSDictionary *)run {
    if (!self.window || self.catalogOpening || self.tenWinOpening || self.isAnyPanelVisible) return;
    self.tenWinRun = run ?: @{};
    self.tenWinQueries = [NSMutableArray array];
    self.activePanel = BPPHostPanelTenWin;
    if (!self.tenWinReady) [self showLoadingCover:@"正在打开十胜推荐…" forTenWin:YES];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
    [self ensureWebView];
    if (self.hostLoaded) [self invokeOpenTenWin];
}

- (void)closeActivePanel {
    self.activePanel = BPPHostPanelNone;
    self.catalogOpening = NO;
    self.tenWinOpening = NO;
    [self clearCovers];
    [self.webView endEditing:YES];
    [UIView performWithoutAnimation:^{
        self.webView.hidden = YES;
    }];
    if (self.hostLoaded) {
        [self.webView evaluateJavaScript:@"globalThis.hidePanels?.()" completionHandler:nil];
    }
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
}

- (void)cancelPendingPanel {
    BOOL hadLoadFailure = !self.hostLoaded && !self.inRun;
    [self closeActivePanel];
    if (hadLoadFailure) [self resetWebView];
}

- (void)closeAll {
    self.pendingRunEncounters = NO;
    [self resetWebView];
}

- (void)memoryWarning:(NSNotification *)notification {
    [self.server purgeMemoryCaches];
    if (self.activePanel != BPPHostPanelNone) return;
    if (!self.inRun) {
        self.pendingRunEncounters = NO;
        [self resetWebView];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
        return;
    }
    self.catalogReady = NO;
    self.tenWinReady = NO;
    if (self.hostLoaded && self.webView) {
        [self.webView evaluateJavaScript:@"globalThis.trimMemory?.('inRun')" completionHandler:nil];
    }
}

- (void)reportEncounterBridgeErrorForWebView:(WKWebView *)webView {
    if (webView != self.webView || self.activePanel != BPPHostPanelNone) return;
    [self resetWebView];
    [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
}

- (void)recordTenWin:(NSDictionary *)query {
    if (!self.tenWinQueries) self.tenWinQueries = [NSMutableArray array];
    if (self.tenWinQueries.count == 32) [self.tenWinQueries removeObjectAtIndex:0];
    [self.tenWinQueries addObject:query];
    NSDictionary *runSnapshot = [self.tenWinRun copy] ?: @{};
    NSArray *queriesSnapshot = [self.tenWinQueries copy];
    dispatch_async(self.logQueue, ^{
        NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
            inDomains:NSUserDomainMask].firstObject;
        NSURL *directory = [support URLByAppendingPathComponent:@"BazaarRecommendation" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *path = [directory URLByAppendingPathComponent:@"BPPTenWin.json"];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{
            @"build": @BPP_BUILD_MARKER, @"run": runSnapshot, @"queries": queriesSnapshot
        } options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToURL:path atomically:YES];
    });
}

- (void)saveTiming:(NSDictionary *)timing {
    NSMutableDictionary *sample = [NSMutableDictionary dictionaryWithDictionary:timing];
    sample[@"build"] = @BPP_BUILD_MARKER;
    sample[@"open"] = @(self.openCount);
    if (self.documentMs) sample[@"webKitDocumentMs"] = self.documentMs;
    sample[@"firstFrameMs"] = @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000);
    dispatch_async(self.logQueue, ^{
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *path = [caches URLByAppendingPathComponent:@"BPPCatalogTimings.json"];
        NSDictionary *existing = [NSJSONSerialization JSONObjectWithData:
            [NSData dataWithContentsOfURL:path] ?: [NSData data] options:0 error:nil];
        NSMutableArray *opens = [[existing isKindOfClass:NSDictionary.class] &&
            [existing[@"opens"] isKindOfClass:NSArray.class] ? existing[@"opens"] : @[] mutableCopy];
        if (opens.count >= 16) [opens removeObjectsInRange:NSMakeRange(0, opens.count - 15)];
        [opens addObject:sample];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{
            @"build": @BPP_BUILD_MARKER, @"latest": sample, @"opens": opens
        } options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToURL:path atomically:YES];
    });
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL local = [action.request.URL isEqual:self.hostURL] && action.targetFrame.isMainFrame;
    if (!local && webView == self.webView && self.activePanel != BPPHostPanelNone) {
        BOOL isTenWin = (self.activePanel == BPPHostPanelTenWin);
        if (self.loadingStatus) {
            [self showLoadStatus:[[self pageTitleForTenWin:isTenWin] stringByAppendingString:@"导航被取消"]];
        }
    }
    decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (webView != self.webView) return;
    self.hostLoaded = YES;
    if (self.pendingRunEncounters) [self invokeEnsureEncounters];
    if (self.activePanel == BPPHostPanelCatalog) [self invokeOpenCatalog];
    else if (self.activePanel == BPPHostPanelTenWin) [self invokeOpenTenWin];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView != self.webView || error.code == NSURLErrorCancelled) return;
    self.hostLoaded = NO;
    if (self.activePanel != BPPHostPanelNone) {
        BOOL isTenWin = (self.activePanel == BPPHostPanelTenWin);
        [self showLoadStatus:[NSString stringWithFormat:@"%@页面未能打开 (%@ %ld)",
            [self pageTitleForTenWin:isTenWin], error.domain, (long)error.code]];
        if (!self.loadingCover) [self showErrorBackForTenWin:isTenWin];
    } else {
        [self resetWebView];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
    }
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView != self.webView || error.code == NSURLErrorCancelled) return;
    self.hostLoaded = NO;
    if (self.activePanel == BPPHostPanelNone) {
        [self resetWebView];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigation
decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigation.response;
    if (navigation.isForMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response).statusCode != 200) {
        if (webView == self.webView && self.activePanel != BPPHostPanelNone) {
            BOOL isTenWin = (self.activePanel == BPPHostPanelTenWin);
            [self showLoadStatus:[[self pageTitleForTenWin:isTenWin] stringByAppendingString:@"页面资源无法读取"]];
            if (!self.loadingCover) [self showErrorBackForTenWin:isTenWin];
        }
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView != self.webView) return;
    BPPHostPanel active = self.activePanel;
    NSDictionary *runSnapshot = self.tenWinRun;
    [self resetWebView];
    [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
    if (active == BPPHostPanelCatalog) {
        [self openCatalog];
    } else if (active == BPPHostPanelTenWin) {
        [self openTenWinWithRun:runSnapshot ?: @{}];
    }
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.webView != self.webView || !message.frameInfo.isMainFrame ||
        ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *payload = message.body;
    NSString *action = payload[@"action"];
    if ([action isEqual:@"document"]) {
        self.documentMs = @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000);
    } else if ([action isEqual:@"timing"] && [payload[@"timing"] isKindOfClass:NSDictionary.class]) {
        [self saveTiming:payload[@"timing"]];
    } else if ([action isEqual:@"ready"]) {
        NSString *panel = payload[@"panel"];
        BOOL isTenWin = [panel isEqual:@"tenWin"] || (!panel && self.activePanel == BPPHostPanelTenWin);
        if (isTenWin) self.tenWinReady = YES;
        else self.catalogReady = YES;
        if ((isTenWin && self.activePanel == BPPHostPanelTenWin) ||
            (!isTenWin && self.activePanel == BPPHostPanelCatalog)) {
            [UIView performWithoutAnimation:^{
                [self clearCovers];
            }];
            [self revealPanelWebView];
            if (!isTenWin) {
                os_log_info(OS_LOG_DEFAULT, "BPP catalog shared Core active, build %{public}@", @BPP_BUILD_MARKER);
            }
        }
    } else if ([action isEqual:@"snapshot"]) {
        id revision = payload[@"revision"];
        if ([revision isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:revision])
            os_log_info(OS_LOG_DEFAULT, "BPP catalog using game cache, revision %{public}@", revision);
    } else if ([action isEqual:@"cacheTenWin"] && [payload[@"corpus"] isKindOfClass:NSString.class]) {
        [self.server saveTenWinCorpus:payload[@"corpus"]];
    } else if ([action isEqual:@"tenWinQuery"] && [payload[@"query"] isKindOfClass:NSDictionary.class]) {
        [self recordTenWin:payload[@"query"]];
    } else if ([action isEqual:@"close"]) {
        NSString *panel = payload[@"panel"];
        BOOL isCatalog = [panel isEqual:@"catalog"] || (!panel && self.activePanel == BPPHostPanelCatalog);
        if (isCatalog) {
            id hero = payload[@"hero"];
            if ([hero isKindOfClass:NSString.class] && [hero length] > 0 && [hero length] < 32)
                [NSUserDefaults.standardUserDefaults setObject:hero forKey:HeroPreference];
        }
        [self closeActivePanel];
    }
}

@end
