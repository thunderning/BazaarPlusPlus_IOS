#import <WebKit/WebKit.h>

@interface CatalogServer : NSObject <WKURLSchemeHandler>
- (instancetype)initWithDirectory:(NSString *)directory;
@property(nonatomic, readonly) NSURL *pageURL;
@end
