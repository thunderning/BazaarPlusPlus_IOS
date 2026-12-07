#import "CatalogServer.h"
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
@property(nonatomic) UIButton *loadingBack;
@property(nonatomic) UILabel *loadingStatus;
@property(nonatomic) WKWebView *web;
@property(nonatomic) CatalogServer *server;
@property(nonatomic) NSTimeInterval openedAt;
@property(nonatomic) NSNumber *documentMs;
@property(nonatomic) NSUInteger openCount;
@property(nonatomic) BOOL itemTooltipVisible;
@property(nonatomic) NSURL *page;
@property(nonatomic) NSDictionary *tenWinRun;
@property(nonatomic) NSMutableArray<NSDictionary *> *tenWinQueries;
@end

@implementation CatalogOverlay
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    if (recognizer == self.touchObserver) ItemTooltipTouchBegan();
    return NO;
}

- (void)showLoadStatus:(NSString *)message {
    self.loadingStatus.text = message;
    os_log_error(OS_LOG_DEFAULT, "BPP catalog load: %{public}@", message);
}

- (NSString *)pageTitle {
    return self.tenWinRun ? @"十胜推荐" : @"图鉴";
}

- (void)install {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyWindowChanged:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(activated:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(memoryWarning:) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    [center addObserver:self selector:@selector(itemTooltipVisibilityChanged:) name:BPPItemTooltipVisibilityChanged object:nil];
}

- (void)itemTooltipVisibilityChanged:(NSNotification *)notification {
    self.itemTooltipVisible = [notification.object boolValue];
    [self updateShortcuts];
}

- (void)updateShortcuts {
    BOOL hidden = self.itemTooltipVisible || (self.web && !self.web.hidden);
    self.entry.hidden = hidden;
    self.tenWinEntry.hidden = hidden;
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
        if (!self.entry.hidden) {
            [window bringSubviewToFront:self.entry];
            [window bringSubviewToFront:self.tenWinEntry];
        }
        return;
    }
    [self close];
    [self.entry removeFromSuperview];
    [self.tenWinEntry removeFromSuperview];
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
    [window addSubview:self.entry];
    [window addSubview:self.tenWinEntry];
    [self updateShortcuts];
    UILayoutGuide *safe = window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.entry.centerXAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-38],
        [self.entry.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48],
        [self.entry.widthAnchor constraintEqualToConstant:CatalogShortcutTarget],
        [self.entry.heightAnchor constraintEqualToAnchor:self.entry.widthAnchor],
        [self.tenWinEntry.trailingAnchor constraintEqualToAnchor:self.entry.leadingAnchor constant:-4],
        [self.tenWinEntry.topAnchor constraintEqualToAnchor:self.entry.topAnchor],
        [self.tenWinEntry.widthAnchor constraintEqualToConstant:CatalogShortcutTarget],
        [self.tenWinEntry.heightAnchor constraintEqualToAnchor:self.tenWinEntry.widthAnchor],
    ]];
}

- (void)open {
    [self openPage:NO];
}

- (void)openTenWin {
    [self openPage:YES];
}

- (void)openPage:(BOOL)tenWin {
    if (!self.window || (self.web && !self.web.hidden)) return;
    if (tenWin) {
        [self close];
        self.tenWinRun = ReadTenWinRun();
        self.tenWinQueries = [NSMutableArray array];
    }
    self.openedAt = NSProcessInfo.processInfo.systemUptime;
    self.documentMs = nil;
    self.openCount++;
    if (self.web) {
        WKWebView *web = self.web;
        web.hidden = NO;
        [self updateShortcuts];
        [web evaluateJavaScript:@"globalThis.reopenCatalog()" completionHandler:^(id value, NSError *error) {
            if (error && self.web == web && !web.hidden) {
                [self close];
                [self open];
            }
        }];
        return;
    }
    NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
    if (!self.server) self.server = [[CatalogServer alloc] initWithDirectory:directory];
    self.page = tenWin ? [NSURL URLWithString:@"ten-win.html" relativeToURL:self.server.pageURL].absoluteURL
        : self.server.pageURL;
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    [config.userContentController addScriptMessageHandler:self name:@"catalog"];
    id initial = tenWin ? self.tenWinRun : [NSUserDefaults.standardUserDefaults stringForKey:HeroPreference] ?: @"";
    NSData *json = [NSJSONSerialization dataWithJSONObject:initial options:NSJSONWritingFragmentsAllowed error:nil];
    NSString *literal = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:@"globalThis.%@ = %@; "
        "webkit.messageHandlers.catalog.postMessage({ action: 'document' });",
        tenWin ? @"tenWinRun" : @"catalogHero", literal ?: @"null"];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    self.web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.web.navigationDelegate = self;
    self.web.translatesAutoresizingMaskIntoConstraints = NO;
    self.web.opaque = NO;
    self.web.backgroundColor = [UIColor colorWithRed:.07 green:.05 blue:.03 alpha:1];
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.web.scrollView.bounces = NO;
    [self updateShortcuts];
    [self.window addSubview:self.web];
    if (!tenWin) [self showLoadingBack];
    self.loadingStatus = [UILabel new];
    self.loadingStatus.textColor = UIColor.whiteColor;
    self.loadingStatus.backgroundColor = self.web.backgroundColor;
    self.loadingStatus.numberOfLines = 0;
    self.loadingStatus.translatesAutoresizingMaskIntoConstraints = NO;
    self.loadingStatus.text = tenWin ? @"正在打开十胜推荐…" : @"正在打开图鉴页面…";
    [self.window addSubview:self.loadingStatus];
    UILayoutGuide *safe = self.window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.web.topAnchor constraintEqualToAnchor:self.window.topAnchor],
        [self.web.bottomAnchor constraintEqualToAnchor:self.window.bottomAnchor],
        [self.web.leadingAnchor constraintEqualToAnchor:self.window.leadingAnchor],
        [self.web.trailingAnchor constraintEqualToAnchor:self.window.trailingAnchor],
        [self.loadingStatus.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [self.loadingStatus.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [self.loadingStatus.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:.8],
    ]];
    [self.web loadRequest:[NSURLRequest requestWithURL:self.page]];
}

- (void)showLoadingBack {
    if (self.loadingBack) return;
    self.loadingBack = [self button:self.tenWinRun ? @"×" : @"返回" action:@selector(close)];
    self.loadingBack.accessibilityLabel = self.tenWinRun ? @"关闭" : @"返回";
    [self.window addSubview:self.loadingBack];
    UILayoutGuide *safe = self.window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.loadingBack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [self.loadingBack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.loadingBack.widthAnchor constraintEqualToConstant:62],
        [self.loadingBack.heightAnchor constraintEqualToConstant:44],
    ]];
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

- (void)close {
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"catalog"];
    [self.web stopLoading];
    [self.web endEditing:YES];
    self.web.navigationDelegate = nil;
    [self.web removeFromSuperview];
    self.web = nil;
    [self.loadingBack removeFromSuperview];
    self.loadingBack = nil;
    [self.loadingStatus removeFromSuperview];
    self.loadingStatus = nil;
    self.page = nil;
    self.tenWinRun = nil;
    self.tenWinQueries = nil;
    [self updateShortcuts];
}

- (void)memoryWarning:(NSNotification *)notification {
    if (self.web.hidden) [self close];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL local = [action.request.URL isEqual:self.page] && action.targetFrame.isMainFrame;
    if (!local && webView == self.web && self.loadingStatus)
        [self showLoadStatus:[self.pageTitle stringByAppendingString:@"导航被取消"]];
    decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView == self.web && error.code != NSURLErrorCancelled) {
        [self showLoadStatus:[NSString stringWithFormat:@"%@页面未能打开 (%@ %ld)", self.pageTitle, error.domain, (long)error.code]];
        [self showLoadingBack];
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigation
decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigation.response;
    if (navigation.isForMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response).statusCode != 200) {
        if (webView == self.web) {
            [self showLoadStatus:[self.pageTitle stringByAppendingString:@"页面资源无法读取"]];
            [self showLoadingBack];
        }
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (webView != self.web) return;
    [self.loadingStatus removeFromSuperview];
    self.loadingStatus = nil;
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView == self.web) [self close];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || message.webView != self.web ||
        ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *payload = message.body;
    if (self.tenWinRun) {
        if ([payload[@"action"] isEqual:@"close"]) {
            [self close];
        } else if ([payload[@"action"] isEqual:@"cacheTenWin"] &&
                   [payload[@"corpus"] isKindOfClass:NSString.class]) {
            [self.server saveTenWinCorpus:payload[@"corpus"]];
        } else if ([payload[@"action"] isEqual:@"tenWinQuery"] &&
                   [payload[@"query"] isKindOfClass:NSDictionary.class]) {
            [self recordTenWin:payload[@"query"]];
        }
        return;
    }
    if ([payload[@"action"] isEqual:@"document"]) {
        self.documentMs = @((NSProcessInfo.processInfo.systemUptime - self.openedAt) * 1000);
    } else if ([payload[@"action"] isEqual:@"timing"] && [payload[@"timing"] isKindOfClass:NSDictionary.class]) {
        [self saveTiming:payload[@"timing"]];
    } else if ([payload[@"action"] isEqual:@"ready"]) {
        [self.loadingBack removeFromSuperview];
        self.loadingBack = nil;
        os_log_info(OS_LOG_DEFAULT, "BPP catalog shared Core active, build %{public}@", @BPP_BUILD_MARKER);
    } else if ([payload[@"action"] isEqual:@"snapshot"]) {
        id revision = payload[@"revision"];
        if ([revision isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:revision])
            os_log_info(OS_LOG_DEFAULT, "BPP catalog using game cache, revision %{public}@", revision);
    } else if ([payload[@"action"] isEqual:@"close"]) {
        id hero = payload[@"hero"];
        if ([hero isKindOfClass:NSString.class] && [hero length] > 0 && [hero length] < 32)
            [NSUserDefaults.standardUserDefaults setObject:hero forKey:HeroPreference];
        if (self.loadingBack) {
            [self close];
        } else {
            [self.web endEditing:YES];
            self.web.hidden = YES;
            [self updateShortcuts];
        }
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
