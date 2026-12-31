#import "DiagnosticExport.h"
#if defined(__APPLE__) && TARGET_OS_IOS
#import "UnityRuntime.h"
#endif
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

static const NSUInteger logLimit = 512 * 1024;
static NSString *const currentLog = @"BPPDebug.log";
static NSString *const previousLog = @"BPPDebug.prev.log";

NSString *BPPDiagnosticDirectory(NSString *cache) {
    return [cache stringByAppendingPathComponent:@"BPPDiagExport"];
}

static NSData *ReadTail(NSString *path, NSUInteger length, off_t offset) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:length];
    NSUInteger done = 0;
    while (done < length) {
        ssize_t n = pread(fd, (char *)data.mutableBytes + done, length - done, offset + done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        done += n;
    }
    close(fd);
    return done == length ? data : nil;
}

NSDictionary *BPPDiagnosticSnapshot(NSString *cache, BOOL enabled, BOOL includeContents) {
    if (!cache.length) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObject:@(enabled) forKey:@"enabled"];
    BOOL hasLogs = NO;
    for (NSString *name in @[currentLog, previousLog]) {
        NSString *path = [cache stringByAppendingPathComponent:name];
        struct stat info;
        BOOL exists = lstat(path.fileSystemRepresentation, &info) == 0;
        if ((!exists && errno != ENOENT) || (exists && !S_ISREG(info.st_mode))) return nil;
        off_t size = exists ? info.st_size : 0;
        hasLogs |= size > 0;
        [result setObject:@(size) forKey:[name isEqual:currentLog] ? @"logBytes" : @"prevLogBytes"];
        if (includeContents && exists) {
            NSUInteger length = (NSUInteger)MIN(size, (off_t)logLimit);
            NSData *data = length ? ReadTail(path, length, size - length) : [NSData data];
            if (!data) return nil;
            [result setObject:data forKey:name];
        }
    }
    [result setObject:@(hasLogs) forKey:@"hasLogs"];
    return result;
}

// ZIP32, stored entries. Three fixed UTF-8 names and bounded payloads fit ZIP32.
static void Append16(NSMutableData *out, uint16_t n) {
    uint8_t bytes[] = {(uint8_t)n, (uint8_t)(n >> 8)};
    [out appendBytes:bytes length:2];
}

static void Append32(NSMutableData *out, uint32_t n) {
    Append16(out, n);
    Append16(out, n >> 16);
}

static NSData *Archive(NSDictionary *snapshot, NSString *summary) {
    NSMutableData *zip = [NSMutableData data], *central = [NSMutableData data];
    unsigned count = 0;
    for (NSString *name in @[@"summary.txt", currentLog, previousLog]) {
        NSData *body = count ? [snapshot objectForKey:name] : [summary dataUsingEncoding:NSUTF8StringEncoding];
        if (!body.length) continue;
        NSData *filename = [name dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t offset = (uint32_t)zip.length;
        uint32_t crc = (uint32_t)crc32(0, body.bytes, (uInt)body.length);
        Append32(zip, 0x04034b50);
        Append32(central, 0x02014b50);
        Append16(central, 20);
        for (NSMutableData *header in @[zip, central]) {
            Append16(header, 20);
            Append16(header, 0x0800);
            Append16(header, 0); // store
            Append16(header, 0);
            Append16(header, 0x21); // 1980-01-01, earliest DOS date
            Append32(header, crc);
            Append32(header, (uint32_t)body.length);
            Append32(header, (uint32_t)body.length);
            Append16(header, (uint16_t)filename.length);
            Append16(header, 0);
        }
        Append32(central, 0); // comment length and disk
        Append16(central, 0);
        Append32(central, 0);
        Append32(central, offset);
        [central appendData:filename];
        [zip appendData:filename];
        [zip appendData:body];
        count++;
    }
    uint32_t start = (uint32_t)zip.length;
    [zip appendData:central];
    Append32(zip, 0x06054b50);
    Append32(zip, 0);
    Append16(zip, count);
    Append16(zip, count);
    Append32(zip, (uint32_t)central.length);
    Append32(zip, start);
    Append16(zip, 0);
    return zip;
}

static NSString *DigestPrefix(NSData *zip) {
    unsigned char hash[32];
#ifdef __APPLE__
    CC_SHA256(zip.bytes, (CC_LONG)zip.length, hash);
#else
    SHA256(zip.bytes, zip.length, hash);
#endif
    return [NSString stringWithFormat:@"%02x%02x%02x%02x", hash[0], hash[1], hash[2], hash[3]];
}

// Reject the entire field on unexpected input. Never serialize defaults, service replies or errors.
static NSString *Label(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 96) return @"unknown";
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._-,"];
    if ([value rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound ||
        [value containsString:@".."] || [value hasPrefix:@"."]) return @"unknown";
    NSString *normalized = [[value lowercaseString] stringByReplacingOccurrencesOfString:@"_" withString:@""];
    for (NSString *key in @[@"token", @"bearer", @"authorization", @"accountid", @"playername"])
        if ([normalized containsString:key]) return @"unknown";
    return value;
}

static NSString *Summary(NSDictionary *snapshot, NSDictionary *fields, NSString *utc, NSString *local) {
    NSMutableString *text = [NSMutableString stringWithFormat:@"utc=%@\nlocal=%@\nlogEnabled=%d\n",
        utc, local, [[snapshot objectForKey:@"enabled"] boolValue]];
    for (NSString *key in @[@"pluginVersion", @"BPP_BUILD_MARKER", @"CFBundleShortVersionString",
                            @"CFBundleVersion", @"iOS", @"hw.machine",
                            @"storeVersion", @"supportedMaxVersion", @"versionAdvice", @"latestPluginVersion", @"pluginAdvice",
                            @"hookReplay", @"hookRunMsg", @"hookTooltipDock", @"hookTooltipFade"])
        [text appendFormat:@"%@=%@\n", key, Label([fields objectForKey:key])];
    for (NSString *key in @[@"fpsMode", @"framePriority", @"previewAlways", @"previewFontPercent",
                            @"scalePercent", @"rankMode", @"bilingual", @"skillImpact",
                            @"haptics", @"hapticsCore", @"hapticsRunning", @"hapticsFallback",
                            @"hapticsHooks", @"hapticsListeners", @"historyRuns", @"pending", @"sending", @"done", @"failed",
                            @"prevSessionClean", @"prevInBackground", @"prevMemWarnings", @"prevWebResets", @"prevPeakMB",
                            @"memWarnings", @"webResets", @"footprintMB"]) {
        id number = [fields objectForKey:key];
        if ([number isKindOfClass:NSNumber.class]) [text appendFormat:@"%@=%lld\n", key, [number longLongValue]];
        else [text appendFormat:@"%@=unknown\n", key];
    }
    for (NSString *name in @[currentLog, previousLog]) {
        NSData *data = [snapshot objectForKey:name];
        long long bytes = [[snapshot objectForKey:[name isEqual:currentLog] ? @"logBytes" : @"prevLogBytes"] longLongValue];
        [text appendFormat:@"%@ exists=%d bytes=%lld truncated=%d\n", name, data != nil, bytes,
                           bytes > (long long)logLimit];
    }
    return text;
}

static void Prune(NSString *directory, NSDate *now, NSString *filename) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary *dates = [NSMutableDictionary dictionary];
    for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![name.pathExtension.lowercaseString isEqual:@"zip"] || [name isEqual:filename]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        if (![[attrs objectForKey:NSFileType] isEqual:NSFileTypeRegular]) continue;
        NSDate *modified = [attrs objectForKey:NSFileModificationDate];
        if (modified) [dates setObject:modified forKey:path];
    }
    NSUInteger kept = 0;
    for (NSString *path in [dates keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
        if ([now timeIntervalSinceDate:[dates objectForKey:path]] > 86400 || kept >= 2)
            [fm removeItemAtPath:path error:NULL];
        else kept++;
    }
}

NSDictionary *BPPDiagnosticExport(NSString *cache, NSDictionary *snapshot, NSDictionary *fields) {
    NSDictionary *failure = @{@"ok":@(NO), @"error":@"无法保存诊断包，请检查可用空间后重试"};
    if (!cache.length || !snapshot) return @{@"ok":@(NO), @"error":@"无法读取诊断日志，请稍后重试"};
    NSString *directory = BPPDiagnosticDirectory(cache);
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL] ||
        ![[[fm attributesOfItemAtPath:directory error:NULL] objectForKey:NSFileType] isEqual:NSFileTypeDirectory])
        return failure;
    NSDate *now = NSDate.date;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
    NSString *utc = [formatter stringFromDate:now];
    formatter.timeZone = NSTimeZone.localTimeZone;
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss Z";
    NSString *local = [formatter stringFromDate:now];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSData *zip = Archive(snapshot, Summary(snapshot, fields, utc, local));
    NSString *sha = DigestPrefix(zip);
    NSString *filename = [NSString stringWithFormat:@"BPPDiag-v%@-%@-%@.zip",
        Label([fields objectForKey:@"pluginVersion"]), [formatter stringFromDate:now], sha];
    Prune(directory, now, filename);
    if (![zip writeToFile:[directory stringByAppendingPathComponent:filename] atomically:YES]) return failure;
    return @{@"ok":@(YES), @"filename":filename, @"bytes":@(zip.length), @"sha8":sha,
             @"hasLogs":[snapshot objectForKey:@"hasLogs"], @"logEnabled":[snapshot objectForKey:@"enabled"]};
}

@implementation BPPDiagnosticSession

- (NSUInteger)begin {
    @synchronized (self) {
        if (_phase == BPPDiagnosticPacking || _phase == BPPDiagnosticSharing) return 0;
        _phase = BPPDiagnosticPacking;
        _sha8 = nil;
        return ++_ticket;
    }
}

- (void)presented:(NSUInteger)ticket sha8:(NSString *)sha8 {
    @synchronized (self) {
        if (ticket != _ticket || _phase != BPPDiagnosticPacking) return;
        _phase = BPPDiagnosticSharing;
        _sha8 = [sha8 copy];
    }
}

- (void)timeoutPacking:(NSUInteger)ticket {
    @synchronized (self) {
        if (ticket != _ticket || _phase != BPPDiagnosticPacking) return;
        _phase = BPPDiagnosticFailed;
        _expires = NSDate.timeIntervalSinceReferenceDate + 3;
    }
#if defined(__APPLE__) && TARGET_OS_IOS
    BPPDebugLog(@"settings", @"export=presentation-timeout");
#endif
}

- (void)finish:(NSUInteger)ticket {
    @synchronized (self) {
        if (ticket != _ticket) return;
        if (_phase == BPPDiagnosticSharing) _phase = BPPDiagnosticExported;
        else if (_phase == BPPDiagnosticPacking) _phase = BPPDiagnosticFailed;
        else return;
        _expires = NSDate.timeIntervalSinceReferenceDate + 3;
    }
}

- (BPPDiagnosticPhase)phaseResetFeedback:(BOOL)reset sha8:(NSString **)sha8 {
    @synchronized (self) {
        if ((_phase == BPPDiagnosticExported || _phase == BPPDiagnosticFailed) &&
            (reset || NSDate.timeIntervalSinceReferenceDate >= _expires)) {
            _phase = BPPDiagnosticIdle;
            _sha8 = nil;
        }
        if (sha8) *sha8 = _sha8;
        return _phase;
    }
}
@end

#if defined(__APPLE__) && TARGET_OS_IOS
#import <UIKit/UIKit.h>
#import "DisplayTuning.h"
#import "History.h"
#import "GameEncounters.h"
#import "NativeReplay.h"
#import "RunMessageHooks.h"
#import "TooltipDock.h"
#import "SessionHealth.h"
#import "VersionCheck.h"
#import "QoL.h"
#import "HapticsObserver.h"
#include <sys/sysctl.h>

static BPPDiagnosticSession *DiagnosticSession(void) {
    static BPPDiagnosticSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ session = [BPPDiagnosticSession new]; });
    return session;
}

BPPDiagnosticPhase BPPDiagnosticProgress(BOOL reopened, NSString **sha8) {
    return [DiagnosticSession() phaseResetFeedback:reopened sha8:sha8];
}

static NSDictionary *DiagnosticFields(NSDictionary *counts) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *game = NSBundle.mainBundle.infoDictionary;
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    char model[128] = {0};
    size_t length = sizeof(model);
    NSString *machine = sysctlbyname("hw.machine", model, &length, NULL, 0) == 0
        ? [NSString stringWithUTF8String:model] : nil;
    BPPHapticsHealth haptics = BPPHapticsGetHealth();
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
        @"haptics":@(BPPHapticsPreference(defaults)), @"hapticsCore":@(haptics.supported),
        @"hapticsRunning":@(haptics.running), @"hapticsFallback":@(haptics.fallback),
        @"hapticsHooks":@(BPPHapticsHookMask()), @"hapticsListeners":@(BPPHapticsListenerCount()),
        @"skillImpact":@(BPPRunSkillPreference(defaults))
    } mutableCopy];
    [fields addEntriesFromDictionary:counts];
    [fields addEntriesFromDictionary:BPPVersionCheckDiagnosticFields()];
    [fields addEntriesFromDictionary:BPPSessionHealthDiagnosticFields()];
    fields[@"hookReplay"] = @(BPPNativeReplayHealthStatus());
    fields[@"hookRunMsg"] = @(BPPRunMessageHooksHealthStatus());
    fields[@"hookTooltipDock"] = @(BPPTooltipDockHealthStatus());
    fields[@"hookTooltipFade"] = @(BPPTooltipFadeHealthStatus());
    return fields;
}

static UIWindow *DiagnosticWindow(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState != UIApplicationStateActive) return nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow && window.windowLevel == UIWindowLevelNormal &&
                !window.hidden && window.rootViewController) return window;
        }
    }
    // Some Unity builds still use the legacy app delegate without a scene.
    UIWindow *legacy = [app.delegate respondsToSelector:@selector(window)] ? app.delegate.window : nil;
    return !legacy.windowScene && legacy.isKeyWindow && legacy.windowLevel == UIWindowLevelNormal ? legacy : nil;
}

static UIViewController *DiagnosticPresenter(UIWindow *window, UIViewController *vc) {
    if (!window || window.hidden || !vc || vc.isBeingDismissed || vc.isBeingPresented) return nil;
    if ([vc isKindOfClass:UIAlertController.class] || [vc isKindOfClass:UIActivityViewController.class]) return nil;
    UIViewController *next = vc.presentedViewController;
    if (!next && [vc isKindOfClass:UINavigationController.class])
        next = ((UINavigationController *)vc).visibleViewController;
    if (!next && [vc isKindOfClass:UITabBarController.class])
        next = ((UITabBarController *)vc).selectedViewController;
    if (next) return DiagnosticPresenter(window, next);
    return vc.viewIfLoaded.window == window ? vc : nil;
}

static void ShareDiagnostics(NSUInteger ticket, NSString *cache, NSDictionary *result) {
    BPPDiagnosticSession *session = DiagnosticSession();
    UIWindow *window = DiagnosticWindow();
    UIViewController *host = DiagnosticPresenter(window, window.rootViewController);
    if (![result[@"ok"] boolValue] || !host) {
        BPPDebugLog(@"settings", host ? @"export=write-failed" : @"export=no-presenter");
        [session finish:ticket];
        return;
    }
    NSString *path = [BPPDiagnosticDirectory(cache) stringByAppendingPathComponent:result[@"filename"]];
    UIActivityViewController *sheet = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    popover.sourceView = host.view;
    popover.sourceRect = CGRectMake(CGRectGetMidX(host.view.bounds), CGRectGetMidY(host.view.bounds), 1, 1);
    popover.permittedArrowDirections = 0;
    sheet.completionWithItemsHandler = ^(__unused UIActivityType type, __unused BOOL completed,
                                         __unused NSArray *items, __unused NSError *error) {
        // Cancellation also ends the share. Leave the file for asynchronous readers.
        [session finish:ticket];
    };
    BPPDisplayCancelTouch();
    [host presentViewController:sheet animated:YES completion:^{
        if (sheet.presentingViewController && sheet.viewIfLoaded.window) {
            [session presented:ticket sha8:result[@"sha8"]];
        } else {
            BPPDebugLog(@"settings", @"export=presentation-failed");
            [session finish:ticket];
        }
    }];
    // UIKit can refuse presentation without running either completion block.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [session timeoutPacking:ticket];
    });
}

void BPPDiagnosticTriggerExport(void) {
    NSUInteger ticket = [DiagnosticSession() begin];
    if (!ticket) return;
    dispatch_async(BPPHistoryQueue(), ^{
        NSDictionary *counts = BPPDiagnosticHistoryCounts();
        BPPDiagnosticSnapshotAsync(YES, ^(NSString *cache, NSDictionary *snapshot) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSDictionary *result = BPPDiagnosticExport(cache, snapshot, DiagnosticFields(counts));
                dispatch_async(dispatch_get_main_queue(), ^{
                    ShareDiagnostics(ticket, cache, result);
                });
            });
        });
    });
}
#endif
