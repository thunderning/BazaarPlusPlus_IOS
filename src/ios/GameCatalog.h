#import <Foundation/Foundation.h>

@interface GameCatalog : NSObject
// Returns nil while the game's cache is absent, unreadable, or being replaced.
- (NSData *)snapshotAfterRevision:(NSString *)revision currentRevision:(NSString **)currentRevision;
- (NSData *)encountersAfterRevision:(NSString *)revision currentRevision:(NSString **)currentRevision;
- (NSString *)artKeyForCard:(NSString *)cardID revision:(NSString *)revision skill:(BOOL *)skill;
- (void)purgeCachedSnapshots;
@end
