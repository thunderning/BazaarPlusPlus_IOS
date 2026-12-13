#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>

// The trace is an ordered projection, never accepted as a playable CombatSim.
enum { BPPEffect = 8, BPPDeath = 10, BPPHealth = 16, BPPMaxEvents = 32768, BPPMaxFrames = 16384 };
typedef struct {
    uint16_t frame;
    uint8_t kind, flags; // health bits: opponent, critical, reduced
    int32_t amount;
} BPPTraceEvent;

BOOL BPPTraceSave(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                  unsigned frames, BOOL won, NSData *events);
NSData *BPPTraceLoad(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames);
// v2 effect: flags is an action code. Low/high half words of amount identify
// source and target. 0 unknown, 1..255 card alias, +256/+512 for spawn side,
// 1025/1026 for player targets. No raw instance identifiers leave projection.
// CurrentValue rows. Player flags = 2*attribute+side. Card flags = alias
// (low byte only), and the event code identifies the attribute.
enum { BPPPlayerValue = 17, BPPPlayerFields = 7, BPPCardValue = 18, BPPCardFields = 5 };
enum { BPPActionCount = 18, BPPPlayerTarget = 1025 };
// On failure issue distinguishes missing/expired selection, invalid data, version and read failure.
NSDictionary *BPPTraceInspect(sqlite3 *db, NSString *run, NSString *battle, NSString **issue);
NSArray *BPPTraceRecent(sqlite3 *db);
