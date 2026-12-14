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

static BOOL CardCode(unsigned code) {
    return !code || (code < 768 && (code & 255));
}

// v3 adds a bounded table of per-battle aliases and public template GUIDs.
// Never persist the instance strings used for the in-memory join.
typedef struct { uint32_t code; unsigned char guid[16]; } TemplateEntry;
_Static_assert(sizeof(TemplateEntry)==20, "template layout");

static BOOL Remember(unsigned *codes, unsigned code) {
    if (!CardCode(code)) return NO;
    unsigned alias = code & 255;
    if (codes[alias]>255 && codes[alias]!=code) return NO;
    codes[alias] = code;
    return YES;
}

static BOOL Valid(NSData *events, unsigned frames, BOOL won, unsigned version, NSDictionary *templates, NSString **issue) {
    if (issue) *issue = @"events";
    if (!frames || frames > BPPMaxFrames || events.length % sizeof(BPPTraceEvent) ||
        events.length > BPPMaxEvents * sizeof(BPPTraceEvent)) return NO;
    const BPPTraceEvent *rows = events.bytes;
    unsigned deaths = 0;
    unsigned codes[256] = {0};
    for (NSUInteger i=0; i<events.length/sizeof(*rows); i++) {
        BPPTraceEvent e = rows[i];
        if (e.frame >= frames || (i && rows[i-1].frame > e.frame) || !e.kind) return NO;
        if (e.kind>BPPHealth) {
            if (version<2 || e.kind>=BPPCardValue+BPPCardFields) return NO;
            if (e.kind==BPPPlayerValue ? e.flags>=2*BPPPlayerFields : !e.flags) return NO;
            if (e.kind>=BPPCardValue && !codes[e.flags]) codes[e.flags] = e.flags;
            continue;
        }
        if (e.kind == BPPHealth) {
            if (e.flags > 7) return NO;
        } else if (e.kind == BPPDeath) {
            if (e.flags != won || e.amount) return NO;
            deaths++;
        } else if (version>=2 && e.kind==BPPEffect) {
            unsigned target = (uint32_t)e.amount >> 16;
            if (e.flags>(version==2 ? BPPActionCount : BPPActionCountV3) || !Remember(codes,e.amount & 65535) ||
                (target!=BPPPlayerTarget && target!=BPPPlayerTarget+1 && !Remember(codes,target))) return NO;
        } else if (version==3 && (e.kind==BPPCost || e.kind==BPPAura || e.kind==BPPTrigger)) {
            if (e.flags || !Remember(codes,e.amount)) return NO;
        } else if (e.flags || e.amount) return NO;
    }
    if (issue) *issue = @"death";
    if (deaths!=1) return NO;
    if (issue) *issue = @"templates";
    BOOL bound[256] = {0};
    for (NSNumber *key in templates) {
        if (![key isKindOfClass:NSNumber.class]) return NO;
        unsigned code = key.unsignedIntValue, alias = code & 255;
        if (code<=255 || !CardCode(code) || ![key isEqual:@(code)] || bound[alias] ||
            !codes[alias] || (codes[alias]>255 && codes[alias]!=code)) return NO;
        bound[alias] = YES;
    }
    return YES;
}

BOOL BPPTraceSave(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                  unsigned frames, BOOL won, NSData *events, NSDictionary *templates) {
    unsigned version = templates ? 3 : 2;
    if (!db || !Identifier(run) || !Identifier(battle) || time <= 0 || templates.count>255 ||
        !Valid(events,frames,won,version,templates,NULL)) return NO;
    TraceHeader h = {.version=version, .build=13334, .frames=frames, .time=time, .won=won};
    memcpy(h.run,run.UTF8String,36);
    memcpy(h.battle,battle.UTF8String,36);
    NSMutableData *blob = [NSMutableData dataWithBytes:&h length:sizeof h];
    if (templates) {
        uint32_t count = (uint32_t)templates.count;
        [blob appendBytes:&count length:sizeof count];
        for (NSNumber *key in templates) {
            TemplateEntry entry = {.code=key.unsignedIntValue};
            NSString *identifier = [templates objectForKey:key];
            if (!Identifier(identifier)) return NO;
            [[[NSUUID alloc] initWithUUIDString:identifier] getUUIDBytes:entry.guid];
            if (!memcmp(entry.guid,(uint8_t[16]){0},16)) return NO;
            [blob appendBytes:&entry length:sizeof entry];
        }
    }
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

static NSData *Load(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames, unsigned *version, NSDictionary **templates, NSString **issue) {
    if (!db || !Identifier(run) || !Identifier(battle) || time <= 0) return nil;
    sqlite3_stmt *s = NULL;
    NSData *blob = nil;
    int rc = sqlite3_prepare_v2(db,"SELECT payload FROM replay_trace WHERE run=? AND battle=? "
        "AND typeof(payload)='blob' AND length(payload) BETWEEN 136 AND 267376",-1,&s,NULL);
    if (rc==SQLITE_OK) rc = sqlite3_bind_text(s,1,run.UTF8String,-1,SQLITE_TRANSIENT);
    if (rc==SQLITE_OK) rc = sqlite3_bind_text(s,2,battle.UTF8String,-1,SQLITE_TRANSIENT);
    if (rc==SQLITE_OK) rc = sqlite3_step(s);
    if (rc==SQLITE_ROW) {
        const void *p = sqlite3_column_blob(s,0);
        if (p) blob = [NSData dataWithBytes:p length:sqlite3_column_bytes(s,0)];
        rc = sqlite3_step(s);
    }
    if (sqlite3_finalize(s)!=SQLITE_OK || rc!=SQLITE_DONE) {
        if (issue && rc!=SQLITE_ROW) *issue = @"read";
        return nil;
    }
    if (issue) *issue = @"header";
    TraceHeader h;
    unsigned char digest[32];
    if (blob.length <= sizeof h + sizeof digest) return nil;
    NSUInteger size = blob.length - sizeof digest;
    memcpy(&h,blob.bytes,sizeof h);
    if (issue) *issue = @"digest";
    if (!Digest([blob subdataWithRange:NSMakeRange(0,size)],digest) ||
        memcmp((const uint8_t *)blob.bytes+size,digest,sizeof digest)) return nil;
    if (issue) *issue = @"row";
    if (h.time!=time || h.won!=won ||
        memcmp(h.run,run.UTF8String,36) || memcmp(h.battle,battle.UTF8String,36)) return nil;
    // Only diagnose a format mismatch after checking identity and checksum.
    if ((h.version<1 || h.version>3) || h.build!=13334) {
        if (issue) *issue = @"version";
        return nil;
    }
    NSUInteger offset = sizeof h;
    NSMutableDictionary *cards = nil;
    if (h.version==3) {
        if (issue) *issue = @"templates";
        uint32_t count;
        if (size-offset<sizeof count) return nil;
        memcpy(&count,(const uint8_t *)blob.bytes+offset,sizeof count);
        offset += sizeof count;
        if (count>255 || count*sizeof(TemplateEntry)>size-offset) return nil;
        cards = [NSMutableDictionary dictionary];
        for (unsigned i=0;i<count;i++) {
            TemplateEntry entry;
            memcpy(&entry,(const uint8_t *)blob.bytes+offset,sizeof entry);
            offset += sizeof entry;
            if ([cards objectForKey:@(entry.code)] || !memcmp(entry.guid,(uint8_t[16]){0},16)) return nil;
            NSString *identifier = [[NSUUID alloc] initWithUUIDBytes:entry.guid].UUIDString.lowercaseString;
            [cards setObject:identifier forKey:@(entry.code)];
        }
    }
    NSData *events = [blob subdataWithRange:NSMakeRange(offset,size-offset)];
    if (!Valid(events,h.frames,won,h.version,cards,issue)) return nil;
    if (templates) {
        NSMutableDictionary *output = [NSMutableDictionary dictionary];
        for (NSNumber *key in cards)
            [output setObject:[cards objectForKey:key] forKey:key.stringValue];
        *templates = [output copy];
    }
    if (version) *version = h.version;
    if (frames) *frames = h.frames;
    return events;
}

NSData *BPPTraceLoad(sqlite3 *db, NSString *run, NSString *battle, int64_t time,
                     BOOL won, unsigned *frames) {
    return Load(db,run,battle,time,won,frames,NULL,NULL,NULL);
}

// Read the most recent inserts on demand, even after a restart. Recheck the
// original battle before reporting anything from a trace. One serial reader.
static NSArray *Read(sqlite3 *db, NSString *selectedRun, NSString *selectedBattle, NSString **issue) {
    sqlite3_stmt *s = NULL;
    if (!db || sqlite3_prepare_v2(db,
        "SELECT t.run,t.battle,r.detail FROM replay_trace t JOIN runs_v2 r ON r.id=t.run "
        "WHERE length(t.run)=36 AND length(t.battle)=36 ORDER BY t.rowid DESC LIMIT 6",
        -1,&s,NULL)!=SQLITE_OK) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    if (issue) *issue = @"missing";
    int step;
    while ((step=sqlite3_step(s))==SQLITE_ROW) {
        @autoreleasepool {
            const char *owner = (const char *)sqlite3_column_text(s,0);
            const char *key = (const char *)sqlite3_column_text(s,1);
            if (!owner || !key || sqlite3_column_bytes(s,0)!=36 || sqlite3_column_bytes(s,1)!=36) continue;
            NSString *run = [NSString stringWithUTF8String:owner];
            NSString *battle = [NSString stringWithUTF8String:key];
            if (selectedRun && (![run isEqual:selectedRun] || ![battle isEqual:selectedBattle])) continue;
            if (issue) *issue = @"row";
            int bytes = sqlite3_column_bytes(s,2);
            if (bytes<=0 || bytes>16*1024*1024) continue;
            const void *raw = sqlite3_column_blob(s,2);
            if (!raw) continue;
            NSData *json = [NSData dataWithBytes:raw length:bytes];
            id body = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
            if (![body isKindOfClass:NSDictionary.class]) continue;
            NSArray *all = [body objectForKey:@"battles"];
            if (![all isKindOfClass:NSArray.class]) continue;
            NSDictionary *match = nil;
            for (id row in all) {
                if (![row isKindOfClass:NSDictionary.class] || ![battle isEqual:[row objectForKey:@"id"]]) continue;
                if (match) { match = nil; break; }
                match = row;
            }
            NSNumber *time = [match objectForKey:@"time"];
            NSString *result = [match objectForKey:@"result"];
            BOOL won = [result isEqual:@"win"];
            if ((!won && ![result isEqual:@"loss"]) || ![time isKindOfClass:NSNumber.class] ||
                ![time isEqual:@(time.longLongValue)] || time.longLongValue>8640000000000000LL) continue;
            unsigned count = 0, version = 0;
            NSDictionary *templates = nil;
            NSData *events = Load(db,run,battle,time.longLongValue,won,&count,&version,
                                  selectedRun ? &templates : NULL,issue);
            if (!events) continue;
            NSMutableDictionary *item = [@{@"time":time,@"frames":@(count),@"run":run,@"battle":battle,
                @"version":@(version),@"events":@(events.length/sizeof(BPPTraceEvent))} mutableCopy];
            if (selectedRun) [item setObject:[events base64EncodedStringWithOptions:0] forKey:@"records"];
            if (selectedRun && version==3) [item setObject:templates forKey:@"templates"];
            [rows addObject:[item copy]];
        }
    }
    return sqlite3_finalize(s)==SQLITE_OK && step==SQLITE_DONE ? [rows copy] : nil;
}

NSArray *BPPTraceRecent(sqlite3 *db) {
    return Read(db,nil,nil,NULL);
}

NSDictionary *BPPTraceInspect(sqlite3 *db, NSString *run, NSString *battle, NSString **issue) {
    if (issue) *issue = @"row";
    if (!Identifier(run) || !Identifier(battle)) return nil;
    NSArray *rows = Read(db,run,battle,issue);
    if (!rows && issue) *issue = @"read";
    if (rows.count!=1) return nil;
    if (issue) *issue = nil;
    return rows.firstObject;
}
