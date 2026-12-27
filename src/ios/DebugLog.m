#import "DebugLog.h"
#include <pthread.h>
#include <stdio.h>

static NSRegularExpression *sensitiveFields;

static void CompileSensitiveFields(void) {
    // Consume the entire Authorization: Bearer value, including the credential after the space.
    sensitiveFields = [[NSRegularExpression alloc] initWithPattern:
        @"(https?://[^?\\s]+\\?)\\S*"
        @"|\\b(token|access_token|authorization|bearer|account_?id|player_?name)\\s*[:=]\\s*"
        @"(?:bearer\\s+)?(?:\"[^\"]*\"|'[^']*'|\\S+)"
        @"|\\bbearer\\s+\\S+"
        options:NSRegularExpressionCaseInsensitive error:NULL];
}

static NSString *Sanitize(NSString *value) {
    if (!value.length) return @"";
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, CompileSensitiveFields);
    if (!sensitiveFields) return @"<redacted>";
    NSCharacterSet *newlines = NSCharacterSet.newlineCharacterSet;
    if ([value rangeOfCharacterFromSet:newlines].location != NSNotFound)
        value = [[value componentsSeparatedByCharactersInSet:newlines] componentsJoinedByString:@" "];
    NSArray *matches = [sensitiveFields matchesInString:value options:0 range:NSMakeRange(0, value.length)];
    if (!matches.count) return value;
    NSMutableString *result = [NSMutableString stringWithString:value];
    for (NSTextCheckingResult *match in matches.reverseObjectEnumerator) {
        NSRange url = [match rangeAtIndex:1], key = [match rangeAtIndex:2];
        NSString *replacement = @"Bearer <redacted>";
        if (url.location != NSNotFound)
            replacement = [[value substringWithRange:url] stringByAppendingString:@"<redacted>"];
        else if (key.location != NSNotFound)
            replacement = [[value substringWithRange:key] stringByAppendingString:@"=<redacted>"];
        [result replaceCharactersInRange:match.range withString:replacement];
    }
    return result;
}

static NSString *SessionLine(NSTimeInterval now, NSString *build, NSString *reason) {
    return [NSString stringWithFormat:@"%.3f [session] build=%@ reason=%@\n", now, Sanitize(build), Sanitize(reason)];
}

BOOL BPPDebugWrite(BOOL enabled, NSString *directory, NSString *build, NSMutableDictionary *recent,
                   NSTimeInterval now, NSString *tag, NSString *message) {
    if (!enabled || !directory.length || !message.length) return NO;
    NSString *body = tag ? [NSString stringWithFormat:@"[%@] %@", Sanitize(tag), Sanitize(message)] : nil;
    NSNumber *last = body ? [recent objectForKey:body] : nil;
    if (last && now >= last.doubleValue && now - last.doubleValue < 30) return NO;

    NSString *line = body ? [NSString stringWithFormat:@"%.3f %@\n", now, body]
                          : SessionLine(now, build, message);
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
