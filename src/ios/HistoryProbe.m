#import "HistoryProbe.h"
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#ifdef __APPLE__
#import <CommonCrypto/CommonHMAC.h>
#import <Security/SecRandom.h>
#else
// Linux test binary links libcrypto.
extern const void *EVP_sha256(void);
extern unsigned char *HMAC(const void *,const void *,int,const unsigned char *,size_t,unsigned char *,unsigned int *);
extern int RAND_bytes(unsigned char *,int);
#endif

BPPProbeCode BPPProbeAlias(NSData *key, char domain, const void *bytes, size_t length) {
    if (key.length != 32 || !bytes || !length || length > 256) return 0;
    unsigned char message[257], digest[32];
    message[0] = (unsigned char)domain;
    memcpy(message+1,bytes,length);
#ifdef __APPLE__
    CCHmac(kCCHmacAlgSHA256,key.bytes,key.length,message,length+1,digest);
#else
    if (!HMAC(EVP_sha256(),key.bytes,32,message,length+1,digest,NULL)) return 0;
#endif
    BPPProbeCode result;
    memcpy(&result,digest,sizeof result);
    return result;
}

static BOOL Remove(NSString *path) {
    return path && (unlink(path.fileSystemRepresentation) == 0 || errno == ENOENT);
}
static BOOL Write(NSData *data, NSString *path) {
    NSUInteger options = NSDataWritingAtomic;
#ifdef __APPLE__
    options |= NSDataWritingFileProtectionComplete;
#endif
    return [data writeToFile:path options:options error:NULL];
}
static const NSUInteger MaxLog = 32768;
static NSData *ReadBounded(NSString *path, NSUInteger limit) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if (![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize > limit) return nil;
    return [NSData dataWithContentsOfFile:path];
}

@implementation BPPHistoryProbe
@synthesize key = _key;
- (int64_t)deadline { return _key ? _started + 21600 : 0; }

- (instancetype)initWithKeyPath:(NSString *)path logPath:(NSString *)log now:(int64_t)now {
    if ((self = [super init])) {
        _keyPath = [path copy];
        _logPath = [log copy];
        NSData *saved = ReadBounded(path,40);
        if (saved.length == 40) {
            [saved getBytes:&_started length:8];
            if (_started <= 0) {
                if (![self clear]) return nil;
            } else _key = [[saved subdataWithRange:NSMakeRange(8,32)] copy];
        } else if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
            if (!saved || ![self clear]) return nil;
        }
        if (![self expire:now]) return nil;
        if (_key && ![self append:@"restart" now:now]) return nil;
    }
    return self;
}
- (BOOL)append:(NSString *)event now:(int64_t)now {
    NSData *old = ReadBounded(_logPath, MaxLog);
    if (!old && ![event isEqual:@"start"] && ![event isEqual:@"restart"]) return NO;
    NSMutableData *log = old ? [old mutableCopy] : [NSMutableData data];
    NSString *line = [NSString stringWithFormat:@"%lld %@\n",(long long)now,event];
    [log appendData:[line dataUsingEncoding:NSASCIIStringEncoding]];
    if (log.length > MaxLog) {
        // Keep the session header and newest complete events.
        const char *bytes = log.bytes;
        const char *first = memchr(bytes,'\n',log.length);
        const char *cut = memchr(bytes + 4096,'\n',log.length - 4096);
        if (!first || !cut || cut <= first) return NO;
        [log replaceBytesInRange:NSMakeRange(first+1-bytes,cut-first) withBytes:NULL length:0];
    }
    return Write(log,_logPath);
}
- (BOOL)clear {
    _key = nil;
    _started = _last = _lastProfile = 0;
    _previous = (BPPProbeSample){0};
    _lastDay = _lastSegment = 0;
    BOOL removed = Remove(_keyPath);
    return Remove(_logPath) && removed;
}
- (BOOL)start:(int64_t)now {
    if (_key || now <= 0) return NO;
    unsigned char bytes[40];
    memcpy(bytes,&now,8);
#ifdef __APPLE__
    if (SecRandomCopyBytes(kSecRandomDefault,32,bytes+8) != 0) return NO;
#else
    if (RAND_bytes(bytes+8,32) != 1) return NO;
#endif
    if (![self clear] || ![self append:@"start" now:now]) return NO;
    if (!Write([NSData dataWithBytes:bytes length:40],_keyPath)) {
        Remove(_logPath);
        return NO;
    }
    _started = now;
    _key = [[NSData alloc] initWithBytes:bytes+8 length:32];
    return YES;
}
- (BOOL)stop:(int64_t)now {
    _key = nil;
    if (!Remove(_keyPath)) return NO;
    return ![NSFileManager.defaultManager fileExistsAtPath:_logPath] || [self append:@"stop" now:now];
}
- (BOOL)expire:(int64_t)now {
    if (!_started && [NSFileManager.defaultManager fileExistsAtPath:_logPath]) {
        NSData *log = ReadBounded(_logPath,MaxLog);
        if (!log) return NO;
        NSString *text = [[NSString alloc] initWithData:log encoding:NSASCIIStringEncoding];
        _started = text.longLongValue;
        if (_started <= 0) return [self clear];
    }
    if (_started && (now < _started || now - _started >= 86400)) return [self clear];
    if (_key && now - _started >= 21600) return [self stop:now];
    return YES;
}
static NSString *AliasText(BPPProbeCode code) {
    return code ? [NSString stringWithFormat:@"%016llx",(unsigned long long)code] : @"-";
}
- (BOOL)record:(BPPProbeSample)s now:(int64_t)now {
    if (![self expire:now] || !_key) return NO;
    if (_last && now == _last) return YES;
    BPPProbeSample p = _previous;
    BOOL day = _lastDay && s.day && _lastDay != s.day && s.segment && s.segment == _lastSegment;
    BOOL start = s.segment && s.segment != _lastSegment;
    BOOL account = s.profile && _lastProfile && s.profile != _lastProfile;
    if (_last && s.phase == p.phase && s.cached == p.cached &&
        s.cacheEmpty == p.cacheEmpty && s.profile == p.profile &&
        s.segment == p.segment && s.hero == p.hero && s.anchor == p.anchor &&
        !s.gap && !s.rebuilt && !account && !day) return YES;
    NSArray *names = @[@"unknown",@"lobby",@"run",@"sync",@"gap",@"end",@"transition"];
    NSString *phase = s.phase < names.count ? [names objectAtIndex:s.phase] : @"unknown";
    NSMutableString *event = [NSMutableString stringWithString:phase];
    if (s.cacheEmpty) [event appendString:@"+cache-empty"];
    else if (s.cached && (s.phase == BPPProbeLobby || s.phase == BPPProbeTransition))
        [event appendString:@"+cache-present"];
    if (s.gap) [event appendString:@"+resume-gap"];
    if (s.rebuilt) [event appendString:@"+rebuild"];
    if (day) [event appendString:@"+day-change"];
    if (account) [event appendString:@"+profile-change"];
    if (p.anchor && !s.anchor) [event appendString:@"+anchor-lost"];
    if (s.anchor && !p.anchor) [event appendString:@"+anchor-found"];
    if (start) [event appendString:@"+segment-start"];
    [event appendFormat:@" data=- cached=%@ profile=%@ segment=%@ hero=%@",
        AliasText(s.cached),AliasText(s.profile),AliasText(s.segment),AliasText(s.hero)];
    if (![self append:event now:now]) return NO;
    if (s.profile) _lastProfile = s.profile;
    if (s.segment) {
        if (start || s.day) _lastDay = s.day;
        _lastSegment = s.segment;
    }
    _previous = s;
    _last = now;
    return YES;
}
@end

// Independent of the optional diagnostic key and its expiration/rotation.
NSData *BPPHistoryLocalKey(NSString *path) {
    NSData *existing = ReadBounded(path,32);
    if (existing) return existing.length == 32 ? existing : nil;
    if (!path || [NSFileManager.defaultManager fileExistsAtPath:path]) return nil;
    unsigned char bytes[32];
#ifdef __APPLE__
    if (SecRandomCopyBytes(kSecRandomDefault,sizeof bytes,bytes)) return nil;
#else
    if (RAND_bytes(bytes,sizeof bytes) != 1) return nil;
#endif
    NSData *key = [NSData dataWithBytes:bytes length:sizeof bytes];
    return Write(key,path) ? key : nil;
}
