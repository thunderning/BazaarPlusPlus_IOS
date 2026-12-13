#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>

// The trace is an ordered projection, never accepted as a playable CombatSim.
enum { BPPCost = 1, BPPAura = 7, BPPEffect = 8, BPPTrigger = 9, BPPDeath = 10, BPPHealth = 16 };
enum { BPPMaxEvents = 32768, BPPMaxFrames = 16384 };
typedef struct {
    uint16_t frame;
    uint8_t kind, flags; // health bits: opponent, critical, reduced
    int32_t amount;
} BPPTraceEvent;

BOOL BPPTraceSave(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                  unsigned frames, BOOL won, NSData *events, NSDictionary *templates);
NSData *BPPTraceLoad(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames);
// v3 adds source-only codes (cost, aura, trigger) with the card in amount.
// v2 effect flags are compact indices. v3 uses 13334 EActionCommandType.
// Low/high half words of amount identify source and target.
// 0 unknown, 1..255 card alias, +256/+512 for recorded side,
// 1025/1026 for player targets. No raw instance identifiers leave projection.
// CurrentValue rows. Player flags = 2*attribute+side. Card flags = alias
// (low byte only), and the event code identifies the attribute.
enum { BPPPlayerValue = 17, BPPPlayerFields = 7, BPPCardValue = 18, BPPCardFields = 5 };
enum { BPPActionCount = 18, BPPActionCountV3 = 55, BPPPlayerTarget = 1025 };
// On failure issue distinguishes missing/expired selection, invalid data, version and read failure.
NSDictionary *BPPTraceInspect(sqlite3 *db, NSString *run, NSString *battle, NSString **issue);
NSArray *BPPTraceRecent(sqlite3 *db);
