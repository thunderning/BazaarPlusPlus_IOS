#import <Foundation/Foundation.h>

// Native only. The website cookie and game credentials are never plugin grants.
@protocol BPPHistoryVault <NSObject>
- (NSDictionary *)session;
- (BOOL)replaceSession:(NSDictionary *)value;
@end

#ifdef __APPLE__
@interface BPPHistoryKeychain : NSObject <BPPHistoryVault>
@end
#endif

// Call only on HistoryQueue. Login completion is reserved for a supported
// native provider. No WebKit command can supply an account, grant or ticket.
@interface BPPHistoryServices : NSObject {
    id<BPPHistoryVault> _vault;
    NSString *_path, *_login, *_pull;
    NSDictionary *_sending;
    NSDictionary *_session, *_state;
}
- (instancetype)initWithVault:(id<BPPHistoryVault>)vault path:(NSString *)path;
- (NSDictionary *)panel:(NSDictionary *)request;
- (BOOL)hasSession;
- (NSString *)beginLogin;
- (BOOL)completeLogin:(NSString *)ticket account:(NSString *)account grant:(NSString *)grant;
- (void)cancel;
- (BOOL)forgetSession;
// Times for scheduling are Unix seconds. V6 battle timestamps remain milliseconds.
- (NSString *)beginPullAt:(NSInteger)now;
- (BOOL)finishPull:(NSString *)ticket response:(NSDictionary *)response at:(NSInteger)now;
- (NSDictionary *)ghostsAtOffset:(NSUInteger)offset;

// Native queue for previously validated, sealed ranked V6 bundles only.
// A job identifies immutable local bytes. It is never an HTTP payload.
- (NSDictionary *)uploadStatus;
- (BOOL)allowUploads:(BOOL)enabled;
- (BOOL)enqueueSealed:(NSDictionary *)manifest;
- (NSDictionary *)nextUploadAt:(NSInteger)now;
// Build headers only for offline contract tests. No transport is installed.
- (NSURLRequest *)ghostRequest:(NSString *)ticket;
- (NSURLRequest *)uploadRequest:(NSDictionary *)job length:(NSUInteger)length digest:(NSString *)digest;
- (BOOL)finishUpload:(NSDictionary *)job status:(NSInteger)status receipt:(NSDictionary *)receipt
                  at:(NSInteger)now retryAfter:(NSInteger)seconds;
@end
