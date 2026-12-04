#import <Foundation/Foundation.h>

@interface GameCatalog : NSObject
// Returns nil while the game's cache is absent, unreadable, or being replaced.
- (NSData *)snapshotAfterRevision:(NSString *)revision currentRevision:(NSString **)currentRevision;
@end
