#import <Foundation/Foundation.h>
#include <sqlite3.h>

@class GameFrameSnapshot;
void BPPHistoryTick(GameFrameSnapshot *frame);
void BPPHistoryRequest(NSDictionary *request, BOOL (^sourceOpen)(void), void (^reply)(id, NSString *));

void BPPHistoryProbeRequest(NSString *action, void (^reply)(id, NSString *));
// Replay payload I/O shares the same serial owner as history mutations.
dispatch_queue_t BPPHistoryQueue(void);
sqlite3 *BPPHistoryDatabase(void);
void BPPHistorySyncAccount(void);
// History queue only. No account, identifiers or request data.
NSDictionary *BPPDiagnosticHistoryCounts(void);
