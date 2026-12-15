#import "NativeReplay.h"
#import "NativeReplayCleanup.h"
#import "NativeReplayCodec.h"
#import "NativeReplayStore.h"
#import "NativeReplayGate.h"
#import "CombatStatus.h"
#import "ReplayCapture.h"
#import <UIKit/UIKit.h>

// Serial history queue for files. The folder is independent of SQLite, including failures.
static dispatch_queue_t disk;
static NSString *Root(void) {
    NSURL *url=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
    return [url.path stringByAppendingPathComponent:@"BazaarPlusPlus/NativeReplay"];
}
static BOOL UUID(id s) {
    return [s isKindOfClass:NSString.class] && [s length]==36 && [[NSUUID alloc] initWithUUIDString:s];
}
static NSString *Path(NSString *run,NSString *battle,NSString *suffix) {
    return [[Root() stringByAppendingPathComponent:run] stringByAppendingPathComponent:
        [battle stringByAppendingString:suffix]];
}
static double Now(void) { return NSProcessInfo.processInfo.systemUptime; }
static NSNumber *MS(double start) { return @(round((Now()-start)*10000)/10); }

static NSString *lastError; // main thread
void NRPrune(sqlite3 *db) {
    if (!NRPruneAt(db,Root()))
        dispatch_async(dispatch_get_main_queue(),^{ lastError=@"部分探针文件清理失败"; });
}

static NSArray *Records(void) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSMutableArray *rows=[NSMutableArray array];
    NSString *root=Root();
    if (!root) return @[];
    for (NSString *run in [fm contentsOfDirectoryAtPath:root error:nil]) {
        if (!UUID(run)) continue;
        for (NSString *file in [fm contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:run] error:nil]) {
            NSString *bid=file.stringByDeletingPathExtension;
            if (![file.pathExtension isEqual:@"json"] || !UUID(bid)) continue;
            NSString *path=Path(run,bid,@".json");
            if ([[fm attributesOfItemAtPath:path error:nil] fileSize]>65536) continue;
            NSData *bytes=[NSData dataWithContentsOfFile:path];
            id row=bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            if (![row isKindOfClass:NSDictionary.class] || ![row[@"time"] isKindOfClass:NSNumber.class]) continue;
            NSMutableDictionary *entry=[row mutableCopy];
            entry[@"run"]=run;
            entry[@"battle"]=bid;
            [rows addObject:entry];
        }
    }
    return [rows sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"time" ascending:NO]]];
}

// Main thread only. A new PvP history UUID, same board, replaced sim and identical
// message references at two post-combat samples are required.
static double until,baseline,start;
static NSString *runID,*battleID;
static GCHandle board,sim,sequence,segments[3];
static NSNumber *firstReplay,*firstProcessor,*firstMatch;
static double rewardAt;
static BOOL replaced,busy;
static void Release(GCHandle *h) {
    if (*h) unity.gchandle_free(*h);
    *h=0;
}
static void Reset(void) {
    Release(&board);
    Release(&sim);
    Release(&sequence);
    for (int i=0;i<3;i++) Release(&segments[i]);
    firstReplay=firstProcessor=firstMatch=nil;
    rewardAt=0;
    replaced=NO;
    baseline=0;
    runID=battleID=nil;
}

static void Finish(NSString *reason,NSArray<NSData *> *parts,NSDictionary *summary,NSNumber *elapsed) {
    if (!battleID) { Reset(); return; }
    NSString *run=runID,*bid=battleID;
    NSDictionary *info=@{@"time":@(NSDate.date.timeIntervalSince1970),@"source":
        [NSString stringWithFormat:@"战后首次 F8129 %@ / F7950 %@ / T1380 同一实例 %@ ms",
         firstReplay ?: @"—",firstProcessor ?: @"—",firstMatch ?: @"—"],@"newSim":@(replaced),@"window":MS(start),
        @"summary":summary ?: @{},@"encode":elapsed ?: @0,@"reason":reason ?: @"",
        @"sizes":parts ? @[@(parts[0].length),@(parts[1].length),@(parts[2].length)] : @[]};
    Reset();
    if (!run || !bid) return;
    dispatch_async(disk,^{
        double t=Now();
        NSFileManager *fm=NSFileManager.defaultManager;
        NSString *path=Path(run,bid,@".mpack.gz");
        NSURL *folder=path ? [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent] : nil;
        BOOL ready=folder && [fm createDirectoryAtURL:folder withIntermediateDirectories:YES
            attributes:@{NSFileProtectionKey:NSFileProtectionComplete} error:nil] &&
            [folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        NSMutableDictionary *row=[info mutableCopy];
        size_t size=0;
        if (ready && parts) {
            NSData *meta=[NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
            NRParts p={{meta.bytes},{(uint32_t)meta.length}};
            for (int i=0;i<3;i++) {
                p.data[i+1]=parts[i].bytes;
                p.size[i+1]=(uint32_t)parts[i].length;
            }
            if (!NRSave(path.fileSystemRepresentation,bid.UTF8String,&p,&size)) row[@"reason"]=@"压缩或原子写入失败";
        }
        row[@"packed"]=@(size);
        row[@"write"]=MS(t);
        NSData *data=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
        if (!ready || ![data writeToFile:Path(run,bid,@".json") options:NSDataWritingAtomic error:nil]) {
            if (size) NRDelete(path.fileSystemRepresentation);
            dispatch_async(dispatch_get_main_queue(),^{ lastError=@"本机诊断文件写入失败"; });
        }
    });
}

void NRBaseline(GameFrameSnapshot *f) {
    if (!until || battleID || f.now>=until || f.changing || f.isReplay) return;
    Reset();
    Object *b=BPPCombatBoard(f.now);
    BOOL known=NO;
    Object *s=BPPBoardSim(b,&known);
    if (!known || !b || !(board=unity.gchandle_new(b,false)) || (s && !(sim=unity.gchandle_new(s,false)))) {
        Reset();
        return;
    }
    baseline=f.now;
}

void NRBegin(NSString *run,NSString *bid,GameFrameSnapshot *f) {
    if (!until || f.now>=until || !UUID(run) || !UUID(bid)) return;
    if (battleID) Finish(@"另一场战斗",nil,nil,nil);
    runID=run;
    battleID=bid;
    start=Now();
    if (!baseline || f.now-baseline>15) Finish(@"缺少近期战前棋盘基线",nil,nil,nil);
    else NRObserve(f,NO);
}

// The coordinator updates the same snapshot every frame. Recheck it after disk I/O.
static __weak GameFrameSnapshot *observedFrame;
static NRMenuSamples menuSamples;
static BOOL LobbyForRebuild(void) {
    GameFrameSnapshot *f=observedFrame;
    return f && Now()-f.now<0.5 && !f.isFallbackTick && !f.changing &&
        ([f.activeScene isEqual:@"MainMenuScene"] || [f.activeScene isEqual:@"HeroSelectScene"]) &&
        f.settingsAnchorAvailable && !f.settingsInRun && !f.clockInRun && !f.role &&
        !f.combat && !f.isInCombat && !f.endOfRun && !f.isReplay &&
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
}

void NRObserve(GameFrameSnapshot *f,BOOL interrupted) {
    observedFrame=f;
    NRMenuObserve(&menuSamples,f.now,[f.activeScene isEqual:@"MainMenuScene"] && LobbyForRebuild());
    if (!until) return;
    if (f.now>=until) until=0;
    if (!until || interrupted || !f.inGameScene || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) {
        Finish(@"窗口结束或对局中断",nil,nil,nil);
        return;
    }
    if (!battleID) {
        if (baseline && f.now-baseline>15) Reset();
        return;
    }
    if (Now()-start>300 || (rewardAt && Now()-rewardAt>2)) {
        Finish(@"战后观察超时",nil,nil,nil);
        return;
    }
    if (f.changing) return;
    NSString *issue=nil;
    @try {
        BOOL known=NO;
        Object *b=BPPCombatBoard(f.now), *s=BPPBoardSim(b,&known);
        if (!known || b!=unity.gchandle_get_target(board)) issue=@"棋盘变化或不可读";
        else if (!f.isReplay && UnityIsKind(f.appState,FindClass("TheBazaar","PVPCombatState")) && !sequence) {
            if (!replaced && s && (!sim || s!=unity.gchandle_get_target(sim))) {
                Release(&sim);
                sim=unity.gchandle_new(s,false);
                replaced=sim!=0;
            }
            if (!replaced || s==unity.gchandle_get_target(sim)) return;
            issue=@"战斗对象再次变化";
        } else if (!f.isReplay || !replaced || s!=unity.gchandle_get_target(sim)) issue=@"未见同场战后对象";
        else {
            BOOL playing=YES,pvp=NO;
            if (!UnityFieldBool(f.appState,"<IsReplaying>k__BackingField",&playing) || playing ||
                !UnityFieldBool(f.appState,"_wasPVPCombat",&pvp) || !pvp) issue=@"非 PvP 或正在重播或状态未知";
            else {
                if (!rewardAt) rewardAt=Now();
                Object *seq=UnityFieldObject(f.appState,"_sequence");
                Object *latest=NRLatest();
                if (seq && !firstReplay) firstReplay=MS(rewardAt);
                if (latest && !firstProcessor) firstProcessor=MS(rewardAt);
                // A late slot may appear while rewards settle. Never follow a replacement.
                if (!sequence && (!seq || !latest) && Now()-rewardAt<1) return;
                if (!seq) issue=@"F8129 空";
                else if (!latest) issue=@"F7950 空或来源不可读";
                else if (latest!=seq) issue=@"F7950 与 F8129 不同";
                else if (NRCombat(seq)!=s) issue=@"T1380 三段缺失或 Combat.Data 不同场";
                else if (!sequence) {
                    firstMatch=MS(rewardAt);
                    sequence=unity.gchandle_new(seq,false);
                    segments[0]=unity.gchandle_new(UnityFieldObject(seq,"SpawnMessage"),false);
                    segments[1]=unity.gchandle_new(UnityFieldObject(seq,"CombatMessage"),false);
                    segments[2]=unity.gchandle_new(UnityFieldObject(seq,"DespawnMessage"),false);
                    if (sequence && segments[0] && segments[1] && segments[2]) return;
                    issue=@"临时引用不可用";
                }
                else if (unity.gchandle_get_target(sequence)!=seq ||
                    unity.gchandle_get_target(segments[0])!=UnityFieldObject(seq,"SpawnMessage") ||
                    unity.gchandle_get_target(segments[1])!=UnityFieldObject(seq,"CombatMessage") ||
                    unity.gchandle_get_target(segments[2])!=UnityFieldObject(seq,"DespawnMessage")) issue=@"战后两次采样序列变化";
                else {
                    double t=Now();
                    NSDictionary *summary=nil;
                    NSArray *parts=NREncode(seq,&summary,&issue);
                    Finish(parts ? nil : issue,parts,summary,MS(t));
                    return;
                }
            }
        }
    } @catch (__unused NSException *e) { issue=@"采录异常"; }
    Finish(issue,nil,nil,nil);
}

static BOOL checking;
static NSString *lastCheckedRun,*lastCheckedBattle,*lastCheckResult;

static NRDenial PlayGate(BOOL supported,BOOL validRow,BOOL occupied) {
    NRPlayFacts facts={.supported=supported,.validRow=validRow,.busy=occupied};
    @try {
        GameFrameSnapshot *f=observedFrame;
        double age=Now()-f.now;
        facts.fresh=f && age>=0 && age<0.5 && !f.isFallbackTick && NSThread.isMainThread &&
            UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
        facts.menu=[f.activeScene isEqual:@"MainMenuScene"];
        facts.replay=f.isReplay;
        facts.inRun=f.settingsInRun || f.clockInRun || f.role || f.combat || f.isInCombat || f.endOfRun;
        facts.stable=!f.changing && f.settingsAnchorAvailable && NRMenuStable(&menuSamples,Now());
        return NRCheckLobby(facts);
    } @catch (__unused NSException *e) { return NRException; }
}

static NSString *DenialText(NRDenial reason) {
    return [NSString stringWithUTF8String:NRDenialMessage(reason)];
}

static void CheckPlay(NSDictionary *request,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *)) {
    double start=Now();
    NSString *run=request[@"run"],*battle=request[@"battle"];
    BOOL valid=UUID(run) && UUID(battle);
    BOOL owner=!checking && !busy;
    if (owner) checking=YES;
    NRDenial initial=PlayGate(supported,valid,!owner);
    unsigned gateMS=(unsigned)((Now()-start)*1000);

    void (^finish)(NRDenial)=^(NRDenial result) {
        unsigned totalMS=(unsigned)((Now()-start)*1000);
        dispatch_async(queue,^{
            NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
                inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
            NSURL *log=[cache URLByAppendingPathComponent:@"BPPNativeReplayPlay.log"];
            BOOL logged=NRLogDenial(log.fileSystemRepresentation,result,gateMS,totalMS);
            dispatch_async(dispatch_get_main_queue(),^{
                NSString *reason=DenialText(result);
                if (!logged) reason=[reason stringByAppendingString:@"（日志写入失败）"];
                if (owner) {
                    checking=NO;
                    if (valid) {
                        lastCheckedRun=[run copy];
                        lastCheckedBattle=[battle copy];
                        lastCheckResult=reason;
                    }
                }
                reply(@{@"reason":reason},nil);
            });
        });
    };
    if (initial!=NRUnsafeExit) {
        finish(initial);
        return;
    }
    // Only a clean lobby needs a file presence check. No decoding or scene changes.
    dispatch_async(queue,^{
        NSString *path=Path(run,battle,@".mpack.gz");
        BOOL exists=path && [NSFileManager.defaultManager fileExistsAtPath:path];
        dispatch_async(dispatch_get_main_queue(),^{ finish(PlayGate(supported,exists,busy)); });
    });
}

BOOL NRRequest(NSDictionary *r,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *)) {
    NSString *action=r[@"action"];
    if ([action isEqual:@"nativePlayCheck"]) {
        CheckPlay(r,supported,queue,reply);
        return YES;
    }
    if (![@[@"nativeStatus",@"nativeStart",@"nativeStop",@"nativeRead"] containsObject:action]) return NO;
    disk=queue;
    if ([action isEqual:@"nativeStart"] && supported && !until) {
        until=Now()+21600;
        lastError=nil;
    }
    if ([action isEqual:@"nativeStop"] || Now()>=until) {
        if (until) Finish(@"停止",nil,nil,nil);
        until=0;
    }
    if (![action isEqual:@"nativeRead"]) {
        dispatch_async(queue,^{
            NSArray *rows=Records();
            dispatch_async(dispatch_get_main_queue(),^{
                NSString *reason=nil;
                for (NSMutableDictionary *row in rows) {
                    if (!reason && [row[@"packed"] isKindOfClass:NSNumber.class] && [row[@"packed"] boolValue])
                        reason=DenialText(PlayGate(supported,YES,busy || checking));
                    if ([row[@"run"] isEqual:lastCheckedRun] && [row[@"battle"] isEqual:lastCheckedBattle])
                        row[@"lastCheck"]=lastCheckResult;
                }
                reply(@{@"supported":@(supported),@"active":@(until>Now()),@"rows":rows,
                        @"playReason":reason ?: @"",@"error":lastError ?: @""},nil);
            });
        });
        return YES;
    }
    NSString *run=r[@"run"],*bid=r[@"battle"];
    if (!supported || busy || checking || !UUID(run) || !UUID(bid)) { reply(nil,@"版本、场次无效或正在重建"); return YES; }
    BOOL lobby=LobbyForRebuild();
    busy=YES;
    dispatch_async(queue,^{
        double t=Now();
        NRParts p;
        void *raw=NRLoad(Path(run,bid,@".mpack.gz").fileSystemRepresentation,bid.UTF8String,&p);
        NSDictionary *meta=nil;
        NSMutableArray *parts=[NSMutableArray array];
        if (raw && p.size[0]<=65536) {
            meta=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:p.data[0] length:p.size[0]]
                options:0 error:nil];
            for (int i=1;i<=3;i++) [parts addObject:[NSData dataWithBytes:p.data[i] length:p.size[i]]];
        }
        free(raw);
        NSNumber *read=MS(t);
        dispatch_async(dispatch_get_main_queue(),^{
            double begin=Now();
            NSString *why=@"文件缺失、头、场次、gzip 或 SHA256 校验失败";
            NSDictionary *actual=nil;
            @try {
                if ([meta isKindOfClass:NSDictionary.class] && [meta[@"summary"] isKindOfClass:NSDictionary.class]) {
                    why=@"Unity 主线程未就绪";
                    if (NSThread.isMainThread && BindUnity() && unity.thread_current())
                        actual=NRRebuild(parts,meta[@"summary"],lobby && LobbyForRebuild(),&why);
                }
            } @catch (__unused NSException *e) { why=@"重建异常"; }
            busy=NO;
            reply(@{@"read":read,@"decode":MS(begin),@"result":actual ? @"三段字节与摘要一致" : why},nil);
        });
    });
    return YES;
}
