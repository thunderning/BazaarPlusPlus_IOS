#import "NativeReplay.h"
#import "HistoryArchive.h"
#import "NativeReplayEngine.h"
#import "NativeReplayOverlay.h"
#import "CoreWebHost.h"
#import "NativeReplayCleanup.h"
#import "NativeReplayCodec.h"
#import "NativeReplayStore.h"
#import "NativeReplayResponses.h"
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
            if ([entry[@"packed"] boolValue] && ![fm fileExistsAtPath:Path(run,bid,@".mpack.gz")]) {
                entry[@"packed"]=@0;
                entry[@"reason"]=@"本机回放文件缺失";
            }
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
         firstReplay ?: @"—",firstProcessor ?: @"—",firstMatch ?: @"—"],@"newSim":replaced ? @YES : @NO,@"window":MS(start),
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
    if (NativeReplayPlaybackActive() || !until || battleID || f.now>=until || f.changing || f.isReplay) return;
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
    if (NativeReplayPlaybackActive() || !until || f.now>=until || !UUID(run) || !UUID(bid)) return;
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
        NRLobbyName(f.activeScene) &&
        f.settingsAnchorAvailable && !f.settingsInRun && !f.clockInRun && !f.role &&
        !f.combat && !f.isInCombat && !f.endOfRun && !f.isReplay &&
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
}

void NRObserve(GameFrameSnapshot *f,BOOL interrupted) {
    if (NativeReplayPlaybackActive()) return;
    observedFrame=f;
    NRMenuObserve(&menuSamples,f.now,LobbyForRebuild() && NRSceneLoaded(NRLobbyScene)==NRYes);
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

static NSString *DenialText(NRDenial reason,NSString *snapshot) {
    if (reason==NRAllowed) return @"";
    NSString *message=[NSString stringWithUTF8String:NRDenialMessage(reason)] ?: @"";
    return [NSString stringWithFormat:@"%@ · %@",message,
            snapshot ?: @"scene=? state=? trans=? run=? hdl=? sync=? wait=?"];
}

static NRDenial PlayGate(BOOL supported,BOOL validRow,BOOL occupied,NSString **text) {
    NSString *snapshot=nil;
    NRDenial result=NRException;
    NRPlayFacts facts={.supported=supported,.validRow=validRow,.busy=occupied};
    @try {
        GameFrameSnapshot *f=observedFrame;
        double age=Now()-f.now;
        facts.fresh=f && age>=0 && age<0.5 && !f.isFallbackTick && NSThread.isMainThread &&
            UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
        facts.menu=NRLobbyName(f.activeScene);
        facts.replay=f.isReplay;
        facts.inRun=f.settingsInRun || f.clockInRun || f.role || f.combat || f.isInCombat || f.endOfRun;
        facts.stable=!f.changing && f.settingsAnchorAvailable && NRMenuStable(&menuSamples,Now());
        result=NRCheckLobby(facts,&snapshot);
    } @catch (__unused NSException *e) { result=NRException; }
    *text=DenialText(result,snapshot);
    return result;
}

static NRSession playback;
static NRReplayOverlay *overlay;
static NSDictionary *focus;
static NSString *lastPlay,*playError;
static unsigned long generation;
static double attempt;
static NRMenuSamples returned;
static NSMutableArray<NSString *> *timings;
static dispatch_queue_t logQueue;

BOOL NativeReplayPlaybackActive(void) { return NRGuarded(&playback); }
BOOL NativeReplayReducedFrame(void) { return NRReducedFrame(playback.phase); }

static NSString *Stage(NRPhase phase) {
    static NSString *const names[]={@"空闲",@"验读",@"加载游戏",@"过渡场景",@"等待服务",@"建板",@"初始化服务",
        @"等待棋盘",@"激活场景",@"加载收尾",@"开场注入",@"恢复棋盘",@"我方技能",@"对方技能",@"通知序列",
        @"进入回放",@"对手皮肤",@"对手立绘",@"绑定血条",@"展示预热",@"启动播放",@"播放中",@"播放结束",@"返回大厅",@"返回超时"};
    return names[phase];
}

// Only fixed local labels, numeric durations and codec diagnostics. No file
// contents, exception descriptions, player names, paths or row identifiers.
static void Note(NSString *message) {
    double now=Now();
    NSString *line=[NSString stringWithFormat:@"%.0f %@ %.0fms 总计%.0fms %@\n",
        NSDate.date.timeIntervalSince1970,Stage(playback.phase),(now-playback.entered)*1000,(now-attempt)*1000,message];
    if (!logQueue) return;
    dispatch_async(logQueue,^{
        NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
            inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
        NSURL *log=[cache URLByAppendingPathComponent:@"BPPNativeReplayPlay.log"];
        if (!log) return;
        FILE *fp=fopen(log.fileSystemRepresentation,"a");
        if (!fp) return;
        if (!fseek(fp,0,SEEK_END) && ftell(fp)>=128*1024) fp=freopen(log.fileSystemRepresentation,"w",fp);
        if (fp) { fputs(line.UTF8String,fp); fclose(fp); }
    });
}
static void StageTime(NSString *result) {
    if (timings.count>=40) [timings removeObjectAtIndex:25];
    [timings addObject:[NSString stringWithFormat:@"%@ %.0fms",Stage(playback.phase),(Now()-playback.entered)*1000]];
    Note(result);
}
static void Advance(NRPhase next) {
    StageTime(@"完成");
    NRMove(&playback,next,Now());
    [overlay showPhase:next label:Stage(next)];
}
static void StopPlayback(NSString *error) {
    if (!NRGuarded(&playback) || playback.phase>=NRReturning) return;
    playError=error ? [NSString stringWithFormat:@"%@ · %@",Stage(playback.phase),error] : nil;
    StageTime(error ?: @"退出");
    if (!NRStop(&playback,Now())) return;
    returned=(NRMenuSamples){0};
    [overlay removeFromSuperview];
    overlay=nil;
    @try { BPPCombatExperiment(NO); }
    @catch (__unused NSException *exception) { Note(@"恢复速度异常"); }
    @try { NSString *path=NREngineExit(error!=nil); [timings addObject:path]; Note(path); }
    @catch (__unused NSException *exception) { Note(@"退出异常"); }
    NREngineRelease();
}
static void ReplayAgain(void) {
    if (!NRCanReplay(&playback)) return;
    Advance(NRStarting);
    @try {
        if (!NREngineReplay()) StopPlayback(@"重播失败");
    } @catch (__unused NSException *exception) { StopPlayback(@"重播异常"); }
}
void NRPlaybackTick(GameFrameSnapshot *frame) {
    if (!NativeReplayPlaybackActive()) return;
    double now=Now();
    if (!NativeReplayReducedFrame()) {
        observedFrame=frame;
        NRMenuObserve(&menuSamples,now,LobbyForRebuild() && NRSceneLoaded(NRLobbyScene)==NRYes);
    }
    @try {
        if (playback.phase>=NRReturning) {
            BOOL lobby=!frame.isFallbackTick && !frame.changing && !frame.inGameScene &&
                NRLobbyName(frame.activeScene) && !frame.isReplay && !frame.isInCombat &&
                UIApplication.sharedApplication.applicationState==UIApplicationStateActive && BindUnity() && NREngineLobby();
            NRMenuObserve(&returned,now,lobby);
            BOOL stable=NRMenuStable(&returned,now);
            if (stable) StageTime(@"大厅稳定");
            BOOL timeout=NRExpired(&playback,now);
            if (NRRecover(&playback,now,stable)) {
                lastPlay=[NSString stringWithFormat:@"%@ · %@",playError ?: @"已退出",[timings componentsJoinedByString:@"，"]];
                [[CoreWebHost sharedHost] openReplayProbe:focus];
            } else if (timeout) {
                lastPlay=@"返回大厅超时，请重启游戏";
                Note(lastPlay);
                for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
                    if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState!=UISceneActivationStateForegroundActive) continue;
                    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"回放未能安全退出"
                        message:@"请关闭后台游戏并重新启动。历史采录已暂停。" preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
                    [scene.keyWindow.rootViewController presentViewController:alert animated:YES completion:nil];
                    break;
                }
            }
            return;
        }
        if (NREngineTakeExit()) { StopPlayback(nil); return; }
        if (NRExpired(&playback,now)) { StopPlayback(@"等待超时"); return; }
        if (playback.phase==NRReading || frame.isFallbackTick || !BindUnity()) return;
        if (frame.isLowFreq && overlay && overlay.superview.subviews.lastObject!=overlay)
            [overlay.superview bringSubviewToFront:overlay];
        if (playback.phase==NRLoadGame) {
            NSString *reason=nil;
            NRDenial gate=PlayGate(YES,YES,NO,&reason);
            // A cold decode can span the 500 ms freshness window. Require
            // another stable sample interval before the first scene mutation.
            if (gate==NRUnstable && !frame.changing && !NRMenuStable(&menuSamples,now)) return;
            if (gate!=NRAllowed) { StopPlayback(reason); return; }
            BPPCombatExperiment(YES);
        }
        NSString *failure=nil;
        NRPhase next=NREngineTick(playback.phase,now-playback.entered,frame.isLowFreq,&failure);
        if (failure) StopPlayback(failure);
        else if (next!=playback.phase) Advance(next);
    } @catch (__unused NSException *exception) { StopPlayback(@"游戏接口异常"); }
}

static NSArray *ReadParts(NSString *run,NSString *bid,NSDictionary **expected) {
    NRParts p;
    void *raw=NRLoad(Path(run,bid,@".mpack.gz").fileSystemRepresentation,bid.UTF8String,&p);
    if (!raw) return nil;
    NSMutableArray *parts=nil;
    @try {
        if (p.size[0]<=65536) {
            id meta=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:p.data[0] length:p.size[0]]
                options:0 error:nil];
            if ([meta isKindOfClass:NSDictionary.class] && [meta[@"summary"] isKindOfClass:NSDictionary.class]) {
                *expected=meta[@"summary"];
                parts=[NSMutableArray array];
                for (int i=1;i<=3;i++) [parts addObject:[NSData dataWithBytes:p.data[i] length:p.size[i]]];
            }
        }
    } @catch (__unused NSException *exception) { parts=nil; }
    @finally { free(raw); }
    return parts;
}

static void StartPlayback(NSDictionary *r,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *)) {
    double begin=Now();
    NSString *run=r[@"run"],*bid=r[@"battle"];
    BOOL row=UUID(run) && UUID(bid);
    NSString *reason=nil;
    NRDenial gate=PlayGate(supported,row,busy || checking || NativeReplayPlaybackActive(),&reason);
    if (gate!=NRAllowed || !NRStart(&playback,begin)) {
        if (gate==NRAllowed) { gate=NRBusy; reason=DenialText(gate,nil); }
        if (row && !NativeReplayPlaybackActive()) {
            focus=@{@"run":run,@"battle":bid};
            lastPlay=reason;
        }
        unsigned ms=(unsigned)((Now()-begin)*1000);
        dispatch_async(queue,^{
            NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
                inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
            NRLogDenial([cache URLByAppendingPathComponent:@"BPPNativeReplayPlay.log"].fileSystemRepresentation,gate,ms,ms);
        });
        reply(@{@"started":@NO,@"reason":reason},nil);
        return;
    }
    logQueue=queue;
    unsigned long serial=++generation;
    NSNumber *position=[r[@"position"] isKindOfClass:NSNumber.class] ? r[@"position"] : @0;
    focus=@{@"run":run,@"battle":bid,@"position":position};
    playError=nil;
    lastPlay=@"准备中";
    attempt=begin;
    timings=[NSMutableArray array];
    [timings addObject:[NSString stringWithFormat:@"门控 %@ms",MS(begin)]];
    Note(@"门控通过");
    Reset();
    reply(@{@"started":@YES},nil);
    [[CoreWebHost sharedHost] closeAll];
    overlay=[NRReplayOverlay installWithExit:^{ StopPlayback(nil); } replay:^{ ReplayAgain(); }];
    if (!overlay) { StopPlayback(@"浮层不可用"); return; }
    [overlay showPhase:NRReading label:Stage(NRReading)];
    dispatch_async(queue,^{
        NSDictionary *expected=nil;
        NSArray *parts=ReadParts(run,bid,&expected);
        NSString *db=[Root().stringByDeletingLastPathComponent stringByAppendingPathComponent:@"history.sqlite"];
        NSDictionary *opening=parts ? BPPHistoryReplayOpening(db.fileSystemRepresentation,run,bid) : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            if (serial!=generation || playback.phase!=NRReading) return;
            @try {
                NSString *denial=nil;
                NRDenial recheck=PlayGate(supported,parts.count==3,NO,&denial);
                if (recheck!=NRAllowed) { StopPlayback(denial); return; }
                Note(@"校验通过");
                Object *sequence=NULL;
                NSString *why=nil;
                double decode=Now();
                if (!NRDecodeSequence(parts,expected,YES,&why,&sequence)) { StopPlayback(why ?: @"解码失败"); return; }
                [timings addObject:[NSString stringWithFormat:@"解码 %@ms",MS(decode)]];
                Note(timings.lastObject);
                if (!opening) Note(@"缺少历史开场快照，仅使用开场消息");
                if (!NREnginePrepare(sequence,opening)) { StopPlayback(@"原生服务、棋盘引用或回放泛型不可用"); return; }
                Advance(NRLoadGame);
            } @catch (__unused NSException *exception) { StopPlayback(@"验读或重建异常"); }
        });
    });
}

static void CheckPlay(NSDictionary *request,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *)) {
    double start=Now();
    NSString *run=request[@"run"],*battle=request[@"battle"];
    BOOL valid=UUID(run) && UUID(battle);
    BOOL owner=!checking && !busy && !NativeReplayPlaybackActive();
    if (owner) checking=YES;
    NSString *initialReason=nil;
    NRDenial initial=PlayGate(supported,valid,!owner,&initialReason);
    unsigned gateMS=(unsigned)((Now()-start)*1000);

    void (^finish)(NRDenial,NSString *)=^(NRDenial result,NSString *diagnosis) {
        unsigned totalMS=(unsigned)((Now()-start)*1000);
        dispatch_async(queue,^{
            NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
                inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
            NSURL *log=[cache URLByAppendingPathComponent:@"BPPNativeReplayPlay.log"];
            BOOL logged=NRLogDenial(log.fileSystemRepresentation,result,gateMS,totalMS);
            dispatch_async(dispatch_get_main_queue(),^{
                NSString *reason=diagnosis;
                if (!logged) reason=[reason stringByAppendingString:@"（日志写入失败）"];
                if (owner) {
                    checking=NO;
                    if (valid) {
                        lastCheckedRun=[run copy];
                        lastCheckedBattle=[battle copy];
                        lastCheckResult=result==NRAllowed ? @"可以播放" : reason;
                    }
                }
                reply(NRCheckResponse(result,reason),nil);
            });
        });
    };
    if (initial!=NRAllowed) {
        finish(initial,initialReason);
        return;
    }
    // Only a clean lobby needs a file presence check. No decoding or scene changes.
    dispatch_async(queue,^{
        NSString *path=Path(run,battle,@".mpack.gz");
        BOOL exists=path && [NSFileManager.defaultManager fileExistsAtPath:path];
        dispatch_async(dispatch_get_main_queue(),^{
            NSString *reason=nil;
            NRDenial result=PlayGate(supported,exists,busy,&reason);
            finish(result,reason);
        });
    });
}

BOOL NRRequest(NSDictionary *r,BOOL supported,dispatch_queue_t queue,void (^reply)(id,NSString *)) {
    NSString *action=r[@"action"];
    if ([action isEqual:@"nativePlay"]) {
        StartPlayback(r,supported,queue,reply);
        return YES;
    }
    if ([action isEqual:@"nativePlayCheck"]) {
        CheckPlay(r,supported,queue,reply);
        return YES;
    }
    if (![@[@"nativeStatus",@"nativeStart",@"nativeStop",@"nativeRead"] containsObject:action]) return NO;
    if (NativeReplayPlaybackActive()) { reply(nil,@"正在播放或返回大厅"); return YES; }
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
                        PlayGate(supported,YES,busy || checking,&reason);
                    if ([row[@"run"] isEqual:focus[@"run"]] && [row[@"battle"] isEqual:focus[@"battle"]])
                        row[@"lastPlay"]=lastPlay;
                    if ([row[@"run"] isEqual:lastCheckedRun] && [row[@"battle"] isEqual:lastCheckedBattle])
                        row[@"lastCheck"]=lastCheckResult;
                }
                reply(NRStatusResponse(supported,until,Now(),rows,reason,lastError),nil);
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
        NSDictionary *expected=nil;
        NSArray *parts=ReadParts(run,bid,&expected);
        NSNumber *read=MS(t);
        dispatch_async(dispatch_get_main_queue(),^{
            double begin=Now();
            NSString *why=@"文件缺失、头、场次、gzip 或 SHA256 校验失败";
            NSDictionary *actual=nil;
            @try {
                if (expected && parts.count==3) {
                    why=@"Unity 主线程未就绪";
                    if (NSThread.isMainThread && BindUnity() && unity.thread_current())
                        actual=NRRebuild(parts,expected,lobby && LobbyForRebuild(),&why);
                }
            } @catch (__unused NSException *e) { why=@"重建异常"; }
            busy=NO;
            reply(@{@"read":read,@"decode":MS(begin),@"result":actual ? @"三段字节与摘要一致" : why},nil);
        });
    });
    return YES;
}
