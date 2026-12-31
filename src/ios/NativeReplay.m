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
#import "History.h"
#import <UIKit/UIKit.h>

// Payload I/O shares the serial history queue with the archive and its mutations.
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

void NRPrune(sqlite3 *db) {
    if (!NRPruneAt(db,Root())) NSLog(@"BazaarPlusPlus: replay retention could not complete");
}

void NRClear(sqlite3 *db) {
    if (!NRClearAt(db,Root())) NSLog(@"BazaarPlusPlus: replay cleanup could not complete");
}

void NRUnfavorite(sqlite3 *db,NSString *run) {
    if (!NRUnfavoriteAt(db,Root(),run)) NSLog(@"BazaarPlusPlus: replay retention could not complete");
}

void NRDeleteRun(NSString *run) {
    if (!UUID(run)) return;
    NSString *folder=[Root() stringByAppendingPathComponent:run];
    NSFileManager *files=NSFileManager.defaultManager;
    if ([files fileExistsAtPath:folder] && ![files removeItemAtPath:folder error:nil])
        NSLog(@"BazaarPlusPlus: replay files could not be deleted");
}

static BOOL ReplayBuildAllowed(void) {
    static BOOL supported;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSDictionary *info=NSBundle.mainBundle.infoDictionary;
        supported=([info[@"CFBundleVersion"] isEqual:@"13334"] &&
            [info[@"CFBundleShortVersionString"] isEqual:@"1.0.10"]) ||
            ([info[@"CFBundleVersion"] isEqual:@"13629"] &&
             [info[@"CFBundleShortVersionString"] isEqual:@"1.0.14"]) ||
            ([info[@"CFBundleVersion"] isEqual:@"13671"] &&
             [info[@"CFBundleShortVersionString"] isEqual:@"1.0.15"]);
    });
    return supported;
}

const char *BPPNativeReplayHealthStatus(void) {
    return ReplayBuildAllowed() ? "ok" : "degraded-unsupported";
}

static BOOL SupportedBuild(void) {
    BOOL supported = ReplayBuildAllowed();
    if (BPPDebugLogIsEnabled()) {
        static dispatch_once_t logged;
        dispatch_once(&logged, ^{
            BPPDebugLog(@"replay-build", supported ? @"supported=1" : @"supported=0");
        });
    }
    return supported;
}

static NSString *const RecordReplayPreference=@"BPPRecordNativeReplay";

BOOL NRIsRecordingEnabled(void) {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:RecordReplayPreference] == nil ||
        [defaults boolForKey:RecordReplayPreference];
}

// Main thread only. A new PvP history UUID, same board, replaced sim and identical
// message references at two post-combat samples are required.
static double baseline,start,rewardAt;
static NSString *runID,*battleID;
static GCHandle board,sim,sequence,segments[3];
static BOOL replaced;
static void Release(GCHandle *h) {
    if (*h) unity.gchandle_free(*h);
    *h=0;
}
static void Reset(void) {
    Release(&board);
    Release(&sim);
    Release(&sequence);
    for (int i=0;i<3;i++) Release(&segments[i]);
    rewardAt=0;
    replaced=NO;
    baseline=0;
    runID=battleID=nil;
}

static void AbortCapture(NSString *reason) {
    if (battleID && BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", reason);
    Reset();
}

void NRSetRecordingEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:RecordReplayPreference];
    if (!enabled) AbortCapture(@"abort=disabled");
}

static BOOL CanRecord(void) {
    return SupportedBuild() && NRIsRecordingEnabled() && !NativeReplayPlaybackActive();
}

static BOOL RunExists(sqlite3 *db, NSString *run) {
    sqlite3_stmt *statement=NULL;
    BOOL found=db && sqlite3_prepare_v2(db,"SELECT 1 FROM runs_v2 WHERE id=?",-1,&statement,NULL)==SQLITE_OK &&
        sqlite3_bind_text(statement,1,run.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_step(statement)==SQLITE_ROW;
    return sqlite3_finalize(statement)==SQLITE_OK && found;
}

static void SavePayload(NSArray<NSData *> *parts,NSDictionary *summary) {
    NSString *run=runID,*battle=battleID;
    Reset();
    if (parts.count!=3 || !summary || !run || !battle) { if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", @"abort=encode"); return; }
    dispatch_async(BPPHistoryQueue(),^{
        sqlite3 *db=BPPHistoryDatabase();
        if (!RunExists(db,run)) { if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", @"abort=missing-run"); return; }
        NSFileManager *files=NSFileManager.defaultManager;
        NSString *path=Path(run,battle,@".mpack.gz");
        if (!path) { if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", @"abort=path"); return; }
        NSURL *folder=[NSURL fileURLWithPath:path.stringByDeletingLastPathComponent];
        if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES
            attributes:@{NSFileProtectionKey:NSFileProtectionComplete} error:nil] ||
            ![folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]) {
            if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", @"abort=folder");
            return;
        }
        NSData *meta=[NSJSONSerialization dataWithJSONObject:@{@"summary":summary} options:0 error:nil];
        if (!meta.length || meta.length>65536) { if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", @"abort=metadata"); return; }
        NRParts payload={{meta.bytes},{(uint32_t)meta.length}};
        for (int i=0;i<3;i++) {
            payload.data[i+1]=parts[i].bytes;
            payload.size[i+1]=(uint32_t)parts[i].length;
        }
        size_t size=0;
        BOOL saved=NRSave(path.fileSystemRepresentation,battle.UTF8String,&payload,&size);
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", saved ? @"saved=1" : @"abort=write");
        if (saved) NRPrune(db);
    });
}

void NRBaseline(GameFrameSnapshot *f) {
    if (!CanRecord() || battleID || f.changing || f.isReplay) return;
    Object *b=BPPCombatBoard(f.now);
    BOOL known=NO;
    Object *s=NRBoardSim(b,&known);
    if (known && board && b==unity.gchandle_get_target(board) &&
        s==(sim ? unity.gchandle_get_target(sim) : NULL)) {
        baseline=f.now;
        return;
    }
    Reset();
    if (!known || !b || !(board=unity.gchandle_new(b,false)) || (s && !(sim=unity.gchandle_new(s,false)))) {
        Reset();
        return;
    }
    baseline=f.now;
}

void NRBegin(NSString *run,NSString *bid,GameFrameSnapshot *f) {
    if (!CanRecord() || !UUID(run) || !UUID(bid)) return;
    if (battleID || !baseline || f.now-baseline>15) {
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"capture", battleID ? @"abort=busy" : @"abort=baseline");
        Reset();
        return;
    }
    runID=run;
    battleID=bid;
    start=Now();
    NRObserve(f,NO);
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
    if (!CanRecord() || interrupted || !f.inGameScene || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) {
        if (board) AbortCapture(interrupted ? @"abort=interrupted" : @"abort=inactive");
        return;
    }
    if (!battleID) {
        if (baseline && f.now-baseline>15) Reset();
        return;
    }
    if (Now()-start>300 || (rewardAt && Now()-rewardAt>2)) { AbortCapture(@"abort=timeout"); return; }
    if (f.changing) return;
    @try {
        BOOL known=NO;
        Object *b=BPPCombatBoard(f.now), *s=NRBoardSim(b,&known);
        if (!known || b!=unity.gchandle_get_target(board)) { AbortCapture(@"abort=board"); return; }
        if (!f.isReplay && UnityIsKind(f.appState,FindClass("TheBazaar","PVPCombatState")) && !sequence) {
            if (!replaced && s && (!sim || s!=unity.gchandle_get_target(sim))) {
                Release(&sim);
                sim=unity.gchandle_new(s,false);
                replaced=sim!=0;
            }
            if (!replaced || s==unity.gchandle_get_target(sim)) return;
            AbortCapture(@"abort=simulation");
            return;
        }

        BOOL playing=YES,pvp=NO;
        if (!f.isReplay || !replaced || s!=unity.gchandle_get_target(sim) ||
            !UnityFieldBool(f.appState,"<IsReplaying>k__BackingField",&playing) || playing ||
            !UnityFieldBool(f.appState,"_wasPVPCombat",&pvp) || !pvp) { AbortCapture(@"abort=not-pvp-reward"); return; }

        if (!rewardAt) rewardAt=Now();
        Object *seq=UnityFieldObject(f.appState,"_sequence");
        Object *latest=NRLatest();
        // The processor and reward UI must refer to this exact combat.
        if (!sequence && (!seq || !latest) && Now()-rewardAt<1) return;
        if (!seq || seq!=latest || NRCombat(seq)!=s) { AbortCapture(@"abort=sequence"); return; }
        Object *messages[]={UnityFieldObject(seq,"SpawnMessage"), UnityFieldObject(seq,"CombatMessage"),
            UnityFieldObject(seq,"DespawnMessage")};
        if (!sequence) {
            sequence=unity.gchandle_new(seq,false);
            for (int i=0;i<3;i++) segments[i]=unity.gchandle_new(messages[i],false);
            if (!sequence || !segments[0] || !segments[1] || !segments[2]) AbortCapture(@"abort=handles");
            return;
        }
        if (unity.gchandle_get_target(sequence)!=seq) { AbortCapture(@"abort=sequence-changed"); return; }
        for (int i=0;i<3;i++) {
            if (unity.gchandle_get_target(segments[i])!=messages[i]) { AbortCapture(@"abort=segment-changed"); return; }
        }
        NSDictionary *summary=nil;
        NSString *reason=nil;
        NSArray *parts=NREncode(seq,&summary,&reason);
        SavePayload(parts,summary);
    } @catch (__unused NSException *e) { AbortCapture(@"abort=exception"); }
}

static NSString *DenialText(NRDenial reason) {
    if (reason==NRAllowed) return @"";
    if (reason==NRInRun || reason==NRNotMenu || reason==NRReplay) return @"请先返回主菜单大厅";
    if (reason==NRInvalidRow) return @"暂无回放素材";
    if (reason==NRVersion) return @"当前版本不适配 · 仅支持 1.0.10 (13334) / 1.0.14 (13629) / 1.0.15 (13671)";
    return [NSString stringWithUTF8String:NRDenialMessage(reason)] ?: @"";
}

static NRDenial PlayGate(BOOL supported,BOOL validRow,BOOL occupied,NSString **text) {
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
        result=NRCheckLobby(facts,NULL);
    } @catch (__unused NSException *e) { result=NRException; }
    *text=DenialText(result);
    return result;
}

static NRSession playback;
static NRHandoff handoff;
static void (^launchReply)(id,NSString *);
static NRPlaybackWatch watch;
static unsigned recordedFrames;
static NRReplayOverlay *overlay;
static NSDictionary *focus;
static NSString *playError;
static BOOL reading;
static unsigned long generation;
static double attempt;
static NRMenuSamples returned;

BOOL NativeReplayPlaybackActive(void) { return NRGuarded(&playback); }
BOOL NativeReplayReducedFrame(void) { return NRReducedFrame(playback.phase); }

static NSString *Stage(NRPhase phase) {
    static NSString *const names[]={@"空闲",@"验读",@"加载游戏",@"过渡场景",@"等待服务",@"建板",@"初始化服务",
        @"等待棋盘",@"激活场景",@"加载收尾",@"开场注入",@"恢复棋盘",@"我方技能",@"对方技能",@"通知序列",
        @"进入回放",@"对手皮肤",@"对手立绘",@"绑定血条",@"展示预热",@"启动播放",@"播放中",@"播放结束",@"返回大厅",@"返回超时"};
    return names[phase];
}

// Only fixed local labels and durations. Never forward a playback error or path.
static void Note(NSString *event) {
    if (!BPPDebugLogIsEnabled()) return;
    double now=Now();
    BPPDebugLog(@"replay", [NSString stringWithFormat:@"event=%@ phase=%d phaseMs=%.0f totalMs=%.0f",
        event, playback.phase, (now-playback.entered)*1000, (now-attempt)*1000]);
}
static void StopPlayback(NSString *error);
static void ReplayAgain(void);

static void UpdateFallback(void) {
    NRControls controls=NRFallbackControls(playback.phase,NREngineControls());
    if (!overlay && (controls.replay || controls.exit)) {
        overlay=[NRReplayOverlay installWithExit:^{ StopPlayback(nil); } replay:^{ ReplayAgain(); }];
        if (!overlay) { StopPlayback(@"回放控件不可用"); return; }
    }
    [overlay showControls:controls];
    [overlay ensureFront];
}

static void Advance(NRPhase next) {
    Note(@"complete");
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", Stage(next));
    NRMove(&playback,next,Now());
    watch=(NRPlaybackWatch){0};
    UpdateFallback();
}
static void ReplyLaunch(id result, NSString *error) {
    void (^cb)(id, NSString *) = launchReply;
    launchReply = nil;
    if (cb) cb(result, error);
}

static void StopPlayback(NSString *error) {
    if (!NRGuarded(&playback) || playback.phase>=NRReturning) return;
    playError=error ? [NSString stringWithFormat:@"%@ · %@",Stage(playback.phase),error] : nil;
    if (!error) Note(@"exit");
    else if (BPPDebugLogIsEnabled()) {
        NSString *tag = [@{@"无法保存大厅对手":@"opponent-snapshot",
            @"无法安全准备回放对手":@"opponent-prepare",
            @"开场消息处理或属性初始化失败":@"inject",
            @"游戏已切换对局或回放序列":@"session-changed",
            @"游戏异步任务失败或已取消":@"task",
            @"等待超时":@"timeout", @"回放启动超时":@"startup-timeout",
            @"游戏接口异常":@"exception"} objectForKey:error];
        Note([NSString stringWithFormat:@"failed reason=%@",tag ?: @"other"]);
    }
    if (!NRStop(&playback,Now())) return;
    if (NRRestoreCover(&handoff)) {
        [[CoreWebHost sharedHost] endReplayCover];
        ReplyLaunch(@{@"started":@NO, @"reason":playError ?: @"回放启动失败"},nil);
        focus=nil;
        if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"cover=restore");
    }
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", error ? @"returning error=1" : @"returning error=0");
    returned=(NRMenuSamples){0};
    [overlay removeFromSuperview];
    overlay=nil;
    @try { BPPCombatSetSavedReplay(NO); }
    @catch (__unused NSException *exception) { Note(@"恢复速度异常"); }
    @try {
        NSString *result=NREngineExit(error!=nil);
        if (BPPDebugLogIsEnabled()) {
            NSString *tag=[@{@"未切场":@"unchanged", @"已切换对局":@"guarded", @"原生返回":@"native",
                @"回退加载大厅":@"fallback", @"回退失败":@"failed"} objectForKey:result];
            Note([NSString stringWithFormat:@"engine-exit result=%@",tag ?: @"other"]);
        }
    } @catch (__unused NSException *exception) { Note(@"engine-exit result=exception"); }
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
            if (stable) Note(@"stable");
            BOOL timeout=NRExpired(&playback,now);
            if (NRRecover(&playback,now,stable)) {
                if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"idle");
                if (handoff!=NRHandedOff) return;
                handoff=NRHistory;
                NSMutableDictionary *position=[focus mutableCopy];
                if (playError) position[@"message"]=playError;
                [[CoreWebHost sharedHost] openHistoryAfterReplay:position];
                focus=nil;
            } else if (timeout) {
                if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"return-timeout");
                Note(@"返回大厅超时，请重启游戏");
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
        if (playback.phase==NRPlaying && frame.isLowFreq &&
            NRPlaybackOverdue(&watch,now,BPPCombatSavedReplayProgress(),recordedFrames)) {
            StopPlayback(@"回放无法继续");
            return;
        }
        if (playback.phase==NRReading || frame.isFallbackTick || !BindUnity()) return;
        if (playback.phase==NRLoadGame) {
            NSString *reason=nil;
            NRDenial gate=PlayGate(YES,YES,NO,&reason);
            // A cold decode can span the 500 ms freshness window. Require
            // another stable sample interval before the first scene mutation.
            if (gate==NRUnstable && !frame.changing && !NRMenuStable(&menuSamples,now)) return;
            if (gate!=NRAllowed) { StopPlayback(reason); return; }
            BPPCombatSetSavedReplay(YES);
        }
        NSString *failure=nil;
        // Keep the managers deadline running if scene state is temporarily unavailable.
        if (handoff==NRCovered && playback.phase==NRManagers) {
            if (!NRTransfer(&handoff,playback.phase,NRSceneLoaded(NRLobbyScene),NRSceneLoaded(NRGameScene))) return;
            ReplyLaunch(@{@"started":@YES},nil);
            [[CoreWebHost sharedHost] endReplayCover];
            [[CoreWebHost sharedHost] closeAll];
            if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"cover=handoff");
        }
        NRPhase next=NREngineTick(playback.phase,now-playback.entered,frame.isLowFreq,&failure);
        if (failure) StopPlayback(failure);
        else if (next!=playback.phase) Advance(next);
        else if (frame.isLowFreq && playback.phase==NRFinished) UpdateFallback();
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

NSArray<NSData *> *NRBundleParts(NSString *run, NSString *battle) {
    if (!UUID(run) || !UUID(battle)) return nil;
    NSDictionary *metadata = nil;
    return ReadParts(run,battle,&metadata);
}

static void ReplyDenied(NRDenial gate, NSString *reason, double begin, void (^reply)(id,NSString *)) {
    if (BPPDebugLogIsEnabled()) {
        unsigned ms=(unsigned)((Now()-begin)*1000);
        BPPDebugLog(@"replay", [NSString stringWithFormat:@"denied=%d gateMs=%u", gate, ms]);
    }
    reply(@{@"started":@NO,@"reason":reason},nil);
}

static void LaunchPlayback(NSDictionary *request, NSArray *parts, NSDictionary *expected, NSDictionary *opening,
                           double begin, void (^reply)(id,NSString *)) {
    NSString *run=request[@"run"],*bid=request[@"battle"];
    NSDictionary *position=[request[@"focus"] isKindOfClass:NSDictionary.class] ? request[@"focus"] : @{};
    NSMutableDictionary *returnPosition=[@{@"run":run,@"battle":bid} mutableCopy];
    for (NSString *key in @[@"offset",@"battleOffset",@"runsScroll",@"timelineScroll",@"columnScroll",@"detailScroll"]) {
        if ([position[key] isKindOfClass:NSNumber.class]) returnPosition[key]=position[key];
    }
    if ([position[@"hero"] isKindOfClass:NSString.class]) returnPosition[@"hero"]=position[@"hero"];
    if ([position[@"favorites"] isKindOfClass:NSNumber.class]) returnPosition[@"favorites"]=position[@"favorites"];
    focus=[returnPosition copy];
    playError=nil;
    attempt=begin;
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", Stage(playback.phase));
    Note(@"门控通过");
    AbortCapture(@"abort=playback");
    void (^ownReply)(id,NSString *)=[reply copy];
    launchReply=ownReply;
    [[CoreWebHost sharedHost] beginReplayCover];
    if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"cover=begin");
    recordedFrames=0;
    unsigned long session=++generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20LL * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (session==generation && handoff==NRCovered) StopPlayback(@"回放启动超时");
    });
    dispatch_async(dispatch_get_main_queue(),^{
        if (session!=generation || playback.phase!=NRReading) {
            // A stale block must never dismiss a newer launch's cover.
            if (launchReply==ownReply && NRRestoreCover(&handoff)) {
                [[CoreWebHost sharedHost] endReplayCover];
                focus=nil;
                ReplyLaunch(@{@"started":@NO, @"reason":@"回放已取消"}, nil);
                if (BPPDebugLogIsEnabled()) BPPDebugLog(@"playback", @"cover=cancel");
            }
            return;
        }
        @try {
            NSString *denial=nil;
            if (PlayGate(SupportedBuild(),YES,NO,&denial)!=NRAllowed) { StopPlayback(denial); return; }
            Note(@"校验通过");
            Object *sequence=NULL;
            NSString *why=nil;
            double decode=BPPDebugLogIsEnabled() ? Now() : 0;
            NSDictionary *decoded=NRDecodeSequence(parts,expected,YES,&why,&sequence);
            if (!decoded) {
                // Classify codec failures without forwarding diagnostic strings or payloads.
                if (BPPDebugLogIsEnabled()) {
                    NSString *code = [why containsString:@"超时"] ? @"timeout" :
                        [why containsString:@"不一致"] ? @"mismatch" :
                        [why containsString:@"解码"] ? @"deserialize" : @"validation";
                    BPPDebugLog(@"decode", code);
                }
                StopPlayback(why ?: @"解码失败");
                return;
            }
            recordedFrames=[decoded[@"帧"] unsignedIntValue];
            if (decode && BPPDebugLogIsEnabled())
                Note([NSString stringWithFormat:@"decodeMs=%.0f", (Now()-decode)*1000]);
            if (!opening) Note(@"缺少历史开场快照，仅使用开场消息");
            if (!NREnginePrepare(sequence,opening)) { StopPlayback(@"原生服务、棋盘引用或回放泛型不可用"); return; }
            Advance(NRLoadGame);
        } @catch (__unused NSException *exception) { StopPlayback(@"验读或重建异常"); }
    });
}

static void StartPlayback(NSDictionary *request, BOOL (^sourceOpen)(void), void (^reply)(id,NSString *)) {
    double begin=Now();
    NSString *run=request[@"run"],*bid=request[@"battle"];
    NSString *reason=nil;
    NRDenial gate=PlayGate(SupportedBuild(),UUID(run) && UUID(bid),reading || NativeReplayPlaybackActive(),&reason);
    if (gate!=NRAllowed) { ReplyDenied(gate,reason,begin,reply); return; }
    reading=YES;
    dispatch_async(BPPHistoryQueue(),^{
        NSDictionary *expected=nil;
        NSArray *parts=ReadParts(run,bid,&expected);
        sqlite3 *db=BPPHistoryDatabase();
        const char *path=db ? sqlite3_db_filename(db,"main") : NULL;
        NSDictionary *opening=parts ? BPPHistoryReplayOpening(path,run,bid) : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            reading=NO;
            if (!sourceOpen()) { reply(nil,@"历史面板已关闭"); return; }
            NSString *denial=nil;
            NRDenial recheck=PlayGate(SupportedBuild(),YES,NativeReplayPlaybackActive(),&denial);
            if (recheck!=NRAllowed) { ReplyDenied(recheck,denial,begin,reply); return; }
            if (parts.count!=3) {
                ReplyDenied(NRInvalidRow,@"暂无回放素材或素材已损坏",begin,reply);
                return;
            }
            if (!NRBeginCover(&handoff)) { reply(nil,@"回放正在启动"); return; }
            if (!NRStart(&playback,Now())) {
                NRRestoreCover(&handoff);
                ReplyDenied(NRBusy,DenialText(NRBusy),begin,reply);
                return;
            }
            LaunchPlayback(request,parts,expected,opening,begin,reply);
        });
    });
}

static void CheckPlay(NSDictionary *request, BOOL supported, dispatch_queue_t queue, void (^reply)(id,NSString *)) {
    NSString *run=request[@"run"],*battle=request[@"battle"];
    NSString *reason=nil;
    NRDenial initial=PlayGate(supported,YES,NativeReplayPlaybackActive(),&reason);
    if (initial!=NRAllowed) { reply(NRCheckResponse(initial,reason),nil); return; }
    if (!UUID(run) || !UUID(battle)) {
        reply(NRCheckResponse(NRInvalidRow,DenialText(NRInvalidRow)),nil);
        return;
    }
    dispatch_async(queue,^{
        NSString *path=Path(run,battle,@".mpack.gz");
        BOOL exists=[[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil].fileType
            isEqual:NSFileTypeRegular];
        dispatch_async(dispatch_get_main_queue(),^{
            NSString *message=nil;
            NRDenial result=PlayGate(supported,YES,NativeReplayPlaybackActive(),&message);
            if (result==NRAllowed && !exists) {
                result=NRInvalidRow;
                message=DenialText(result);
            }
            reply(NRCheckResponse(result,message),nil);
        });
    });
}

BOOL NRRequest(NSDictionary *request,BOOL (^sourceOpen)(void),void (^reply)(id,NSString *)) {
    NSString *action=request[@"action"];
    if ([action isEqual:@"nativePlay"]) {
        StartPlayback(request,sourceOpen,reply);
        return YES;
    }
    if ([action isEqual:@"nativePlayCheck"]) {
        CheckPlay(request,SupportedBuild(),BPPHistoryQueue(),reply);
        return YES;
    }
    return NO;
}
