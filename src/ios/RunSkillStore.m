#import "RunSkillStore.h"
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

NSString *BPPSkillPath(NSString *directory, NSString *run) {
    if (!run.length || !directory.length) return nil;
    NSData *bytes = [run dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[32];
#ifdef __APPLE__
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
#else
    SHA256(bytes.bytes, bytes.length, digest);
#endif
    NSMutableString *name = [NSMutableString stringWithString:@"run-"];
    for (unsigned i = 0; i < sizeof digest; i++) [name appendFormat:@"%02X", digest[i]];
    return [directory stringByAppendingPathComponent:[name stringByAppendingString:@".json"]];
}

NSString *BPPLoadSkills(NSString *path) {
    NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
    if (!data.length || ![[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]
                          isKindOfClass:NSDictionary.class]) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

BOOL BPPSaveSkills(NSString *path, NSString *json) {
    if (!path.length || !json.length || ![NSFileManager.defaultManager
        createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES
        attributes:nil error:NULL]) return NO;
    return [json writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

void BPPPruneSkills(NSString *path) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = path.stringByDeletingLastPathComponent;
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        if (name.length != 73 || ![name hasPrefix:@"run-"] || ![name hasSuffix:@".json"] ||
            [name isEqual:path.lastPathComponent]) continue;
        NSString *other = [dir stringByAppendingPathComponent:name];
        if ([[[fm attributesOfItemAtPath:other error:NULL] objectForKey:NSFileType] isEqual:NSFileTypeRegular])
            [fm removeItemAtPath:other error:NULL];
    }
}

BOOL BPPSkillVisible(BOOL enabled, BOOL live, BOOL replay, BOOL equipped) {
    return enabled && live && !replay && equipped;
}

NSString *BPPSkillText(NSString *native, NSString *line) {
    if (!line.length || ![line hasPrefix:@"本局累计："] || [native hasSuffix:line]) return native;
    return native.length ? [NSString stringWithFormat:@"%@\n%@",native,line] : line;
}


NSString *BPPSkillResumeID(NSString *cached, NSString *network) {
    if (!cached.length || cached.length > 128 ||
        [cached rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound)
        return nil;
    return !network.length || [cached isEqual:network] ? cached : nil;
}

// Pooled entries can be rebound before their asynchronous description arrives.
// Only the exact text we wrote is ours to replace or undo.
NSString *BPPSkillOverlayText(NSMutableDictionary *binding, int32_t version, NSString *instance,
                              NSString *current, NSString *line) {
    BOOL owns = [current isEqual:[binding objectForKey:@"written"]];
    BOOL same = [[binding objectForKey:@"version"] isEqual:@(version)] &&
                [[binding objectForKey:@"instance"] isEqual:instance];
    NSString *base = owns ? [binding objectForKey:@"base"] : current;
    if (!instance.length || !line.length || !base.length || (owns && !same)) {
        [binding removeAllObjects];
        return base;
    }
    NSString *text = BPPSkillText(base,line);
    if ([text isEqual:base]) {
        [binding removeAllObjects];
        return base;
    }
    if (!owns || ![text isEqual:current])
        [binding setDictionary:@{@"base":base, @"written":text, @"instance":instance, @"version":@(version)}];
    return text;
}
