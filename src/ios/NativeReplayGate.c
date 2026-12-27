#include "NativeReplayGate.h"
#include <stdio.h>
#include <time.h>

void NRMenuObserve(NRMenuSamples *s,double now,bool idle) {
    if (!idle) s->since=0;
    else if (!s->since || now<s->last || now-s->last>=0.5) s->since=now;
    s->last=now;
}

bool NRMenuStable(const NRMenuSamples *s,double now) {
    return s->since>0 && s->last-s->since>=0.5 && now>=s->last && now-s->last<0.5;
}

bool NRIdleState(bool empty,bool nullState,NRFlag handler,NRFlag initialized) {
    return empty || (nullState && handler==NRNo && initialized==NRNo);
}

NRDenial NRPlayRejection(NRPlayFacts f) {
    if (!f.supported) return NRVersion;
    if (!f.validRow) return NRInvalidRow;
    if (f.busy) return NRBusy;
    if (!f.fresh) return NRStale;
    if (f.replay) return NRReplay;
    if (f.inRun) return NRInRun;
    if (!f.menu) return NRNotMenu;
    if (!f.stable) return NRUnstable;
    if (!f.runtime) return NRUnavailable;
    if (f.transition!=NRNo) return f.transition==NRYes ? NRUnstable : NRUnknownTransition;
    if (f.combat!=NRNo) return f.combat==NRYes ? NRInRun : NRUnknownCombat;
    if (f.sync!=NRNo) return f.sync==NRYes ? NRSync : NRUnknownSync;
    if (f.waiting!=NRNo) return f.waiting==NRYes ? NRWaiting : NRUnknownWaiting;
    if (!f.emptyState) return NRState;
    return NRAllowed;
}


static const struct { const char *code,*message; } denials[]={
    [NRVersion]={"version","仅支持 1.0.10 (13334) / 1.0.14 (13629) / 1.0.15 (13671)"},
    [NRInvalidRow]={"row","场次无效或本机回放文件缺失"},
    [NRBusy]={"busy","正在校验，请稍后重试"},
    [NRStale]={"frame","未取得最新前台游戏画面"},
    [NRNotMenu]={"menu","请先返回主菜单大厅"},
    [NRUnstable]={"transition","大厅尚未稳定或正在转场"},
    [NRReplay]={"replay","正在回放或查看战后奖励"},
    [NRInRun]={"run","正在对局或战斗中"},
    [NRUnavailable]={"runtime","游戏接口尚未就绪"},
    [NRState]={"state","未确认大厅空闲状态"},
    [NRUnknownTransition]={"unknown_transition","无法确认转场已结束"},
    [NRUnknownCombat]={"unknown_combat","无法确认战斗已结束"},
    [NRSync]={"sync","正在同步对局"},
    [NRUnknownSync]={"unknown_sync","无法确认对局同步状态"},
    [NRWaiting]={"waiting","正在等待服务器响应"},
    [NRUnknownWaiting]={"unknown_waiting","无法确认服务器等待状态"},
    [NRAllowed]={"ready",""},
    [NRException]={"exception","读取游戏状态异常"}
};

static NRDenial Checked(NRDenial reason) {
    return (unsigned)reason < sizeof denials/sizeof *denials && denials[reason].code ? reason : NRException;
}

const char *NRDenialMessage(NRDenial reason) { return denials[Checked(reason)].message; }

// Serial history queue only. Never serialize request strings, identifiers or exception text.
bool NRLogDenial(const char *path, NRDenial reason, unsigned gateMS, unsigned totalMS) {
    if (!path) return false;
    FILE *fp=fopen(path,"a");
    if (!fp) return false;
    if (fseek(fp,0,SEEK_END)==0 && ftell(fp)>=128*1024) {
        fp=freopen(path,"w",fp);
        if (!fp) return false;
    }
    int n=fprintf(fp,"%lld gate=%s gate_ms=%u total_ms=%u exit=%s\n",
                  (long long)time(NULL),denials[Checked(reason)].code,gateMS,totalMS,reason==NRAllowed ? "checked" : "refused");
    return fclose(fp)==0 && n>0;
}

bool NRGuarded(const NRSession *s) { return s->phase!=NRIdle; }
bool NRCanReplay(const NRSession *s) { return s->phase==NRFinished; }

void NRMove(NRSession *s,NRPhase phase,double now) {
    s->phase=phase;
    s->entered=now;
    s->deadline=now+((phase>=NRLoadGame && phase<=NRFade) || phase==NRReturning ? 60 : 30);
}

bool NRExpired(const NRSession *s,double now) {
    return NRGuarded(s) && s->phase!=NRPlaying && s->phase!=NRFinished &&
           s->phase!=NRStranded && now>=s->deadline;
}

bool NRStart(NRSession *s,double now) {
    if (NRGuarded(s)) return false;
    NRMove(s,NRReading,now);
    return true;
}

bool NRStop(NRSession *s,double now) {
    if (!NRGuarded(s) || s->phase>=NRReturning) return false;
    NRMove(s,NRReturning,now);
    return true;
}

bool NRRecover(NRSession *s,double now,bool stableMenu) {
    if (s->phase<NRReturning) return false;
    if (stableMenu) NRMove(s,NRIdle,now);
    else if (NRExpired(s,now)) NRMove(s,NRStranded,now);
    return !NRGuarded(s);
}

NRControls NRFallbackControls(NRPhase phase,NRControls native) {
    if (phase!=NRFinished || native.recap) return (NRControls){0};
    return (NRControls){.replay=!native.replay,.exit=!native.exit};
}

bool NRPlaybackOverdue(NRPlaybackWatch *watch,double now,NRPlaybackProgress progress,unsigned recordedFrames) {
    double elapsed=watch->last>0 && now>watch->last ? now-watch->last : 0;
    // Don't charge app suspension or a long foregrounding gap to the fight.
    if (elapsed>0.5) elapsed=0.5;
    watch->last=now;
    if (progress.resumeFailed) return true;
    if (progress.resumablePause || progress.frames!=watch->frames) watch->stalled=0;
    else if (progress.frames) watch->stalled+=elapsed;
    watch->frames=progress.frames;
    if (!progress.resumablePause) watch->active+=elapsed;
    // One frame is 50 ms and the slowest supported setting is 0.5x.
    // Allow time for final-blow animation and scene/UI transitions.
    return watch->stalled>=30 || watch->active>=recordedFrames*0.1+90;
}

bool NRClockSetScope(NRClockScope *scope,bool active,float *speed) {
    if (active==scope->active) return false;
    if (active) {
        scope->liveSpeed=*speed;
        *speed=1.0f;
    } else {
        *speed=scope->liveSpeed;
    }
    scope->active=active;
    return true;
}

bool NRClockDue(double *next,double now) {
    if (now+1e-6<*next) return false;
    *next=now+0.1;
    return true;
}

bool NRReducedFrame(NRPhase phase) {
    // The pre-load gate and return confirmation still require the full lobby sample.
    return phase>NRLoadGame && phase<NRReturning;
}
