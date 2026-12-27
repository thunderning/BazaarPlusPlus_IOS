#import "CoreWebHost.h"
#import "CatalogServer.h"
#import "History.h"
#import "GameEncounters.h"
#import "PluginBundle.h"
#import "UnityRuntime.h"
#import "DiagnosticExport.h"
#import "DisplayTuning.h"
#import "QoL.h"
#include <sys/sysctl.h>

NSNotificationName const BPPWebHostDidResetNotification = @"BPPWebHostDidResetNotification";

static NSString *const HeroPreference = @"BPP.Catalog.Hero";
static const NSTimeInterval LobbyEvictDelay = 2.0;

typedef NS_ENUM(NSInteger, BPPHostPanel) {
    BPPHostPanelNone = 0,
    BPPHostPanelCatalog = 1,
    BPPHostPanelTenWin = 2,
    BPPHostPanelHistory = 3,
};

static UIImage *PlateImage(NSString *name) {
    static NSMutableDictionary<NSString *, UIImage *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });
    UIImage *cached = cache[name];
    if (cached) return cached;
    NSString *path = BPPResourcePath([NSString stringWithFormat:@"art/%@.png", name]);
    UIImage *raw = path ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!raw || !raw.CGImage) return nil;
    UIImage *scaled = [UIImage imageWithCGImage:raw.CGImage scale:40.0 / 7.0 orientation:UIImageOrientationUp];
    UIImage *resizable = [scaled resizableImageWithCapInsets:UIEdgeInsetsMake(7.0, 7.0, 7.0, 7.0)
                                                resizingMode:UIImageResizingModeStretch];
    if (resizable) cache[name] = resizable;
    return resizable;
}

static CGRect CloseButtonFrame(BPPHostPanel panel, CGRect bounds, UIEdgeInsets safe, UIFont *font) {
    if (panel == BPPHostPanelHistory) {
        // Keep in sync with the reserved 44px slot in history.css at pageZoom 1.
        return CGRectMake(CGRectGetMaxX(bounds) - MAX(12.0, safe.right) - 44.0,
                          CGRectGetMinY(bounds) + MAX(8.0, safe.top), 44.0, 44.0);
    }
    if (panel == BPPHostPanelTenWin) {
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
@property(nonatomic) BPPHostPanel panel;
@property(nonatomic) BOOL contentVisible;
@property(nonatomic, copy) NSString *historyLayout;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UILabel *statusLabel;
@end

@implementation BPPLoadingCoverView
- (void)setContentVisible:(BOOL)visible {
    _contentVisible = visible;
    if (!visible) self.historyLayout = nil;
    self.statusLabel.hidden = visible;
    self.opaque = !visible;
    self.backgroundColor = visible ? UIColor.clearColor : [UIColor colorWithRed:.055 green:.039 blue:.027 alpha:1];
}

// History keeps its original UIKit close button. Pass all other touches to WebKit after reveal.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return self.contentVisible ? CGRectContainsPoint(self.closeButton.frame, point)
                               : [super pointInside:point withEvent:event];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    UIEdgeInsets safe = self.safeAreaInsets;
    self.closeButton.frame = CloseButtonFrame(self.panel, bounds, safe, self.closeButton.titleLabel.font);
    if (self.panel == BPPHostPanelHistory) {
        BOOL skills = [self.historyLayout isEqual:@"skills"];
        BOOL more = [self.historyLayout isEqual:@"more"];
        BOOL round = [self.historyLayout isEqual:@"detail"];
        if (skills || more) {
            CGFloat w = CGRectGetWidth(bounds);
            CGFloat sheet = MIN(.94*w, skills ? MAX(.42*w,330) : MAX(.68*w,520));
            self.closeButton.frame = CGRectMake((w+sheet)*.5-51,
                CGRectGetHeight(bounds)*(skills ? .11 : .04)+7,44,44);
        }
        self.closeButton.layer.cornerRadius = round ? 22 : 5;
        self.closeButton.layer.borderWidth = 1;
        self.closeButton.layer.borderColor = [UIColor colorWithRed:.60 green:.45 blue:.24 alpha:1].CGColor;
        self.closeButton.clipsToBounds = YES;
    }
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

@interface CoreWebHost () <WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate>
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) CatalogServer *server;
@property(nonatomic) WKWebsiteDataStore *dataStore;
@property(nonatomic) WKWebView *webView;
@property(nonatomic) NSURL *hostURL;
@property(nonatomic) BOOL hostLoaded;
@property(nonatomic) BOOL hostScriptReady;
@property(nonatomic) BOOL hasLoadError;
@property(nonatomic) NSUInteger panelRetryCount;
@property(nonatomic) uint64_t navigationGeneration;
@property(nonatomic) BOOL pendingRunEncounters;

@property(nonatomic) BPPHostPanel activePanel;
@property(nonatomic) BOOL catalogReady;
@property(nonatomic) BOOL catalogOpening;
@property(nonatomic) BOOL tenWinReady;
@property(nonatomic) BOOL historyOpening;
@property(nonatomic) BOOL sharingDiagnostics;
@property(nonatomic,copy) NSDictionary *replayFocus;
@property(nonatomic) NSUInteger historyGeneration;
@property(nonatomic) BOOL replayCovered;
@property(nonatomic, copy) NSString *replayLayout;
@property(nonatomic) NSUInteger historyTooltipGeneration;
@property(nonatomic) BOOL tenWinOpening;
@property(nonatomic) NSDictionary *tenWinRun;

@property(nonatomic) BPPLoadingCoverView *loadingCover;
@property(nonatomic) UIButton *errorBack;
@property(nonatomic) UILabel *loadingStatus;

@property(nonatomic) NSTimeInterval openedAt;
@property(nonatomic) NSNumber *documentMs;
@property(nonatomic) NSUInteger openCount;

@property(nonatomic) BOOL inRun;
@property(nonatomic) NSTimeInterval lobbyTransitionAt;
@end

static UIViewController *DiagnosticPresenter(UIWindow *window, UIViewController *vc) {
    if (!window || window.hidden || !vc || vc.isBeingDismissed || vc.isBeingPresented) return nil;
    UIViewController *next = vc.presentedViewController;
    if (!next && [vc isKindOfClass:UINavigationController.class])
        next = ((UINavigationController *)vc).visibleViewController;
    if (!next && [vc isKindOfClass:UITabBarController.class])
        next = ((UITabBarController *)vc).selectedViewController;
    if (next) return DiagnosticPresenter(window, next);
    if (vc.viewIfLoaded.window != window || [vc isKindOfClass:UIAlertController.class] ||
        [vc isKindOfClass:UIActivityViewController.class]) return nil;
    return vc;
}

// Only called on the history queue, where the connection is owned.
static NSNumber *DiagnosticRunCount(void) {
    sqlite3 *db = BPPHistoryDatabase();
    sqlite3_stmt *statement = NULL;
    NSNumber *count = nil;
    if (db && sqlite3_prepare_v2(db, "SELECT count(*) FROM runs_v2", -1, &statement, NULL) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_ROW) count = @(sqlite3_column_int64(statement, 0));
    sqlite3_finalize(statement);
    return count;
}

static NSDictionary *DiagnosticFields(NSDictionary *queue, NSNumber *runs) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *game = NSBundle.mainBundle.infoDictionary;
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    char model[128] = {0};
    size_t length = sizeof(model);
    NSString *machine = sysctlbyname("hw.machine", model, &length, NULL, 0) == 0
        ? [NSString stringWithUTF8String:model] : nil;
    NSMutableDictionary *fields = [@{
        @"pluginVersion":@BPP_PLUGIN_VERSION, @"BPP_BUILD_MARKER":@BPP_BUILD_MARKER,
        @"CFBundleShortVersionString":game[@"CFBundleShortVersionString"] ?: @"unknown",
        @"CFBundleVersion":game[@"CFBundleVersion"] ?: @"unknown",
        @"iOS":[NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion,
            (long)os.minorVersion, (long)os.patchVersion], @"hw.machine":machine ?: @"unknown",
        @"fpsMode":@(BPPFramePreference(defaults)), @"framePriority":@(BPPFramesPreference(defaults)),
        @"previewAlways":@([defaults boolForKey:@"BPPEnchantPreviewAlways"]),
        @"previewFontPercent":@(BPPPreviewPercent(defaults)),
        @"scalePercent":@(ScalePercent([defaults integerForKey:BPPScale])),
        @"rankMode":@(BPPRankPreference(defaults)), @"bilingual":@([defaults boolForKey:BPPNames]),
        @"skillImpact":@(BPPRunSkillPreference(defaults))
    } mutableCopy];
    fields[@"historyRuns"] = runs;
    for (NSString *key in @[@"pending", @"sending", @"done", @"failed"]) fields[key] = queue[key];
    return fields;
}

@implementation CoreWebHost

+ (instancetype)sharedHost {
    static CoreWebHost *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [CoreWebHost new]; });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSString *directory = BPPResourceDirectory();
        _server = [[CatalogServer alloc] initWithDirectory:directory];
        _hostURL = [NSURL URLWithString:@"host.html" relativeToURL:_server.pageURL].absoluteURL;
        _dataStore = WKWebsiteDataStore.nonPersistentDataStore;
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
    return (self.hostLoaded && self.hostScriptReady) ? self.webView : nil;
}

- (NSString *)pageTitleForTenWin:(BOOL)tenWin {
    if (self.activePanel == BPPHostPanelHistory) return @"历史对局";
    return tenWin ? @"十胜推荐" : @"图鉴";
}

- (void)showLoadStatus:(NSString *)message {
    self.loadingStatus.text = message;
    [self.loadingCover setNeedsLayout];
    [self.loadingCover layoutIfNeeded];
}

- (void)recordLoadError:(NSString *)stage panel:(NSString *)panel error:(NSError *)error {
    if (!BPPDebugLogIsEnabled()) return;
    NSString *domain = [error.domain isEqual:NSURLErrorDomain] ? @"url" :
        [error.domain isEqual:WKErrorDomain] ? @"webkit" : @"other";
    BPPDebugLog(@"webhost", [NSString stringWithFormat:
        @"stage=%@ panel=%@ domain=%@ code=%ld loaded=%d ready=%d retry=%lu",
        stage, panel, domain, (long)error.code, self.hostLoaded, self.hostScriptReady,
        (unsigned long)self.panelRetryCount]);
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

- (UIButton *)plateCloseButtonForPanel:(BPPHostPanel)panel action:(SEL)action {
    BOOL tenWin = panel == BPPHostPanelTenWin;
    BOOL history = panel == BPPHostPanelHistory;
    NSString *title = (tenWin || history) ? @"×" : @"返回";
    NSString *label = (tenWin || history) ? @"关闭" : @"返回";
    UIImage *normal = PlateImage(@"control-normal");
    UIImage *selected = PlateImage(@"control-selected");
    if (!normal) {
        UIButton *fallback = [self fallbackButton:title action:action];
        fallback.accessibilityLabel = label;
        return fallback;
    }
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:title forState:UIControlStateNormal];
    UIColor *normalColor = tenWin
        ? [UIColor colorWithRed:0.949 green:0.894 blue:0.776 alpha:1.0]
        : [UIColor colorWithRed:0.961 green:0.890 blue:0.729 alpha:1.0];
    UIColor *activeColor = [UIColor colorWithRed:1.0 green:0.953 blue:0.839 alpha:1.0];
    [button setTitleColor:normalColor forState:UIControlStateNormal];
    [button setTitleColor:activeColor forState:UIControlStateHighlighted];
    button.titleLabel.font = [UIFont systemFontOfSize:history ? 20.0 : (tenWin ? 28.0 : 17.0) weight:UIFontWeightSemibold];
    [button setBackgroundImage:normal forState:UIControlStateNormal];
    if (selected) [button setBackgroundImage:selected forState:UIControlStateHighlighted];
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)clearCovers {
    [self.errorBack removeFromSuperview];
    self.errorBack = nil;
    [self.loadingCover removeFromSuperview];
    self.loadingCover = nil;
    self.loadingStatus = nil;
    self.hasLoadError = NO;
}

- (void)showLoadingCover:(NSString *)text {
    if (self.activePanel == BPPHostPanelHistory && self.loadingCover.panel == BPPHostPanelHistory) {
        self.loadingStatus.text = text;
        self.loadingCover.contentVisible = NO;
        [self.loadingCover setNeedsLayout];
        return;
    }
    [self clearCovers];
    if (!self.window) return;
    BPPLoadingCoverView *cover = [[BPPLoadingCoverView alloc] initWithFrame:self.window.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.panel = self.activePanel;

    UILabel *label = [UILabel new];
    label.textColor = [UIColor colorWithRed:.95 green:.89 blue:.73 alpha:1];
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.text = text;
    self.loadingStatus = label;

    UIButton *back = [self plateCloseButtonForPanel:cover.panel action:@selector(cancelPendingPanel)];
    cover.statusLabel = label;
    cover.contentVisible = NO;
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

- (void)showErrorBack {
    if (self.errorBack || !self.window) return;
    UIButton *back = [self plateCloseButtonForPanel:self.activePanel action:@selector(cancelPendingPanel)];
    back.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.errorBack = back;
    [UIView performWithoutAnimation:^{
        back.frame = CloseButtonFrame(self.activePanel, self.window.bounds, self.window.safeAreaInsets,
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
    [config.userContentController addScriptMessageHandlerWithReply:self
        contentWorld:WKContentWorld.pageWorld name:@"history"];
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
    self.hostScriptReady = NO;
    self.hasLoadError = NO;
    self.navigationGeneration++;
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

- (void)discardWebView {
    self.hostLoaded = NO;
    self.hostScriptReady = NO;
    self.hasLoadError = NO;
    self.panelRetryCount = 0;
    self.navigationGeneration++;
    self.catalogReady = NO;
    self.catalogOpening = NO;
    self.tenWinReady = NO;
    self.tenWinOpening = NO;
    self.historyGeneration++;
    self.historyOpening = NO;
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"history"
        contentWorld:WKContentWorld.pageWorld];
    self.tenWinRun = nil;
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"catalog"];
    [self.webView stopLoading];
    [self.webView endEditing:YES];
    self.webView.navigationDelegate = nil;
    [self.webView removeFromSuperview];
    self.webView = nil;
}

- (void)resetWebView {
    self.activePanel = BPPHostPanelNone;
    [self discardWebView];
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
    if (self.replayCovered && window) {
        self.loadingCover.frame = window.bounds;
        [window addSubview:self.loadingCover];
    }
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
    if (!self.hostLoaded || !self.hostScriptReady || !self.webView) return;
    [self.webView evaluateJavaScript:@"globalThis.ensureEncounters?.()" completionHandler:nil];
}

- (void)ensureHostForRun {
    self.pendingRunEncounters = YES;
    if (!self.webView) {
        [self ensureWebView];
    } else if (self.hostLoaded && self.hostScriptReady) {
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

- (void)handleWebViewFailureForPanel:(BPPHostPanel)panel
                               stage:(NSString *)stage
                               error:(NSError *)error
                      fallbackStatus:(NSString *)fallbackStatus {
    NSString *panelName = panel == BPPHostPanelTenWin ? @"tenWin"
        : panel == BPPHostPanelHistory ? @"history" : panel == BPPHostPanelCatalog ? @"catalog" : @"host";
    [self recordLoadError:stage panel:panelName error:error];
    if (panel == BPPHostPanelNone) {
        [self resetWebView];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
        return;
    }
    NSUInteger currentRetry = self.panelRetryCount;
    NSDictionary *runSnapshot = self.tenWinRun;
    if (currentRetry < 1) {
        if (panel == BPPHostPanelHistory) {
            [self reloadHistoryWithRetryCount:currentRetry + 1];
            return;
        }
        [self resetWebView];
        [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
        if (panel == BPPHostPanelCatalog) {
            [self openCatalogWithRetryCount:currentRetry + 1];
        } else if (panel == BPPHostPanelTenWin) {
            [self openTenWinWithRun:runSnapshot ?: @{} retryCount:currentRetry + 1];
        }
        return;
    }
    self.hasLoadError = YES;
    BOOL isTenWin = (panel == BPPHostPanelTenWin);
    NSString *message = fallbackStatus;
    if (!message.length) {
        NSString *domain = error.domain ?: @"Unknown";
        message = [NSString stringWithFormat:@"%@页面未能打开 (%@ %ld)",
            [self pageTitleForTenWin:isTenWin], domain, (long)error.code];
        id rawJs = error.userInfo[@"WKJavaScriptExceptionMessage"];
        NSString *jsMessage = [rawJs isKindOfClass:NSString.class] ? rawJs : nil;
        if (jsMessage.length) {
            NSString *shortJs = jsMessage.length > 80 ? [[jsMessage substringToIndex:80] stringByAppendingString:@"…"] : jsMessage;
            message = [message stringByAppendingFormat:@": %@", shortJs];
        }
    }
    [self showLoadStatus:message];
    if (!self.loadingCover) [self showErrorBack];
}

- (void)markHostScriptReadyForWebView:(WKWebView *)webView {
    if (webView != self.webView) return;
    self.hostLoaded = YES;
    self.hostScriptReady = YES;
    if (self.pendingRunEncounters) [self invokeEnsureEncounters];
    if (self.activePanel == BPPHostPanelCatalog) [self invokeOpenCatalog];
    else if (self.activePanel == BPPHostPanelTenWin) [self invokeOpenTenWin];
    else if (self.activePanel == BPPHostPanelHistory) [self invokeOpenHistory];
}

- (void)openHistoryAfterReplay:(NSDictionary *)focus {
    self.replayFocus=focus;
    [self openHistory];
}

- (void)openHistory {
    BPPHistorySyncAccount();
    if (!self.window || self.isAnyPanelVisible) return;
    self.activePanel = BPPHostPanelHistory;
    [self presentHistoryWithRetryCount:0];
}

- (void)reloadHistoryWithRetryCount:(NSUInteger)retryCount {
    // Keep the same button and active-panel ownership during a retry or process restart.
    [self discardWebView];
    [NSNotificationCenter.defaultCenter postNotificationName:BPPWebHostDidResetNotification object:self];
    if (self.activePanel == BPPHostPanelHistory) [self presentHistoryWithRetryCount:retryCount];
}

- (void)presentHistoryWithRetryCount:(NSUInteger)retryCount {
    self.historyGeneration++;
    self.panelRetryCount = retryCount;
    self.hasLoadError = NO;
    [self showLoadingCover:@"正在打开历史对局…"];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
    [self ensureWebView];
    if (self.hostLoaded && self.hostScriptReady) [self invokeOpenHistory];
}

- (void)invokeOpenHistory {
    if (self.historyOpening || !self.webView || self.activePanel != BPPHostPanelHistory) return;
    self.historyOpening = YES;
    NSUInteger generation = self.historyGeneration;
    // WebKit must be able to draw behind the opaque cover while awaiting animation frames.
    [self revealPanelWebView];
    [self.webView callAsyncJavaScript:@"await globalThis.openHistory({ nativeClose: true, replayFocus });"
        arguments:@{@"replayFocus":self.replayFocus ?: NSNull.null} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            if (self.historyGeneration != generation) return;
            if (error) {
                [self handleWebViewFailureForPanel:BPPHostPanelHistory stage:@"openHistory"
                                             error:error fallbackStatus:nil];
                return;
            }
            self.replayFocus = nil;
            self.panelRetryCount = 0;
            [UIView performWithoutAnimation:^{
                if (!self.replayCovered) self.loadingCover.contentVisible = YES;
            }];
        }];
}

- (void)shareDiagnostics:(NSDictionary *)result cache:(NSString *)cache generation:(NSUInteger)generation
                   reply:(void (^)(id, NSString *))reply {
    UIWindow *window = self.webView.window;
    UIViewController *host = DiagnosticPresenter(window, window.rootViewController);
    if (![result[@"ok"] boolValue] || !host || generation != self.historyGeneration ||
        self.activePanel != BPPHostPanelHistory || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        self.sharingDiagnostics = NO;
        reply([result[@"ok"] boolValue] ? @{@"ok":@NO, @"error":@"暂时无法打开分享面板，请稍后重试"} : result, nil);
        return;
    }
    NSString *path = [BPPDiagnosticDirectory(cache) stringByAppendingPathComponent:result[@"filename"]];
    UIActivityViewController *sheet = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    popover.sourceView = host.view;
    popover.sourceRect = CGRectMake(CGRectGetMidX(host.view.bounds), CGRectGetMidY(host.view.bounds), 1, 1);
    popover.permittedArrowDirections = 0;
    // Do not prune the shared file until a subsequent export after dismissal.
    sheet.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ self.sharingDiagnostics = NO; });
    };
    BPPDisplayCancelTouch();
    [host presentViewController:sheet animated:YES completion:nil];
    if (!sheet.presentingViewController) {
        self.sharingDiagnostics = NO;
        reply(@{@"ok":@NO, @"error":@"无法打开系统分享，请稍后重试"}, nil);
        return;
    }
    reply(result, nil);
}

- (void)exportDiagnostics:(void (^)(id, NSString *))reply {
    if (self.sharingDiagnostics) {
        reply(@{@"ok":@NO, @"error":@"正在打包或分享，请稍候"}, nil);
        return;
    }
    self.sharingDiagnostics = YES;
    NSUInteger generation = self.historyGeneration;
    BPPHistoryRequest(@{@"action":@"services"}, ^BOOL {
        return generation == self.historyGeneration && self.activePanel == BPPHostPanelHistory;
    }, ^(id state, NSString *error) {
        NSDictionary *queue = state[@"queue"];
        dispatch_async(BPPHistoryQueue(), ^{
            NSNumber *runs = DiagnosticRunCount();
            BPPDiagnosticSnapshotAsync(YES, ^(NSString *cache, NSDictionary *snapshot) {
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    NSDictionary *result = BPPDiagnosticExport(cache, snapshot, DiagnosticFields(queue, runs));
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self shareDiagnostics:result cache:cache generation:generation reply:reply];
                    });
                });
            });
        });
    });
}

- (void)replyWithDiagnostics:(NSDictionary *)services reply:(void (^)(id, NSString *))reply {
    NSUInteger generation = self.historyGeneration;
    BPPDiagnosticSnapshotAsync(NO, ^(NSString *cache, NSDictionary *status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.historyGeneration || self.activePanel != BPPHostPanelHistory) {
                reply(nil, @"历史面板已关闭");
            } else if (services) {
                NSMutableDictionary *response = [services mutableCopy];
                response[@"diagnostics"] = status;
                reply(response, nil);
            } else reply(status, status ? nil : @"无法读取诊断日志");
        });
    });
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    if (message.webView != self.webView || !message.frameInfo.isMainFrame ||
        self.activePanel != BPPHostPanelHistory || ![message.body isKindOfClass:NSDictionary.class]) {
        reply(nil, @"历史面板已关闭");
        return;
    }
    NSUInteger generation = self.historyGeneration;
    NSString *action = message.body[@"action"];
    if ([action isEqual:@"closeLayout"]) {
        id layout = message.body[@"layout"];
        if ([layout isKindOfClass:NSString.class] && [@[@"skills",@"more",@"detail",@"item",@""] containsObject:layout]) {
            self.loadingCover.historyLayout = layout;
            [self.loadingCover setNeedsLayout];
        }
        reply(@YES,nil);
        return;
    }
    if ([action isEqual:@"setDebugLog"]) {
        id enabled = message.body[@"enabled"];
        if (![@[@YES, @NO] containsObject:enabled]) {
            reply(nil, @"诊断日志设置无效");
            return;
        }
        BPPDebugLogSetEnabled([enabled boolValue]);
        [self replyWithDiagnostics:nil reply:reply];
        return;
    }
    if ([action isEqual:@"exportDiagnostics"]) {
        [self exportDiagnostics:reply];
        return;
    }
    if ([action isEqual:@"probeStart"]) {
        UIViewController *host = self.webView.window.rootViewController;
        if (!host || host.presentedViewController) {
            reply(nil, @"暂时无法开启取证");
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"开启本机只读取证？"
            message:@"最多 6 小时，重启后继续。以随机密钥对候选局标识、账号和英雄生成临时代号，仅记录时间、事件与代号。会覆盖旧取证日志，不上传。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel
            handler:^(__unused UIAlertAction *button) { reply(@{@"active":@NO},nil); }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"开启" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *button) {
                if (generation != self.historyGeneration || self.activePanel != BPPHostPanelHistory) {
                    reply(nil, @"历史面板已关闭");
                    return;
                }
                BPPHistoryProbeRequest(@"probeStart", reply);
            }]];
        [host presentViewController:alert animated:YES completion:nil];
        return;
    }
    if ([@[@"probeStatus",@"probeStop",@"probeClear"] containsObject:action]) {
        BPPHistoryProbeRequest(action, reply);
        return;
    }
    BOOL bazaarDb = [action isEqual:@"bazaarDbSite"];
    if (bazaarDb || [action isEqual:@"accountSite"]) {
        UIViewController *host = self.webView.window.rootViewController;
        if (!host || host.presentedViewController) {
            reply(nil, bazaarDb ? @"请在浏览器打开 bazaardb.gg" : @"请在浏览器打开 bazaarplusplus.com/account");
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:(bazaarDb ? @"前往 bazaardb.gg？" : @"前往 BPP 官网？")
            message:(bazaarDb ? @"在系统浏览器打开 bazaardb.gg 获取绑定码或查看战绩。插件不会读取网页会话。"
                              : @"在系统浏览器登录、查看绑定状态或解绑。插件不会读取网页会话。")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"打开" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                if (generation != self.historyGeneration || self.activePanel != BPPHostPanelHistory) return;
                NSURL *url = [NSURL URLWithString:(bazaarDb ? @"https://bazaardb.gg" : @"https://bazaarplusplus.com/account")];
                [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            }]];
        [host presentViewController:alert animated:YES completion:nil];
        reply(@YES, nil);
        return;
    }
    BOOL tooltip = [action isEqual:@"tooltip"];
    if ([action isEqual:@"cancelTooltip"]) {
        self.historyTooltipGeneration++;
        reply(@YES, nil);
        return;
    }
    if (tooltip) self.historyTooltipGeneration++;
    NSUInteger selection = self.historyTooltipGeneration;
    BOOL (^sourceOpen)(void) = ^BOOL {
        return generation == self.historyGeneration && self.activePanel == BPPHostPanelHistory;
    };
    BPPHistoryRequest(message.body, sourceOpen, ^(id result, NSString *error) {
        if (!sourceOpen()) {
            reply(nil, @"历史面板已关闭");
        } else if ([action isEqual:@"services"] && result) {
            [self replyWithDiagnostics:result reply:reply];
        } else if (tooltip) {
            NSString *text = selection == self.historyTooltipGeneration && result ? ReadHistoryTooltip(result) : nil;
            reply(text ?: @"", error);
        } else reply(result, error);
    });
}

- (void)invokeOpenCatalog {
    if (!self.hostLoaded || !self.hostScriptReady || !self.webView ||
        self.activePanel != BPPHostPanelCatalog || self.catalogOpening) return;
    WKWebView *web = self.webView;
    NSString *hero = [NSUserDefaults.standardUserDefaults stringForKey:HeroPreference] ?: @"";
    self.catalogOpening = YES;
    [web callAsyncJavaScript:@"await globalThis.openCatalog(hero);"
        arguments:@{@"hero": hero} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            self.catalogOpening = NO;
            if (self.webView != web || self.activePanel != BPPHostPanelCatalog) return;
            if (error) {
                [self handleWebViewFailureForPanel:BPPHostPanelCatalog
                                             stage:@"callAsyncJavaScript"
                                             error:error
                                    fallbackStatus:nil];
                return;
            }
            [self revealPanelWebView];
        }];
}

- (void)invokeOpenTenWin {
    if (!self.hostLoaded || !self.hostScriptReady || !self.webView ||
        self.activePanel != BPPHostPanelTenWin || self.tenWinOpening) return;
    WKWebView *web = self.webView;
    NSDictionary *run = self.tenWinRun ?: @{};
    self.tenWinOpening = YES;
    [web callAsyncJavaScript:@"await globalThis.openTenWin(run);"
        arguments:@{@"run": run} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            self.tenWinOpening = NO;
            if (self.webView != web || self.activePanel != BPPHostPanelTenWin) return;
            if (error) {
                [self handleWebViewFailureForPanel:BPPHostPanelTenWin
                                             stage:@"callAsyncJavaScript"
                                             error:error
                                    fallbackStatus:nil];
                return;
            }
            [self revealPanelWebView];
        }];
}

- (void)openCatalogWithRetryCount:(NSUInteger)retryCount {
    if (!self.window || self.catalogOpening || self.tenWinOpening || self.isAnyPanelVisible) return;
    if (retryCount == 0) {
        self.openedAt = NSProcessInfo.processInfo.systemUptime;
        self.documentMs = nil;
        self.openCount++;
    }
    self.panelRetryCount = retryCount;
    self.hasLoadError = NO;
    self.activePanel = BPPHostPanelCatalog;
    if (!self.catalogReady) [self showLoadingCover:@"正在打开图鉴页面…"];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
    [self ensureWebView];
    if (self.hostLoaded && self.hostScriptReady) [self invokeOpenCatalog];
}

- (void)openCatalog {
    [self openCatalogWithRetryCount:0];
}

- (void)openTenWinWithRun:(NSDictionary *)run retryCount:(NSUInteger)retryCount {
    if (!self.window || self.catalogOpening || self.tenWinOpening || self.isAnyPanelVisible) return;
    self.tenWinRun = run ?: @{};
    self.panelRetryCount = retryCount;
    self.hasLoadError = NO;
    self.activePanel = BPPHostPanelTenWin;
    if (!self.tenWinReady) [self showLoadingCover:@"正在打开十胜推荐…"];
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
    [self ensureWebView];
    if (self.hostLoaded && self.hostScriptReady) [self invokeOpenTenWin];
}

- (void)openTenWinWithRun:(NSDictionary *)run {
    [self openTenWinWithRun:run retryCount:0];
}

- (void)closeActivePanel {
    if (self.replayCovered) return;
    self.historyGeneration++;
    self.historyOpening = NO;
    self.activePanel = BPPHostPanelNone;
    self.catalogOpening = NO;
    self.tenWinOpening = NO;
    self.panelRetryCount = 0;
    self.hasLoadError = NO;
    [self clearCovers];
    [self.webView endEditing:YES];
    [UIView performWithoutAnimation:^{
        self.webView.hidden = YES;
    }];
    if (self.hostLoaded && self.hostScriptReady) {
        [self.webView evaluateJavaScript:@"globalThis.hidePanels?.()" completionHandler:nil];
    }
    if (self.onPanelVisibilityChanged) self.onPanelVisibilityChanged();
}

- (void)beginReplayCover {
    self.replayCovered = YES;
    self.replayLayout = self.loadingCover.historyLayout;
    [self showLoadingCover:@"正在进入回放…"];
    self.loadingCover.closeButton.hidden = YES;
    [self.window bringSubviewToFront:self.loadingCover];
}

- (void)endReplayCover {
    if (!self.replayCovered) return;
    self.replayCovered = NO;
    self.loadingCover.historyLayout = self.replayLayout;
    self.replayLayout = nil;
    self.loadingCover.closeButton.hidden = NO;
    self.loadingCover.contentVisible = YES;
    [self.loadingCover setNeedsLayout];
}

- (void)cancelPendingPanel {
    if (self.replayCovered) return;
    if (self.activePanel == BPPHostPanelHistory && self.loadingCover.contentVisible &&
        !self.hasLoadError && self.webView) {
        // Ask the current document synchronously within JS, including during a preview fetch.
        // A late reply or timeout must never dismiss a reopened or rebuilt history panel.
        NSUInteger generation = self.historyGeneration;
        __block BOOL finished = NO;
        void (^finish)(BOOL, BOOL) = ^(BOOL consumed, BOOL failed) {
            if (finished || self.replayCovered || self.historyGeneration != generation || self.activePanel != BPPHostPanelHistory) return;
            finished = YES;
            if (consumed) return;
            [self closeActivePanel];
            if (failed) [self resetWebView];
        };
        [self.webView evaluateJavaScript:@"globalThis.dismissHistoryCard()" completionHandler:^(id result, NSError *error) {
            BOOL valid = !error && [result isKindOfClass:NSNumber.class];
            finish(valid && [result boolValue], !valid);
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            finish(NO, YES);
        });
        return;
    }
    BOOL hadLoadFailure = self.hasLoadError || (!self.hostLoaded && !self.inRun);
    [self closeActivePanel];
    if (hadLoadFailure) [self resetWebView];
}

- (void)closeAll {
    if (self.replayCovered) return;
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
    if (!BPPDebugLogIsEnabled()) return;
    NSArray *selected = [query[@"selected"] isKindOfClass:NSArray.class] ? query[@"selected"] : nil;
    NSArray *matches = [query[@"matches"] isKindOfClass:NSArray.class] ? query[@"matches"] : nil;
    BPPDebugLog(@"ten-win", [NSString stringWithFormat:@"selected=%lu matches=%lu",
        (unsigned long)selected.count, (unsigned long)matches.count]);
}

- (void)saveTiming {
    if (!BPPDebugLogIsEnabled() || !self.openedAt) return;
    BPPDebugLog(@"webhost", [NSString stringWithFormat:@"open=%lu documentMs=%.0f firstFrameMs=%.0f",
        (unsigned long)self.openCount, self.documentMs.doubleValue,
        (NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000]);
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
    if (self.hostScriptReady) {
        [self markHostScriptReadyForWebView:webView];
        return;
    }
    WKWebView *expectedWeb = webView;
    uint64_t expectedGen = self.navigationGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.webView != expectedWeb || self.navigationGeneration != expectedGen || self.hostScriptReady) return;
        [expectedWeb evaluateJavaScript:@"typeof globalThis.openCatalog === 'function' && typeof globalThis.openTenWin === 'function'"
            completionHandler:^(id readyValue, NSError *evalError) {
                if (self.webView != expectedWeb || self.navigationGeneration != expectedGen || self.hostScriptReady) return;
                if (!evalError && [readyValue respondsToSelector:@selector(boolValue)] && [readyValue boolValue]) {
                    [self markHostScriptReadyForWebView:expectedWeb];
                    return;
                }
                NSError *timeoutError = evalError ?: [NSError errorWithDomain:@"BPPCoreWebHost" code:1001
                    userInfo:@{NSLocalizedDescriptionKey: @"Host module did not initialize in time"}];
                [self handleWebViewFailureForPanel:self.activePanel
                                             stage:@"host-module-timeout"
                                             error:timeoutError
                                    fallbackStatus:nil];
            }];
    });
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView != self.webView || error.code == NSURLErrorCancelled) return;
    self.hostLoaded = NO;
    self.hostScriptReady = NO;
    [self handleWebViewFailureForPanel:self.activePanel
                                 stage:@"didFailProvisionalNavigation"
                                 error:error
                        fallbackStatus:nil];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView != self.webView || error.code == NSURLErrorCancelled) return;
    self.hostLoaded = NO;
    self.hostScriptReady = NO;
    [self handleWebViewFailureForPanel:self.activePanel
                                 stage:@"didFailNavigation"
                                 error:error
                        fallbackStatus:nil];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigation
decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigation.response;
    if (navigation.isForMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response).statusCode != 200) {
        if (webView == self.webView && self.activePanel != BPPHostPanelNone) {
            BOOL isTenWin = (self.activePanel == BPPHostPanelTenWin);
            [self showLoadStatus:[[self pageTitleForTenWin:isTenWin] stringByAppendingString:@"页面资源无法读取"]];
            if (!self.loadingCover) [self showErrorBack];
        }
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView != self.webView) return;
    BPPHostPanel active = self.activePanel;
    if (active == BPPHostPanelHistory) {
        [self reloadHistoryWithRetryCount:0];
        return;
    }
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
        if (BPPDebugLogIsEnabled()) self.documentMs = @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000);
    } else if ([action isEqual:@"hostReady"]) {
        [self markHostScriptReadyForWebView:message.webView];
    } else if ([action isEqual:@"timing"] && [payload[@"timing"] isKindOfClass:NSDictionary.class]) {
        [self saveTiming];
    } else if ([action isEqual:@"ready"]) {
        NSString *panel = payload[@"panel"];
        BOOL isTenWin = [panel isEqual:@"tenWin"] || (!panel && self.activePanel == BPPHostPanelTenWin);
        if (isTenWin) self.tenWinReady = YES;
        else self.catalogReady = YES;
        if ((isTenWin && self.activePanel == BPPHostPanelTenWin) ||
            (!isTenWin && self.activePanel == BPPHostPanelCatalog)) {
            self.panelRetryCount = 0;
            self.hasLoadError = NO;
            [UIView performWithoutAnimation:^{
                [self clearCovers];
            }];
            [self revealPanelWebView];
        }
    } else if ([action isEqual:@"snapshot"]) {
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"webhost", @"snapshot=1");
    } else if ([action isEqual:@"cacheTenWin"] && [payload[@"corpus"] isKindOfClass:NSString.class]) {
        [self.server saveTenWinCorpus:payload[@"corpus"]];
    } else if ([action isEqual:@"tenWinQuery"] && [payload[@"query"] isKindOfClass:NSDictionary.class]) {
        [self recordTenWin:payload[@"query"]];
    } else if ([action isEqual:@"close"]) {
        if ((self.activePanel == BPPHostPanelHistory) != [payload[@"panel"] isEqual:@"history"]) return;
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
