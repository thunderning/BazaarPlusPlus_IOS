#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>

// Version 1 is an ordered projection, never accepted as a playable CombatSim.
enum { BPPDeath = 10, BPPHealth = 16, BPPMaxEvents = 32768, BPPMaxFrames = 16384 };
typedef struct {
    uint16_t frame;
    uint8_t kind, flags; // opponent, critical, reduced
    int32_t amount;
} BPPTraceEvent;

BOOL BPPTraceSave(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                  unsigned frames, BOOL won, NSData *events);
NSData *BPPTraceLoad(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames);
// Explicit diagnostics only. No event payload or identifiers cross the bridge.
NSArray *BPPTraceRecent(sqlite3 *db);
