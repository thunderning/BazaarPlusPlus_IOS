#import "HistoryServices.h"
#include <string.h>

#ifdef __APPLE__
#import <Security/Security.h>
@implementation BPPHistoryKeychain
- (NSDictionary *)query {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"BazaarPlusPlus.history.v1",
             (__bridge id)kSecAttrAccount: @"native-session"};
}
- (NSDictionary *)session {
    NSMutableDictionary *query = [self.query mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef value = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &value) != errSecSuccess) return nil;
    return [NSJSONSerialization JSONObjectWithData:CFBridgingRelease(value) options:0 error:NULL];
}
- (BOOL)replaceSession:(NSDictionary *)value {
    NSMutableDictionary *query = [self.query mutableCopy];
    if (!value) {
        OSStatus result = SecItemDelete((__bridge CFDictionaryRef)query);
        return result == errSecSuccess || result == errSecItemNotFound;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
    if (!data) return NO;
    NSDictionary *update = @{(__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly};
    OSStatus result = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
    if (result != errSecItemNotFound) return result == errSecSuccess;
    [query addEntriesFromDictionary:update];
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL) == errSecSuccess;
}
@end
#endif

#ifdef __APPLE__
#import <CommonCrypto/CommonDigest.h>
#else
#import <openssl/sha.h>
#endif

NSString *BPPHistoryGuid(const uint8_t *b) {
    if (!b || !memcmp(b,(uint8_t[16]){0},16)) return nil;
    return [NSString stringWithFormat:@"%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[3],b[2],b[1],b[0],b[5],b[4],b[7],b[6],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]];
}

static NSString *AccountScope(NSString *account) {
    unsigned char hash[32];
#ifdef __APPLE__
    CC_SHA256(account.UTF8String, (CC_LONG)account.length, hash);
#else
    SHA256((const unsigned char *)account.UTF8String, account.length, hash);
#endif
    NSMutableString *scope = [NSMutableString string];
    for (unsigned i = 0; i < sizeof(hash); i++) [scope appendFormat:@"%02x",hash[i]];
    return scope;
}

static BOOL Text(id value) {
    return [value isKindOfClass:NSString.class] && [value length] && [value length] <= 256;
}

static BOOL Matches(NSString *text, NSString *pattern) {
    return Text(text) && NSEqualRanges([text rangeOfString:pattern options:NSRegularExpressionSearch],
                                      NSMakeRange(0, text.length));
}
static BOOL Identifier(NSString *text) {
    return Matches(text, @"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}");
}
static BOOL BundleID(NSString *text) {
    return Matches(text, @"[0-7][0-9A-HJKMNP-TV-Z]{25}");
}
static NSString *Trimmed(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? text : nil;
}
static BOOL SafeGameToken(NSString *text) {
    if (!text.length || text.length > 8192) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\r' || c == '\n' || c == 0) return NO;
    }
    return YES;
}
static BOOL SafeHeaderToken(NSString *text) {
    if (!text.length || text.length > 64) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\r' || c == '\n' || c == '\t' || c == 0) return NO;
    }
    return YES;
}
static BOOL SafeGhostSessionToken(id value) {
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *text = value;
    if (text.length <= 6 || text.length > 1024 || ![text hasPrefix:@"bppg1."]) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 0x21 || c > 0x7e) return NO;
    }
    return YES;
}
static NSMutableURLRequest *V6Request(NSString *route) {
    NSURL *url = [NSURL URLWithString:[@"https://mod-api-v6.bazaarplusplus.com" stringByAppendingString:route]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:120];
    request.HTTPShouldHandleCookies = NO;
    return request;
}

static BOOL Number(id value) {
    return [value isKindOfClass:NSNumber.class] && [value doubleValue] >= 0 &&
        [value doubleValue] <= 9007199254740991. && [value doubleValue] == [value longLongValue];
}

static NSDictionary *Ghost(id row, NSString *account) {
    if (![row isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *local = [row objectForKey:@"opponent"], *visitor = [row objectForKey:@"player"];
    if (![local isKindOfClass:NSDictionary.class] || ![visitor isKindOfClass:NSDictionary.class] ||
        ![[local objectForKey:@"account_id"] isEqual:account] ||
        !Identifier([visitor objectForKey:@"account_id"]) || [[visitor objectForKey:@"account_id"] isEqual:account] ||
        !Identifier([row objectForKey:@"battle_id"]) || !BundleID([row objectForKey:@"bundle_id"]) ||
        !Number([row objectForKey:@"day"]) || !Number([row objectForKey:@"hour"]) ||
        !Number([row objectForKey:@"recorded_at_ms"])) return nil;
    // The challenger is the uploader. Never retain presigned URLs or account IDs.
    id winner = [row objectForKey:@"winner_combatant_id"], raw = [row objectForKey:@"result"];
    NSString *result = [winner isEqual:@"Opponent"] ? @"win" : [winner isEqual:@"Player"] ? @"loss" :
        [raw isEqual:@"loss"] ? @"win" : [raw isEqual:@"win"] ? @"loss" : @"unknown";
    NSMutableDictionary *item = [@{@"day":[row objectForKey:@"day"], @"hour":[row objectForKey:@"hour"],
        @"time":[row objectForKey:@"recorded_at_ms"], @"result":result} mutableCopy];
    for (NSString *key in @[@"display_name", @"hero_name", @"rank"])
        if (Text([visitor objectForKey:key])) [item setObject:[visitor objectForKey:key] forKey:key];
    for (NSString *key in @[@"level", @"prestige", @"victories"])
        if (Number([local objectForKey:key])) [item setObject:[local objectForKey:key] forKey:key];
    if (Number([visitor objectForKey:@"rating"])) [item setObject:[visitor objectForKey:@"rating"] forKey:@"rating"];
    if (Text([local objectForKey:@"hero_name"])) [item setObject:[local objectForKey:@"hero_name"] forKey:@"hero"];
    for (NSString *key in @[@"display_name",@"hero_name",@"hero",@"rank"]) {
        NSString *value = [item objectForKey:key];
        if ([value isEqual:account] || [value isEqual:[visitor objectForKey:@"account_id"]])
            [item removeObjectForKey:key];
    }
    return item;
}

// Treat the file as untrusted. Only the projected summary fields may cross WebKit.
static BOOL ValidState(NSDictionary *state, NSString *scope) {
    if (![state isKindOfClass:NSDictionary.class] || ![[state objectForKey:@"scope"] isEqual:scope]) return NO;
    NSArray *rows = [state objectForKey:@"ghosts"] ?: @[];
    if (![rows isKindOfClass:NSArray.class] || rows.count > 200) return NO;
    NSArray *numbers = @[@"day", @"hour", @"time", @"level", @"prestige", @"victories", @"rating"];
    NSArray *strings = @[@"display_name", @"hero_name", @"rank", @"hero", @"result"];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || !Number([row objectForKey:@"time"]) ||
            !Number([row objectForKey:@"day"]) || !Number([row objectForKey:@"hour"]) ||
            ![@[@"win",@"loss",@"unknown"] containsObject:[row objectForKey:@"result"]]) return NO;
        for (NSString *key in row) {
            id value = [row objectForKey:key];
            if ([numbers containsObject:key] ? !Number(value) : ![strings containsObject:key] || !Text(value))
                return NO;
        }
    }
    NSDictionary *jobs = [state objectForKey:@"jobs"] ?: @{};
    if (![jobs isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in jobs) {
        NSDictionary *job = [jobs objectForKey:key];
        if (!Identifier(key) || ![job isKindOfClass:NSDictionary.class] ||
            !BundleID([job objectForKey:@"bundle_id"])) return NO;
        id status = [job objectForKey:@"status"];
        if ([status isEqual:@"pending"]) {
            if (!Number([job objectForKey:@"due"]) || !Number([job objectForKey:@"attempt"])) return NO;
        } else if (![status isEqual:@"done"] && ![status isEqual:@"failed"]) return NO;
    }
    return YES;
}

@implementation BPPHistoryServices
- (instancetype)initWithVault:(id<BPPHistoryVault>)vault path:(NSString *)path {
    if ((self = [super init])) {
        _vault = vault;
        _path = [path copy];
        NSDictionary *saved = [vault session];
        if ([saved isKindOfClass:NSDictionary.class] && Text([saved objectForKey:@"scope"]) &&
            Identifier([saved objectForKey:@"account"]) && Text([saved objectForKey:@"grant"]))
            _session = [saved copy];
        NSData *data = _session ? [NSData dataWithContentsOfFile:path] : nil;
        id state = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (ValidState(state, [_session objectForKey:@"scope"])) _state = [state copy];
    }
    return self;
}
- (NSString *)hintPath {
    return [_path stringByAppendingFormat:@".linked.%@", [_session objectForKey:@"scope"]];
}
- (void)updateAccount:(NSString *)account {
    if (_vault) return;
    if ([account isEqual:[_session objectForKey:@"account"]]) return;
    if (!Identifier(account)) account = nil;
    if (!account && !_session) return;
    [self cancel];
    _state = nil;
    _session = nil;
    _linked = _pullError = NO;
    if (!account) {
        [NSFileManager.defaultManager removeItemAtPath:_path error:NULL];
        return;
    }
    NSString *scope = AccountScope(account);
    _session = [@{@"account":[account copy], @"scope":scope} copy];
    _linked = [[NSString stringWithContentsOfFile:self.hintPath encoding:NSUTF8StringEncoding error:NULL] isEqual:@"1"];
    NSData *data = [NSData dataWithContentsOfFile:_path];
    id state = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (ValidState(state,scope)) _state = [state copy];
    else if (data) [NSFileManager.defaultManager removeItemAtPath:_path error:NULL];
}
- (BOOL)canLink {
    return !_vault && _session && [self uploadChoice];
}
- (BOOL)uploadChoice {
    return [[NSString stringWithContentsOfFile:[_path stringByAppendingString:@".choice"]
        encoding:NSUTF8StringEncoding error:NULL] isEqual:@"1"];
}
- (BOOL)markBazaarDbLinked {
    if (![self canLink] || _link || ![@"1" writeToFile:self.hintPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]) return NO;
    _linked = YES;
    return YES;
}
- (NSURLRequest *)bazaarDbRedeemRequestWithCode:(NSString *)code account:(NSString *)account {
    if (![self canLink] || ![account isEqual:[_session objectForKey:@"account"]] ||
        ![code isKindOfClass:NSString.class]) return nil;
    code = [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!code.length || code.length > 64) return nil;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://bazaardb.gg/api/profile/link/redeem"]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    req.HTTPShouldHandleCookies = NO;
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"BazaarPlusPlus-iOS/1 (BazaarDbLink)" forHTTPHeaderField:@"User-Agent"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"code":code,@"account_id":account} options:0 error:NULL];
    return req.HTTPBody ? req : nil;
}
- (NSString *)beginBazaarDbLink {
    if (_link || ![self canLink]) return nil;
    _link = [NSUUID.UUID.UUIDString copy];
    return _link;
}
- (NSString *)finishBazaarDbLink:(NSString *)ticket status:(NSInteger)status transportError:(BOOL)error {
    if (![_link isEqual:ticket]) return nil;
    _link = nil;
    if (error) return @"offline";
    if (status == 200) return [self markBazaarDbLinked] ? @"linked" : @"offline";
    if (status == 409) return @"already_linked";
    if (status == 400 || status == 404 || status == 422) return @"invalid_or_expired";
    if (status == 429 || (status >= 500 && status < 600)) return @"server_error";
    return @"offline";
}
- (NSDictionary *)panel:(NSDictionary *)request {
    return [self panel:request uploadQueue:nil];
}
// Only the native history owner can supply the live V6 queue.
- (NSDictionary *)panel:(NSDictionary *)request uploadQueue:(NSDictionary *)queue {
    id action = [request objectForKey:@"action"];
    if ([action isEqual:@"ghosts"]) {
        NSNumber *offset = [request objectForKey:@"offset"];
        if (!Number(offset)) return nil;
        NSMutableDictionary *page = [[self ghostsAtOffset:offset.unsignedIntegerValue] mutableCopy];
        [page setObject:@([self hasSession] && !_login) forKey:@"available"];
        [page setObject:@(_session != nil) forKey:@"signedIn"];
        [page setObject:@(_pull != nil) forKey:@"syncing"];
        [page setObject:@(_pullError) forKey:@"error"];
        return page;
    }
    NSString *choice = [_path stringByAppendingString:@".choice"];
    if ([action isEqual:@"uploadChoice"]) {
        id enabled = [request objectForKey:@"enabled"];
        if (![enabled isKindOfClass:NSNumber.class] || ![@[@(YES), @(NO)] containsObject:enabled]) return nil;
        if (![enabled boolValue] && _session && ![self allowUploads:NO]) return nil;
        NSString *value = [enabled boolValue] ? @"1" : @"0";
        if (![value writeToFile:choice atomically:YES encoding:NSUTF8StringEncoding error:NULL]) return nil;
        if (![enabled boolValue]) _link = nil;
    } else if ([action isEqual:@"bazaarDbMarkLinked"]) {
        if (![self markBazaarDbLinked]) return nil;
    } else if (![action isEqual:@"services"]) return nil;
    if (_vault) queue = nil;
    return @{@"enabled":@([self uploadChoice]), @"available":@(queue != nil), @"queue":queue ?: [self uploadStatus],
        @"uploadAvailable":@(queue != nil), @"signedIn":@(_session != nil), @"bazaarDbLinked":@(_linked),
        @"bazaarDbLinking":@(_link != nil)};
}
- (BOOL)hasSession { return _session != nil; }
- (void)clearGhostToken { _ghostToken = nil; _ghostTokenExpiresAtMs = 0; }
- (void)cancel {
    _login = _pull = _link = nil;
    _pullError = NO;
    _sending = nil;
    [self clearGhostToken];
    _ghostCooldownUntil = 0;
}
- (BOOL)isPullActive:(NSString *)ticket { return ticket && [_pull isEqual:ticket]; }
- (NSString *)ghostTokenAt:(NSInteger)now {
    if (!_session || _login || !_ghostToken.length) return nil;
    return _ghostTokenExpiresAtMs > (int64_t)now * 1000 + 120000 ? _ghostToken : nil;
}
- (void)noteGhostRateLimitAt:(NSInteger)now retryAfter:(NSInteger)seconds {
    if (!_session || _login) return;
    NSInteger delay = seconds > 0 ? MIN(seconds, 3600) : 60;
    NSInteger until = now + delay;
    if (until > _ghostCooldownUntil) _ghostCooldownUntil = until;
}
- (NSURLRequest *)ghostSessionRequest:(NSString *)ticket gameToken:(NSString *)token
                             platform:(NSString *)platform flavor:(NSString *)flavor {
    return [self ghostSessionRequest:ticket gameToken:token platform:platform flavor:flavor authProvider:nil];
}
- (NSURLRequest *)ghostSessionRequest:(NSString *)ticket gameToken:(NSString *)token
                             platform:(NSString *)platform flavor:(NSString *)flavor authProvider:(NSString *)authProvider {
    NSString *account = [_session objectForKey:@"account"];
    NSString *cleanToken = Trimmed(token), *cleanPlatform = Trimmed(platform), *cleanFlavor = Trimmed(flavor);
    BOOL sdk = [authProvider isEqual:@"sdk"];
    if (![_pull isEqual:ticket] || !Identifier(account) || !SafeGameToken(cleanToken) ||
        (!sdk && (authProvider || !SafeHeaderToken(cleanPlatform) || !SafeHeaderToken(cleanFlavor)))) return nil;
    NSMutableURLRequest *request = V6Request(@"/ghost-battles/session");
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 15;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"BazaarPlusPlus-iOS/1" forHTTPHeaderField:@"User-Agent"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:sdk ? @{
        @"game_token": cleanToken, @"game_account_id": account, @"auth_provider": @"sdk"
    } : @{
        @"game_token": cleanToken, @"game_account_id": account,
        @"platform": cleanPlatform, @"flavor": cleanFlavor,
    } options:0 error:NULL];
    return request.HTTPBody ? request : nil;
}
- (BOOL)acceptGhostSession:(NSString *)ticket response:(NSDictionary *)response at:(NSInteger)now {
    if (![_pull isEqual:ticket] || ![response isKindOfClass:NSDictionary.class]) return NO;
    id token = [response objectForKey:@"session_token"];
    id account = [response objectForKey:@"account_id"];
    id expires = [response objectForKey:@"expires_at_ms"];
    if (!SafeGhostSessionToken(token) || ![account isEqual:[_session objectForKey:@"account"]] ||
        !Number(expires) || [expires longLongValue] <= (int64_t)now * 1000) return NO;
    _ghostToken = [(NSString *)token copy];
    _ghostTokenExpiresAtMs = [expires longLongValue];
    return YES;
}
- (NSString *)beginLogin {
    if (!_vault || _login) return nil;
    [self cancel];
    _login = [NSUUID.UUID.UUIDString copy];
    return _login;
}
- (BOOL)replace:(NSDictionary *)session {
    [self cancel];
    if (![_vault replaceSession:session]) return NO;
    _session = [session copy];
    _state = nil;
    [NSFileManager.defaultManager removeItemAtPath:_path error:NULL];
    return YES;
}
- (BOOL)completeLogin:(NSString *)ticket account:(NSString *)account grant:(NSString *)grant {
    if (![_login isEqual:ticket]) return NO;
    _login = nil;
    if (!Identifier(account) || !Text(grant)) return NO;
    return [self replace:@{@"account":account, @"grant":grant, @"scope":NSUUID.UUID.UUIDString}];
}
- (BOOL)forgetSession { return [self replace:nil]; }

// A new vault scope invalidates the previous file even after a crash before removal.
- (BOOL)save:(NSDictionary *)changes {
    if (!_session || _login) return NO;
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:_state ?: @{}];
    [next setObject:[_session objectForKey:@"scope"] forKey:@"scope"];
    [next addEntriesFromDictionary:changes];
    NSData *data = [NSJSONSerialization dataWithJSONObject:next options:0 error:NULL];
    if (![data writeToFile:_path atomically:YES]) return NO;
    _state = [next copy];
    return YES;
}
- (NSString *)beginPullAt:(NSInteger)now {
    return [self beginPullAt:now refresh:NO];
}
- (NSString *)beginPullAt:(NSInteger)now refresh:(BOOL)refresh {
    NSNumber *last = [_state objectForKey:@"sync"];
    if (!_session || _login || _pull) return nil;
    if (now < _ghostCooldownUntil) {
        _pullError = YES;
        return nil;
    }
    if (!refresh && Number(last) && now >= last.integerValue && now - last.integerValue < 300) return nil;
    _pullError = NO;
    _pull = [NSUUID.UUID.UUIDString copy];
    return _pull;
}
- (BOOL)finishPull:(NSString *)ticket response:(NSDictionary *)response at:(NSInteger)now {
    if (![_pull isEqual:ticket]) return NO;
    _pull = nil;
    _pullError = YES;
    if (![response isKindOfClass:NSDictionary.class]) return NO;
    NSArray *rows = [response objectForKey:@"battles"];
    if (![rows isKindOfClass:NSArray.class] || rows.count > 200) return NO;
    NSMutableDictionary *unique = [NSMutableDictionary dictionary];
    for (NSDictionary *row in rows) {
        NSDictionary *item = Ghost(row, [_session objectForKey:@"account"]);
        if (item) [unique setObject:item forKey:[row objectForKey:@"battle_id"]];
    }
    if (rows.count && !unique.count) return NO;
    NSArray *items = [unique.allValues sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"time" ascending:NO]]];
    _pullError = ![self save:@{@"ghosts":items, @"sync":@(now)}];
    return !_pullError;
}
- (NSDictionary *)ghostsAtOffset:(NSUInteger)offset {
    NSArray *items = [_state objectForKey:@"ghosts"];
    if (![items isKindOfClass:NSArray.class] || _login) items = @[];
    offset = MIN(offset, items.count);
    return @{@"total":@(items.count), @"rows":[items subarrayWithRange:
        NSMakeRange(offset, MIN(6u, items.count - offset))]};
}

- (NSDictionary *)uploadStatus {
    NSUInteger pending = 0, failed = 0, done = 0;
    for (NSDictionary *job in [[_state objectForKey:@"jobs"] allValues]) {
        NSString *state = [job objectForKey:@"status"];
        if ([state isEqual:@"pending"]) pending++;
        else if ([state isEqual:@"done"]) done++;
        else failed++;
    }
    return @{@"pending":@(pending), @"failed":@(failed), @"done":@(done), @"sending":@(_sending != nil)};
}
- (BOOL)allowUploads:(BOOL)enabled {
    if (enabled) return _vault && [self save:@{@"enabled":@(YES)}];
    _sending = nil;
    NSMutableDictionary *done = [NSMutableDictionary dictionary];
    NSDictionary *jobs = [_state objectForKey:@"jobs"];
    for (NSString *key in jobs) {
        NSDictionary *job = [jobs objectForKey:key];
        if ([[job objectForKey:@"status"] isEqual:@"done"]) [done setObject:job forKey:key];
    }
    return [self save:@{@"enabled":@(NO), @"jobs":done}];
}
- (BOOL)saveJob:(NSDictionary *)job run:(NSString *)run {
    NSMutableDictionary *jobs = [NSMutableDictionary dictionaryWithDictionary:[_state objectForKey:@"jobs"] ?: @{}];
    [jobs setObject:job forKey:run];
    return [self save:@{@"jobs":jobs}];
}
- (BOOL)enqueueSealed:(NSDictionary *)manifest {
    if (![manifest isKindOfClass:NSDictionary.class] || ![[_state objectForKey:@"enabled"] isEqual:@(YES)]) return NO;
    NSDictionary *run = [manifest objectForKey:@"run"], *image = [manifest objectForKey:@"screenshot"];
    if (![run isKindOfClass:NSDictionary.class] || ![image isKindOfClass:NSDictionary.class] ||
        ![@[@"image/jpeg", @"image/webp"] containsObject:[image objectForKey:@"content_type"]] ||
        ![[run objectForKey:@"player_account_id"] isEqual:[_session objectForKey:@"account"]]) return NO;
    NSString *key = [run objectForKey:@"run_id"], *bundle = [manifest objectForKey:@"bundle_id"];
    NSDictionary *jobs = [_state objectForKey:@"jobs"];
    if (!Identifier(key) || !BundleID(bundle) || [jobs objectForKey:key]) return NO;
    for (NSDictionary *existing in jobs.allValues)
        if ([[existing objectForKey:@"bundle_id"] isEqual:bundle]) return NO;
    return [self saveJob:@{@"bundle_id":bundle, @"status":@"pending", @"due":@0, @"attempt":@0} run:key];
}
- (NSDictionary *)nextUploadAt:(NSInteger)now {
    if (!_vault || _sending || _login || ![[_state objectForKey:@"enabled"] isEqual:@(YES)]) return nil;
    NSDictionary *jobs = [_state objectForKey:@"jobs"];
    for (NSString *key in jobs) {
        NSDictionary *job = [jobs objectForKey:key];
        if (![[job objectForKey:@"status"] isEqual:@"pending"] || [[job objectForKey:@"due"] integerValue] > now)
            continue;
        // Keep pending on disk until a matching receipt, including across process death.
        _sending = [@{@"run_id":key, @"bundle_id":[job objectForKey:@"bundle_id"],
                      @"ticket":NSUUID.UUID.UUIDString} copy];
        return _sending;
    }
    return nil;
}
- (NSURLRequest *)ghostRequest:(NSString *)ticket {
    NSString *account = [_session objectForKey:@"account"];
    if (![_pull isEqual:ticket] || !Identifier(account)) return nil;
    NSString *escaped = [account stringByReplacingOccurrencesOfString:@":" withString:@"%3A"];
    NSMutableURLRequest *request = V6Request([NSString stringWithFormat:@"/ghost-battles?player_account_id=%@&limit=200", escaped]);
    [request setValue:@"BazaarPlusPlus-iOS/1" forHTTPHeaderField:@"User-Agent"];
    if (_ghostToken.length)
        [request setValue:[@"Bearer " stringByAppendingString:_ghostToken] forHTTPHeaderField:@"Authorization"];
    return request;
}
- (NSURLRequest *)uploadRequest:(NSDictionary *)job length:(NSUInteger)length digest:(NSString *)digest {
    if (![_sending isEqual:job] || length <= 16 || length > 8388607 ||
        !Matches(digest, @"sha-256=:[A-Za-z0-9+/]{43}=:")) return nil;
    NSMutableURLRequest *request = V6Request(@"/bundles");
    request.HTTPMethod = @"POST";
    [request setValue:@"application/x-bpp-bundle-v6" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@(length).stringValue forHTTPHeaderField:@"Content-Length"];
    [request setValue:digest forHTTPHeaderField:@"Content-Digest"];
    return request;
}
- (BOOL)finishUpload:(NSDictionary *)job status:(NSInteger)status receipt:(NSDictionary *)receipt
                  at:(NSInteger)now retryAfter:(NSInteger)seconds {
    if (![_sending isEqual:job]) return NO;
    _sending = nil;
    NSString *key = [job objectForKey:@"run_id"], *bundle = [job objectForKey:@"bundle_id"];
    if (![receipt isKindOfClass:NSDictionary.class]) receipt = nil;
    id outcome = [receipt objectForKey:@"outcome"], error = [receipt objectForKey:@"error"];
    id code = [error isKindOfClass:NSDictionary.class] ? [error objectForKey:@"code"] : nil;
    BOOL accepted = ((status == 201 && [outcome isEqual:@"stored"]) ||
                     (status == 200 && [outcome isEqual:@"duplicate"])) &&
        [[receipt objectForKey:@"run_id"] isEqual:key] && [[receipt objectForKey:@"bundle_id"] isEqual:bundle];
    if (accepted || (status == 409 && [code isEqual:@"run_already_bundled"]))
        return [self saveJob:@{@"bundle_id":bundle, @"status":@"done"} run:key];
    if ((status == 409 && [code isEqual:@"bundle_id_conflict"]) ||
        [@[@400,@401,@403,@411,@413,@415,@422] containsObject:@(status)])
        return [self saveJob:@{@"bundle_id":bundle, @"status":@"failed"} run:key];
    NSDictionary *old = [[_state objectForKey:@"jobs"] objectForKey:key];
    NSInteger attempt = MIN(8, [[old objectForKey:@"attempt"] integerValue] + 1);
    NSInteger delay = MAX(MIN(seconds, 86400), MIN(3600, 15 << attempt));
    return [self saveJob:@{@"bundle_id":bundle, @"status":@"pending", @"due":@(now + delay),
                           @"attempt":@(attempt)} run:key];
}
@end
