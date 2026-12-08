#import "PluginBundle.h"
#import <dlfcn.h>
#import <os/log.h>

static BOOL DirectoryContainsCatalogHost(NSString *directory) {
    if (!directory.length) return NO;
    NSString *hostPath = [directory stringByAppendingPathComponent:@"host.html"];
    return [NSFileManager.defaultManager isReadableFileAtPath:hostPath];
}

NSString *BPPResourceDirectory(void) {
    static NSString *resolvedDirectory;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        Dl_info info;
        if (dladdr((const void *)&BPPResourceDirectory, &info) != 0 && info.dli_fname) {
            NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
            NSString *dylibDir = [dylibPath stringByDeletingLastPathComponent];
            NSString *parentDir = [dylibDir stringByDeletingLastPathComponent];
            if (dylibDir.length) {
                [candidates addObject:[dylibDir stringByAppendingPathComponent:@"BPPCatalog.bundle"]];
                [candidates addObject:[dylibDir stringByAppendingPathComponent:@"BPPCatalog"]];
            }
            if (parentDir.length) {
                [candidates addObject:[parentDir stringByAppendingPathComponent:@"BPPCatalog.bundle"]];
                [candidates addObject:[parentDir stringByAppendingPathComponent:@"BPPCatalog"]];
            }
        }
        NSString *mainRes = NSBundle.mainBundle.resourcePath;
        if (mainRes.length) {
            [candidates addObject:[mainRes stringByAppendingPathComponent:@"BPPCatalog.bundle"]];
            [candidates addObject:[mainRes stringByAppendingPathComponent:@"BPPCatalog"]];
        }
        [candidates addObject:@"/var/jb/Library/Application Support/BazaarPlusPlus/BPPCatalog.bundle"];
        [candidates addObject:@"/Library/Application Support/BazaarPlusPlus/BPPCatalog.bundle"];

        for (NSString *candidate in candidates) {
            if (DirectoryContainsCatalogHost(candidate)) {
                resolvedDirectory = [candidate copy];
                os_log_info(OS_LOG_DEFAULT, "BPP resource directory resolved: %{public}@", resolvedDirectory);
                return;
            }
        }
        resolvedDirectory = [[mainRes ?: @"" stringByAppendingPathComponent:@"BPPCatalog"] copy];
        os_log_error(OS_LOG_DEFAULT, "BPP resource directory missing host.html, fallback: %{public}@", resolvedDirectory);
    });
    return resolvedDirectory;
}

NSString *BPPResourcePath(NSString *relativePath) {
    NSString *base = BPPResourceDirectory();
    return relativePath.length ? [base stringByAppendingPathComponent:relativePath] : base;
}

BOOL BPPShouldActivateInCurrentProcess(void) {
    NSBundle *mainBundle = NSBundle.mainBundle;
    NSString *bundleId = mainBundle.bundleIdentifier;
    if ([bundleId hasPrefix:@"com.playthebazaar."]) return YES;

    NSString *execName = mainBundle.executablePath.lastPathComponent;
    if ([execName isEqualToString:@"TheBazaar"]) return YES;

    NSString *unityPath = [mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"UnityFramework.framework"];
    if ([NSFileManager.defaultManager fileExistsAtPath:unityPath]) {
        NSDictionary *info = mainBundle.infoDictionary;
        NSString *bundleName = [info[@"CFBundleName"] isKindOfClass:NSString.class] ? info[@"CFBundleName"] : @"";
        NSString *displayName = [info[@"CFBundleDisplayName"] isKindOfClass:NSString.class]
            ? info[@"CFBundleDisplayName"] : @"";
        if ([bundleName rangeOfString:@"Bazaar" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [displayName rangeOfString:@"Bazaar" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    os_log_info(OS_LOG_DEFAULT, "BPP skipping non-target host bundle=%{public}@ exec=%{public}@",
                bundleId ?: @"-", execName ?: @"-");
    return NO;
}
