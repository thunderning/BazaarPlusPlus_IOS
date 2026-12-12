#import <Foundation/Foundation.h>
#include <sqlite3.h>

// One archive per serial history connection. A refreshing list request starts a new view.
@interface BPPHistoryArchive : NSObject {
    NSOrderedSet<NSString *> *_heroes;
}
- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db;
- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db currentRun:(NSString *)current;
@end
