#import <Foundation/Foundation.h>

@interface CatalogArtwork : NSObject
// Called by the loopback server off the main thread.
- (NSData *)imageForKey:(NSString *)artKey skill:(BOOL)skill revision:(NSString *)revision;
@end
