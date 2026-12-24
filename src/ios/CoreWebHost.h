#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const BPPWebHostDidResetNotification;

@interface CoreWebHost : NSObject
+ (instancetype)sharedHost;
@property(nonatomic, readonly) BOOL isAnyPanelVisible;
@property(nonatomic, readonly, nullable) WKWebView *encounterWebView;
@property(nonatomic, copy, nullable) void (^onPanelVisibilityChanged)(void);

- (void)attachWindow:(nullable UIWindow *)window;
- (void)setInRun:(BOOL)inRun;
- (void)ensureHostForRun;
- (void)openCatalog;
- (void)openHistory;
- (void)openHistoryAfterReplay:(NSDictionary *)focus;
- (void)openTenWinWithRun:(nullable NSDictionary *)run;
- (void)beginReplayCover;
- (void)endReplayCover;
- (void)closeAll;
- (void)reportEncounterBridgeErrorForWebView:(nullable WKWebView *)webView;
@end

NS_ASSUME_NONNULL_END
