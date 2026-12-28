#import "VersionCheck.h"
#import "VersionCheckMath.h"
#import <UIKit/UIKit.h>

static NSString *const storeKey = @"BPPVersionCheckStoreVersion";
static NSString *const successKey = @"BPPVersionCheckLastSuccessAt";
static NSString *const failureKey = @"BPPVersionCheckLastFailureAt";
static NSString *const notifiedKey = @"BPPVersionCheckLastNotifiedVersion";

static NSString *ValidVersion(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] > 43) return nil;
    const char *bytes = [value UTF8String];
    return BPPVersionParse(bytes, NULL) && strlen(bytes) == [value length] ? value : nil;
}

static BPPVersionAdvice Advice(NSString *store) {
    NSString *local = ValidVersion([NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
    return BPPVersionEvaluate(local.UTF8String, store.UTF8String, BPP_SUPPORTED_MAX_GAME_VERSION);
}

NSDictionary *BPPVersionCheckDiagnosticFields(void) {
    NSString *store = ValidVersion([NSUserDefaults.standardUserDefaults objectForKey:storeKey]);
    return @{@"storeVersion":store ?: @"unknown", @"supportedMaxVersion":@BPP_SUPPORTED_MAX_GAME_VERSION,
             @"versionAdvice":@(BPPVersionAdviceLabel(Advice(store)))};
}

// All mutable state is confined to the main queue. A cancelled lookup must
// neither present over gameplay nor count as a failed network attempt.
static NSURLSessionDataTask *lookup;
static NSUInteger generation;
static UIButton *banner;
static NSTimeInterval nextCheck;

static void RemoveBanner(void) {
    [banner removeFromSuperview];
    banner = nil;
}

void BPPVersionCheckDismissBanner(void) {
    if (lookup) {
        ++generation;
        [lookup cancel];
        lookup = nil;
    }
    if (banner) RemoveBanner();
    nextCheck = 0;
}

static UIWindow *ActiveWindow(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState != UIApplicationStateActive) return nil;
    for (UIScene *scene in app.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow && window.windowLevel == UIWindowLevelNormal) return window;
    }
    if ([app.delegate respondsToSelector:@selector(window)]) {
        UIWindow *window = app.delegate.window;
        if (!window.windowScene && window.isKeyWindow) return window;
    }
    return nil;
}

static NSString *Message(NSString *version, BOOL wait) {
    NSString *language = NSLocale.preferredLanguages.firstObject.lowercaseString;
    NSString *format;
    if ([language hasPrefix:@"zh-hant"] || [language hasPrefix:@"zh-tw"] ||
        [language hasPrefix:@"zh-hk"] || [language hasPrefix:@"zh-mo"])
        format = wait ? @"遊戲 %@ 尚未適配，請等外掛更新後再升級" : @"App Store 已發佈遊戲 %@，目前外掛已適配，建議更新脫殼包";
    else if ([language hasPrefix:@"zh"])
        format = wait ? @"游戏 %@ 尚未适配，请等插件更新后再升级" : @"App Store 已发布游戏 %@，当前插件已适配，建议更新脱壳包";
    else
        format = wait ? @"Wait for a plugin update before installing game %@." : @"Game %@ is out and supported; update your decrypted IPA.";
    return [NSString stringWithFormat:format, version];
}

static void Notify(NSUserDefaults *defaults) {
    NSString *store = ValidVersion([defaults objectForKey:storeKey]);
    NSString *last = ValidVersion([defaults objectForKey:notifiedKey]);
    BPPVersionAdvice advice = Advice(store);
    if (!BPPVersionShouldNotify(advice, store.UTF8String, last.UTF8String)) return;
    UIWindow *window = ActiveWindow();
    if (!window) {
        nextCheck = 0;
        return;
    }
    UIButtonConfiguration *style = UIButtonConfiguration.filledButtonConfiguration;
    style.baseBackgroundColor = [UIColor colorWithWhite:0.1 alpha:0.88];
    style.baseForegroundColor = UIColor.whiteColor;
    style.title = Message(store, advice == BPPVersionAdviceWaitPlugin);
    style.titleLineBreakMode = NSLineBreakByWordWrapping;
    style.image = [UIImage systemImageNamed:@"xmark"];
    style.imagePlacement = NSDirectionalRectEdgeTrailing;
    style.imagePadding = 10;
    UIButton *button = [UIButton buttonWithConfiguration:style primaryAction:
        [UIAction actionWithHandler:^(__kindof UIAction *action) { RemoveBanner(); }]];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [window addSubview:button];
    UILayoutGuide *safe = window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [button.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        [button.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [button.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24]
    ]];
    banner = button;
    [defaults setObject:store forKey:notifiedKey];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (banner != button) return;
        [UIView animateWithDuration:0.25 animations:^{ button.alpha = 0; }
                         completion:^(BOOL finished) { if (banner == button) RemoveBanner(); }];
    });
}

static NSString *LookupVersion(NSData *data, NSURLResponse *response, NSError *error) {
    if (error || ![response isKindOfClass:NSHTTPURLResponse.class] ||
        ((NSHTTPURLResponse *)response).statusCode != 200 || !data.length) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    id results = [root isKindOfClass:NSDictionary.class] ? root[@"results"] : nil;
    id first = [results isKindOfClass:NSArray.class] ? [results firstObject] : nil;
    return [first isKindOfClass:NSDictionary.class] ? ValidVersion(first[@"version"]) : nil;
}

void BPPVersionCheckOnLobbyIdle(void) {
    if (lookup || banner) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now < nextCheck || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { BPPVersionCheckDismissBanner(); }];
    });
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    double success = [defaults doubleForKey:successKey], failure = [defaults doubleForKey:failureKey];
    if (!BPPVersionShouldFetch(now, success, failure)) {
        nextCheck = MAX(success <= now ? success + BPP_VERSION_CACHE_SECONDS : 0,
                        failure <= now ? failure + BPP_VERSION_BACKOFF_SECONDS : 0);
        if (success > 0 && success >= failure) Notify(defaults);
        return;
    }

    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 8;
    config.timeoutIntervalForResource = 8;
    config.HTTPShouldSetCookies = NO;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.URLCache = nil;
    config.HTTPAdditionalHeaders = @{@"User-Agent":@"VersionCheck", @"Accept-Language":@"en-US"};
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSURL *url = [NSURL URLWithString:@"https://itunes.apple.com/lookup?bundleId=com.playthebazaar.TheBazaar&country=us"];
    NSUInteger ticket = ++generation;
    lookup = [session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *version = LookupVersion(data, response, error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket != generation) return;
            lookup = nil;
            if (version) [defaults setObject:version forKey:storeKey];
            [defaults setDouble:NSDate.date.timeIntervalSince1970 forKey:version ? successKey : failureKey];
            // The next idle frame revalidates the lobby before displaying anything.
        });
    }];
    [lookup resume];
    [session finishTasksAndInvalidate];
}
