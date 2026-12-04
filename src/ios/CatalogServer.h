#import <Foundation/Foundation.h>

@interface CatalogServer : NSObject
- (instancetype)initWithDirectory:(NSString *)directory;
@property(nonatomic, readonly) NSURL *pageURL;
@end
