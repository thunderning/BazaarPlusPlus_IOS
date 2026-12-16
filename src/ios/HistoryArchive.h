#import <Foundation/Foundation.h>
#import "HistoryStore.h"

// One archive per serial history connection. A refreshing list request starts a new view.
@interface BPPHistoryArchive : NSObject {
    NSOrderedSet<NSString *> *_heroes;
}
- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db;
- (NSDictionary *)page:(NSDictionary *)request database:(sqlite3 *)db currentRun:(NSString *)current;
@end

// Empty dictionary for a new link, nil on conflict or unreadable checkpoint.
NSDictionary *BPPHistoryRestore(sqlite3 *db, BPPHistoryLink *link, NSString *hero,
                                int day, int wins, int losses);

// Return only the known effects covered by this item's occupied sockets.
NSArray *BPPHistorySocketFlags(NSDictionary *effects, NSNumber *slot, NSString *size);

// Probe playback only. No schema setup, latest-row fallback or mid-combat sample.
NSDictionary *BPPHistoryReplayOpening(const char *path, NSString *run, NSString *battle);
