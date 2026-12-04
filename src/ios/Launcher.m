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

@interface CatalogOverlay : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) UIButton *entry;
@property(nonatomic) UIButton *loadingBack;
@property(nonatomic) UILabel *loadingStatus;
@property(nonatomic) WKWebView *web;
@property(nonatomic) CatalogServer *server;
@property(nonatomic) NSTimeInterval openedAt;
@property(nonatomic) NSNumber *documentMs;
@property(nonatomic) NSUInteger openCount;
@property(nonatomic) BOOL events;
@property(nonatomic) BOOL eventOpening;
@property(nonatomic) NSDictionary *eventScene;
@property(nonatomic) NSMutableArray<NSDictionary *> *eventLog;
@end

@implementation CatalogOverlay
- (void)showLoadStatus:(NSString *)message {
    self.loadingStatus.text = message;
    os_log_error(OS_LOG_DEFAULT, "BPP catalog load: %{public}@", message);
}

- (void)install {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyWindowChanged:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(activated:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(memoryWarning:) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    if (self.events) {
        self.eventLog = [NSMutableArray array];
        [NSTimer scheduledTimerWithTimeInterval:.45 target:self selector:@selector(updateEvents)
                                      userInfo:nil repeats:YES];
    }
}

- (NSURL *)pageURL {
    return self.events ? [NSURL URLWithString:@"events.html" relativeToURL:self.server.pageURL].absoluteURL
        : self.server.pageURL;
}

- (void)logEvent:(NSString *)action {
    if (self.eventLog.count >= 100) [self.eventLog removeObjectAtIndex:0];
    [self.eventLog addObject:@{@"action": action, @"scene": self.eventScene ?: @{},
        @"unixTime": @(NSDate.date.timeIntervalSince1970)}];
    NSDictionary *record = @{@"build": @BPP_BUILD_MARKER, @"samples": self.eventLog};
    NSURL *cache = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *json = [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingPrettyPrinted error:nil];
    [json writeToURL:[cache URLByAppendingPathComponent:@"BPPEncounterScenes.json"] atomically:YES];
}

- (NSString *)eventSceneLiteral {
    NSData *json = [NSJSONSerialization dataWithJSONObject:self.eventScene ?: @{} options:0 error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] ?: @"{}";
}

- (void)publishEventScene {
    NSString *script = [NSString stringWithFormat:
        @"globalThis.encounterScene = %@; globalThis.renderEncounterScene?.();", [self eventSceneLiteral]];
    [self.web evaluateJavaScript:script completionHandler:nil];
}

- (void)updateEvents {
    if (!self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    NSString *role = GameEncounterRole();
    NSDictionary *scene = GameEncounterSnapshot(role);
    if (![self.eventScene isEqual:scene]) {
        self.eventScene = scene;
        [self logEvent:@"scene"];
        if (self.web && !self.web.hidden) {
            if (!role && self.loadingBack) [self close];
            else {
                [self publishEventScene];
                if (!role) self.web.hidden = YES;
            }
        }
    }
    self.entry.hidden = !role || self.eventOpening || (self.web && !self.web.hidden);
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

- (void)attach:(UIWindow *)window {
    if (self.window == window && self.entry.superview == window) {
        if (!self.entry.hidden) [window bringSubviewToFront:self.entry];
        return;
    }
    [self close];
    [self.entry removeFromSuperview];
    self.window = window;
    NSString *artPath = [NSBundle.mainBundle pathForResource:@"catalog-shortcut" ofType:@"png" inDirectory:@"BPPCatalog"];
    UIImage *art = artPath && !self.events ? [UIImage imageWithContentsOfFile:artPath] : nil;
    NSString *title = self.events ? @"事件" : @"图鉴";
    self.entry = [self button:art ? @"" : title action:@selector(open)];
    self.entry.accessibilityLabel = self.events ? @"事件详情" : title;
    self.entry.hidden = self.events;
    self.entry.layer.cornerRadius = 22;
    if (art) {
        self.entry.backgroundColor = UIColor.clearColor;
        self.entry.layer.borderWidth = 0;
        UIImageView *visual = [[UIImageView alloc] initWithImage:art];
        visual.translatesAutoresizingMaskIntoConstraints = NO;
        [self.entry addSubview:visual];
        [NSLayoutConstraint activateConstraints:@[
            [visual.centerXAnchor constraintEqualToAnchor:self.entry.centerXAnchor],
            [visual.centerYAnchor constraintEqualToAnchor:self.entry.centerYAnchor],
            [visual.widthAnchor constraintEqualToConstant:CatalogShortcutArtwork],
            [visual.heightAnchor constraintEqualToAnchor:visual.widthAnchor],
        ]];
    }
    [window addSubview:self.entry];
    UILayoutGuide *safe = window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.entry.centerXAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-38],
        [self.entry.topAnchor constraintEqualToAnchor:safe.topAnchor constant:self.events ? 94 : 48],
        [self.entry.widthAnchor constraintEqualToConstant:CatalogShortcutTarget],
        [self.entry.heightAnchor constraintEqualToAnchor:self.entry.widthAnchor],
    ]];
}

- (void)open {
    if (!self.window || self.eventOpening || (self.web && !self.web.hidden)) return;
    if (self.events) {
        [self updateEvents];
        if (self.entry.hidden) return;
        [self logEvent:@"open"];
    }
    self.openedAt = NSProcessInfo.processInfo.systemUptime;
    self.documentMs = nil;
    self.openCount++;
    if (self.web) {
        WKWebView *web = self.web;
        self.entry.hidden = YES;
        self.eventOpening = self.events;
        if (!self.events) web.hidden = NO;
        NSString *script = self.events ? [NSString stringWithFormat:@"globalThis.reopenEncounters(%@)", [self eventSceneLiteral]]
            : @"globalThis.reopenCatalog()";
        NSDictionary *scene = self.eventScene;
        [web evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
            if (self.web != web) return;
            self.eventOpening = NO;
            if (error) {
                [self close];
                [self open];
            } else if (self.events) {
                if (![self.eventScene[@"role"] isEqual:@"none"]) {
                    if (![self.eventScene isEqual:scene]) [self publishEventScene];
                    web.hidden = NO;
                }
                [self updateEvents];
            }
        }];
        return;
    }
    NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
    if (!self.server) self.server = [[CatalogServer alloc] initWithDirectory:directory];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    [config.userContentController addScriptMessageHandler:self name:@"catalog"];
    NSString *hero = [NSUserDefaults.standardUserDefaults stringForKey:HeroPreference] ?: @"";
    NSData *json = [NSJSONSerialization dataWithJSONObject:hero options:NSJSONWritingFragmentsAllowed error:nil];
    NSString *literal = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = self.events
        ? [NSString stringWithFormat:@"globalThis.encounterScene = %@;", [self eventSceneLiteral]]
        : [NSString stringWithFormat:@"globalThis.catalogHero = %@; "
            "webkit.messageHandlers.catalog.postMessage({ action: 'document' });", literal ?: @"\"\""];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    self.web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.web.navigationDelegate = self;
    self.web.translatesAutoresizingMaskIntoConstraints = NO;
    self.web.opaque = NO;
    self.web.backgroundColor = [UIColor colorWithRed:.07 green:.05 blue:.03 alpha:1];
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.web.scrollView.bounces = NO;
    self.entry.hidden = YES;
    [self.window addSubview:self.web];
    self.loadingBack = [self button:@"返回" action:@selector(close)];
    [self.window addSubview:self.loadingBack];
    self.loadingStatus = [UILabel new];
    self.loadingStatus.textColor = UIColor.whiteColor;
    self.loadingStatus.backgroundColor = self.web.backgroundColor;
    self.loadingStatus.numberOfLines = 0;
    self.loadingStatus.translatesAutoresizingMaskIntoConstraints = NO;
    self.loadingStatus.text = self.events ? @"正在打开事件详情…" : @"正在打开图鉴页面…";
    [self.window addSubview:self.loadingStatus];
    UILayoutGuide *safe = self.window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.web.topAnchor constraintEqualToAnchor:self.window.topAnchor],
        [self.web.bottomAnchor constraintEqualToAnchor:self.window.bottomAnchor],
        [self.web.leadingAnchor constraintEqualToAnchor:self.window.leadingAnchor],
        [self.web.trailingAnchor constraintEqualToAnchor:self.window.trailingAnchor],
        [self.loadingBack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [self.loadingBack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.loadingBack.widthAnchor constraintEqualToConstant:62],
        [self.loadingBack.heightAnchor constraintEqualToConstant:44],
        [self.loadingStatus.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [self.loadingStatus.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [self.loadingStatus.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:.8],
    ]];
    [self.web loadRequest:[NSURLRequest requestWithURL:self.pageURL]];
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
    self.eventOpening = NO;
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
    self.entry.hidden = self.events && [self.eventScene[@"role"] isEqual:@"none"];
}

- (void)memoryWarning:(NSNotification *)notification {
    if (self.web.hidden) [self close];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL local = [action.request.URL isEqual:self.pageURL] && action.targetFrame.isMainFrame;
    if (!local && webView == self.web && self.loadingStatus)
        [self showLoadStatus:self.events ? @"事件详情导航被取消" : @"图鉴导航被取消"];
    decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (webView == self.web && error.code != NSURLErrorCancelled)
        [self showLoadStatus:[NSString stringWithFormat:@"%@页面未能打开 (%@ %ld)",
            self.events ? @"事件详情" : @"图鉴", error.domain, (long)error.code]];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigation
decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigation.response;
    if (navigation.isForMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response).statusCode != 200) {
        if (webView == self.web) [self showLoadStatus:self.events ? @"事件详情页面资源无法读取" : @"图鉴页面资源无法读取"];
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (webView != self.web) return;
    [self.loadingStatus removeFromSuperview];
    self.loadingStatus = nil;
    if (self.events) [self publishEventScene];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView == self.web) [self close];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || message.webView != self.web ||
        ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *payload = message.body;
    if (self.events) {
        if ([payload[@"action"] isEqual:@"ready"]) {
            [self.loadingBack removeFromSuperview];
            self.loadingBack = nil;
        } else if ([payload[@"action"] isEqual:@"close"]) {
            [self logEvent:@"close"];
            self.web.hidden = YES;
            [self updateEvents];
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
            self.entry.hidden = NO;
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
        static CatalogOverlay *eventOverlay;
        eventOverlay = [CatalogOverlay new];
        eventOverlay.events = YES;
        [eventOverlay install];
        [unity setExecuteHeader:&_mh_execute_header];
        [unity runUIApplicationMainWithArgc:argc argv:argv];
    }
    return 0;
}
