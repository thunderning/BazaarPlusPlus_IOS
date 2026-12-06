#import <WebKit/WebKit.h>

@interface CatalogServer : NSObject <WKURLSchemeHandler>
- (instancetype)initWithDirectory:(NSString *)directory;
- (void)saveTenWinCorpus:(NSString *)corpus;
@property(nonatomic, readonly) NSURL *pageURL;
@end
