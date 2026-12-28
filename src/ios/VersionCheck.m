#import "VersionCheck.h"
#import "VersionCheckMath.h"
#import <UIKit/UIKit.h>

static NSString *const storeKey = @"BPPVersionCheckStoreVersion";
static NSString *const successKey = @"BPPVersionCheckLastSuccessAt";
static NSString *const failureKey = @"BPPVersionCheckLastFailureAt";
static NSString *const notifiedKey = @"BPPVersionCheckLastNotifiedVersion";
static NSString *const pluginKey = @"BPPVersionCheckPluginVersion";
static NSString *const pluginSuccessKey = @"BPPVersionCheckPluginLastSuccessAt";
static NSString *const pluginFailureKey = @"BPPVersionCheckPluginLastFailureAt";

static NSString *ValidVersion(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] > 43) return nil;
    const char *bytes = [value UTF8String];
    return BPPVersionParse(bytes, NULL) && strlen(bytes) == [value length] ? value : nil;
}

static NSString *GameVersion(void) {
    return ValidVersion([NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
}

static BPPVersionAdvice Advice(NSString *store) {
    return BPPVersionEvaluate(GameVersion().UTF8String, store.UTF8String, BPP_SUPPORTED_MAX_GAME_VERSION);
}

NSDictionary *BPPVersionCheckDiagnosticFields(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *store = ValidVersion([defaults objectForKey:storeKey]);
    NSString *plugin = ValidVersion([defaults objectForKey:pluginKey]);
    return @{@"storeVersion":store ?: @"unknown", @"supportedMaxVersion":@BPP_SUPPORTED_MAX_GAME_VERSION,
             @"versionAdvice":@(BPPVersionAdviceLabel(Advice(store))), @"latestPluginVersion":plugin ?: @"unknown",
             @"pluginAdvice":@(BPPPluginAdviceLabel(BPPVersionEvaluatePlugin(BPP_PLUGIN_VERSION, plugin.UTF8String)))};
}

static BOOL Traditional(NSString *language) {
    return [language hasPrefix:@"zh-hant"] || [language hasPrefix:@"zh-tw"] ||
           [language hasPrefix:@"zh-hk"] || [language hasPrefix:@"zh-mo"];
}

NSString *BPPVersionCheckSettingsSummary(NSString *language) {
    NSString *lang = language.lowercaseString;
    BOOL zh = !lang.length || [lang hasPrefix:@"zh"], trad = Traditional(lang);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *plugin = ValidVersion([defaults objectForKey:pluginKey]);
    NSString *store = ValidVersion([defaults objectForKey:storeKey]);
    NSString *game = GameVersion();
    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    BOOL update = BPPVersionEvaluatePlugin(BPP_PLUGIN_VERSION, plugin.UTF8String) == BPPPluginAdviceUpdateAvailable;
    NSString *pluginFormat = zh ? (update ? @"%@：%@ → 最新：%@" : @"%@：%@（最新：%@）")
                                : (update ? @"%@ %@ → Latest %@" : @"%@ %@ (latest %@)");
    NSString *first = [NSString stringWithFormat:pluginFormat,
        zh ? (trad ? @"外掛版本" : @"插件版本") : @"Plugin", @BPP_PLUGIN_VERSION, plugin ?: @"—"];
    NSString *status = nil;
    BPPVersionAdvice advice = BPPVersionEvaluate(game.UTF8String, store.UTF8String, BPP_SUPPORTED_MAX_GAME_VERSION);
    // A sideloaded build can already be newer than the plugin's support limit.
    if (advice == BPPVersionAdviceUpToDate && BPPVersionExceedsSupportLimit(game.UTF8String))
        advice = BPPVersionAdviceWaitPlugin;
    switch (advice) {
        case BPPVersionAdviceUpToDate:
            status = zh ? (trad ? @"已適配" : @"已适配") : @"Supported";
            break;
        case BPPVersionAdviceUpdateReady:
            status = zh ? (trad ? @"建議更新脫殼包" : @"建议更新脱壳包") : @"Update decrypted IPA";
            break;
        case BPPVersionAdviceWaitPlugin:
            status = zh ? (trad ? @"等待外掛適配" : @"等待插件适配") : @"Wait for plugin support";
            break;
        case BPPVersionAdviceUnknown: break;
    }
    NSString *latest = status ? [NSString stringWithFormat:@"%@ · %@", store, status] : (store ?: @"—");
    return [NSString stringWithFormat:zh ? @"%@\n%@：%@ (%@)（最新：%@）" : @"%@\n%@ %@ (%@) (latest %@)",
            first, zh ? (trad ? @"遊戲版本" : @"游戏版本") : @"Game", game ?: @"—", build ?: @"—", latest];
}

// All mutable state is confined to the main queue. A cancelled lookup must
// neither present over gameplay nor count as a failed network attempt.
enum Source { AppStore, PluginRelease, SourceCount };
static NSURLSessionDataTask *lookups[SourceCount];
static NSTimeInterval nextCheck[SourceCount];
static NSUInteger generation;
static UIButton *banner;
static BOOL settingsOpen;

static void RemoveBanner(void) {
    [banner removeFromSuperview];
    banner = nil;
}

void BPPVersionCheckDismissBanner(void) {
    if (lookups[AppStore] || lookups[PluginRelease]) {
        ++generation;
        for (int i = 0; i < SourceCount; ++i) {
            [lookups[i] cancel];
            lookups[i] = nil;
        }
    }
    if (banner) RemoveBanner();
    settingsOpen = NO;
    nextCheck[AppStore] = nextCheck[PluginRelease] = 0;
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
    if (Traditional(language))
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
        nextCheck[AppStore] = 0;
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

static NSString *LookupVersion(enum Source source, NSData *data, NSURLResponse *response, NSError *error) {
    if (error || ![response isKindOfClass:NSHTTPURLResponse.class] ||
        ((NSHTTPURLResponse *)response).statusCode != 200 || !data.length) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    if (source == PluginRelease) {
        if (![root[@"draft"] isEqual:@NO] || ![root[@"prerelease"] isEqual:@NO]) return nil;
        NSString *tag = root[@"tag_name"];
        if (![tag isKindOfClass:NSString.class] || tag.length > 44) return nil;
        const char *bytes = tag.UTF8String;
        if (!bytes || strlen(bytes) != tag.length) return nil;
        const char *version = BPPVersionParseTag(bytes);
        return version ? @(version) : nil;
    }
    id results = root[@"results"];
    id first = [results isKindOfClass:NSArray.class] ? [results firstObject] : nil;
    return [first isKindOfClass:NSDictionary.class] ? ValidVersion(first[@"version"]) : nil;
}

static void CheckSource(enum Source source, NSTimeInterval now) {
    if (lookups[source] || now < nextCheck[source]) return;
    BOOL plugin = source == PluginRelease;
    NSString *successAt = plugin ? pluginSuccessKey : successKey;
    NSString *failureAt = plugin ? pluginFailureKey : failureKey;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    double success = [defaults doubleForKey:successAt], failure = [defaults doubleForKey:failureAt];
    if (!BPPVersionShouldFetch(now, success, failure)) {
        nextCheck[source] = MAX(success <= now ? success + BPP_VERSION_CACHE_SECONDS : 0,
                                failure <= now ? failure + BPP_VERSION_BACKOFF_SECONDS : 0);
        if (!plugin && !settingsOpen && !banner && success > 0 && success >= failure) Notify(defaults);
        return;
    }

    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 8;
    config.timeoutIntervalForResource = 8;
    config.HTTPShouldSetCookies = NO;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.URLCache = nil;
    config.HTTPAdditionalHeaders = plugin
        ? @{@"User-Agent":@"BazaarPlusPlus-iOS", @"Accept":@"application/vnd.github+json"}
        : @{@"User-Agent":@"VersionCheck", @"Accept-Language":@"en-US"};
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSURL *url = [NSURL URLWithString:plugin
        ? @"https://api.github.com/repos/thunderning/BazaarPlusPlus_IOS/releases/latest"
        : @"https://itunes.apple.com/lookup?bundleId=com.playthebazaar.TheBazaar&country=us"];
    // Invalidate both tickets only on cancellation. Either source may finish first.
    NSUInteger ticket = generation;
    lookups[source] = [session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *version = LookupVersion(source, data, response, error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket != generation) return;
            lookups[source] = nil;
            if (version) [defaults setObject:version forKey:plugin ? pluginKey : storeKey];
            [defaults setDouble:NSDate.date.timeIntervalSince1970 forKey:version ? successAt : failureAt];
            // The next idle frame revalidates the lobby before displaying anything.
        });
    }];
    [lookups[source] resume];
    [session finishTasksAndInvalidate];
}

static void CheckVersions(BOOL settings) {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { BPPVersionCheckDismissBanner(); }];
    });
    if (settingsOpen && !settings) nextCheck[AppStore] = 0; // Recheck cached advice on return to lobby.
    settingsOpen = settings;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    CheckSource(AppStore, now);
    CheckSource(PluginRelease, now);
}

void BPPVersionCheckOnLobbyIdle(void) {
    CheckVersions(NO);
}

void BPPVersionCheckOnSettingsOpened(BOOL inRun) {
    if (inRun) {
        BPPVersionCheckDismissBanner();
        return;
    }
    if (settingsOpen) return;
    if (banner) RemoveBanner();
    CheckVersions(YES);
}
