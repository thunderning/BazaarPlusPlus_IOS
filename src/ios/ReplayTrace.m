#import "ReplayTrace.h"
#include <string.h>
#ifdef __APPLE__
#import <CommonCrypto/CommonDigest.h>
#else
extern unsigned char *SHA256(const unsigned char *, size_t, unsigned char *);
#endif

// Little endian, fixed-width, SHA-256 over header + records. Only local UUIDs.
typedef struct {
    int64_t time;
    uint32_t version, build, frames, won;
    char run[36], battle[36];
} TraceHeader;
_Static_assert(sizeof(TraceHeader)==96 && sizeof(BPPTraceEvent)==8, "trace layout");

static BOOL Digest(NSData *data, unsigned char out[32]) {
#ifdef __APPLE__
    return CC_SHA256(data.bytes, (CC_LONG)data.length, out) != NULL;
#else
    return SHA256(data.bytes, data.length, out) != NULL;
#endif
}

static BOOL Identifier(NSString *s) {
    return [s isKindOfClass:NSString.class] && s.length == 36 && [[NSUUID alloc] initWithUUIDString:s]
        && strlen(s.UTF8String) == 36;
}

static BOOL Valid(NSData *events, unsigned frames, BOOL won) {
    if (!frames || frames > BPPMaxFrames || events.length % sizeof(BPPTraceEvent) ||
        events.length > BPPMaxEvents * sizeof(BPPTraceEvent)) return NO;
    const BPPTraceEvent *rows = events.bytes;
    unsigned deaths = 0;
    for (NSUInteger i=0; i<events.length/sizeof(*rows); i++) {
        BPPTraceEvent e = rows[i];
        if (e.frame >= frames || (i && rows[i-1].frame > e.frame) || !e.kind || e.kind > BPPHealth) return NO;
        if (e.kind == BPPHealth) {
            if (e.flags > 7) return NO;
        } else if (e.kind == BPPDeath) {
            if (e.flags != won || e.amount) return NO;
            deaths++;
        } else if (e.flags || e.amount) return NO;
    }
    return deaths == 1;
}

BOOL BPPTraceSave(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                  unsigned frames, BOOL won, NSData *events) {
    if (!db || !Identifier(run) || !Identifier(battle) || time <= 0 || !Valid(events,frames,won)) return NO;
    TraceHeader h = {.version=1, .build=13334, .frames=frames, .time=time, .won=won};
    memcpy(h.run,run.UTF8String,36);
    memcpy(h.battle,battle.UTF8String,36);
    NSMutableData *blob = [NSMutableData dataWithBytes:&h length:sizeof h];
    [blob appendData:events];
    unsigned char digest[32];
    if (!Digest(blob,digest)) return NO;
    [blob appendBytes:digest length:sizeof digest];
    sqlite3_stmt *s = NULL;
    BOOL ok = sqlite3_prepare_v2(db,"INSERT INTO replay_trace(run,battle,payload) "
        "SELECT id,?,? FROM runs_v2 WHERE id=?", -1,&s,NULL)==SQLITE_OK &&
        sqlite3_bind_text(s,1,battle.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_bind_blob(s,2,blob.bytes,(int)blob.length,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_bind_text(s,3,run.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_step(s)==SQLITE_DONE && sqlite3_changes(db)==1;
    return sqlite3_finalize(s)==SQLITE_OK && ok;
}

NSData *BPPTraceLoad(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames) {
    if (!db || !Identifier(run) || !Identifier(battle) || time <= 0) return nil;
    sqlite3_stmt *s = NULL;
    NSData *blob = nil;
    if (sqlite3_prepare_v2(db,"SELECT payload FROM replay_trace WHERE run=? AND battle=? "
        "AND typeof(payload)='blob' AND length(payload) BETWEEN 136 AND 262272",-1,&s,NULL)==SQLITE_OK &&
        sqlite3_bind_text(s,1,run.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_bind_text(s,2,battle.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK && sqlite3_step(s)==SQLITE_ROW) {
        const void *p = sqlite3_column_blob(s,0);
        if (p) blob = [NSData dataWithBytes:p length:sqlite3_column_bytes(s,0)];
        if (sqlite3_step(s)!=SQLITE_DONE) blob = nil;
    }
    TraceHeader h;
    unsigned char digest[32];
    if (sqlite3_finalize(s)!=SQLITE_OK || blob.length <= sizeof h + sizeof digest) return nil;
    NSUInteger size = blob.length - sizeof digest;
    memcpy(&h,blob.bytes,sizeof h);
    if (h.version!=1 || h.build!=13334 || h.time!=time || h.won!=won ||
        memcmp(h.run,run.UTF8String,36) || memcmp(h.battle,battle.UTF8String,36) ||
        !Digest([blob subdataWithRange:NSMakeRange(0,size)],digest) ||
        memcmp((const uint8_t *)blob.bytes+size,digest,sizeof digest)) return nil;
    NSData *events = [blob subdataWithRange:NSMakeRange(sizeof h,size-sizeof h)];
    if (!Valid(events,h.frames,won)) return nil;
    if (frames) *frames = h.frames;
    return events;
}
