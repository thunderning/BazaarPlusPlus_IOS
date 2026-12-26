#import <Foundation/Foundation.h>

BOOL BPPCatalogArtworkIsBusy(void);

@interface CatalogArtwork : NSObject
// Called by the loopback server off the main thread.
- (NSData *)imageForKey:(NSString *)artKey skill:(BOOL)skill revision:(NSString *)revision;
@end
