#import "DebugLog.h"
#include <stdio.h>

static NSString *SingleLine(NSString *value) {
    return [[value componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
        componentsJoinedByString:@" "];
}

static NSString *SessionLine(NSTimeInterval now, NSString *build, NSString *reason) {
    return [NSString stringWithFormat:@"%.3f [session] build=%@ reason=%@\n", now, SingleLine(build), reason];
}

BOOL BPPDebugWrite(BOOL enabled, NSString *directory, NSString *build, NSMutableDictionary *recent,
                   NSTimeInterval now, NSString *tag, NSString *message) {
    if (!enabled || !directory.length || !message.length) return NO;
    NSString *body = tag ? [NSString stringWithFormat:@"[%@] %@", SingleLine(tag), SingleLine(message)] : nil;
    NSNumber *last = body ? [recent objectForKey:body] : nil;
    if (last && now >= last.doubleValue && now - last.doubleValue < 30) return NO;

    NSString *line = body ? [NSString stringWithFormat:@"%.3f %@\n", now, body]
                          : SessionLine(now, build, SingleLine(message));
    const size_t limit = 256 * 1024;
    size_t bytes = [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (bytes > limit) return NO;
    NSString *path = [directory stringByAppendingPathComponent:@"BPPDebug.log"];
    FILE *file = fopen(path.fileSystemRepresentation, "ab");
    if (!file) return NO;
    long offset = fseek(file, 0, SEEK_END) == 0 ? ftell(file) : -1;
    if (offset < 0) {
        fclose(file);
        return NO;
    }
    if ((size_t)offset > limit - bytes) {
        if (fclose(file)) return NO;
        NSString *header = SessionLine(now, build, @"rotate");
        if ([header lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > limit - bytes) return NO;
        NSString *previous = [directory stringByAppendingPathComponent:@"BPPDebug.prev.log"];
        if (rename(path.fileSystemRepresentation, previous.fileSystemRepresentation)) return NO;
        file = fopen(path.fileSystemRepresentation, "ab");
        if (!file) return NO;
        line = [header stringByAppendingString:line];
    }
    BOOL written = fputs(line.UTF8String, file) >= 0;
    if (fclose(file) || !written) return NO;
    if (!body) [recent removeAllObjects];
    if (recent.count >= 256) {
        // Evict only the oldest pair so a busy tag cannot reset every other throttle.
        NSString *oldest = nil;
        for (NSString *key in recent) {
            if (!oldest || [[recent objectForKey:key] compare:[recent objectForKey:oldest]] == NSOrderedAscending)
                oldest = key;
        }
        [recent removeObjectForKey:oldest];
    }
    if (body) [recent setObject:@(now) forKey:body];
    return YES;
}
