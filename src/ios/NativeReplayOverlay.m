#import "NativeReplayOverlay.h"
#import "CombatStatus.h"

@interface NRReplayOverlay ()
@property(nonatomic) UIStackView *bar;
@property(nonatomic) UILabel *status;
@property(nonatomic) UIButton *again,*pause,*speed,*leaveButton;
@property(nonatomic,copy) dispatch_block_t exitAction,replayAction;
@property(nonatomic) NRPhase phase;
@property(nonatomic) NSDictionary *clock;
@end

@implementation NRReplayOverlay
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    CGRect r=self.bar.frame;
    return !self.bar.hidden && NRBarHit(point.x,point.y,r.origin.x,r.origin.y,r.size.width,r.size.height);
}
+ (instancetype)installWithExit:(dispatch_block_t)exit replay:(dispatch_block_t)replay {
    UIWindow *window=nil;
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState!=UISceneActivationStateForegroundActive) continue;
        window=scene.keyWindow;
        if (window) break;
    }
    if (!window) return nil;
    NRReplayOverlay *view=[[self alloc] initWithFrame:window.bounds];
    view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    view.backgroundColor=UIColor.clearColor;
    view.exitAction=exit;
    view.replayAction=replay;
    view.status=[UILabel new];
    view.status.textColor=UIColor.whiteColor;
    view.status.font=[UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
    view.status.textAlignment=NSTextAlignmentCenter;
    view.status.adjustsFontSizeToFitWidth=YES;
    view.status.minimumScaleFactor=0.65;
    view.again=[view control:@"重播" selector:@selector(replay)];
    view.pause=[view control:@"暂停" selector:@selector(pauseGame)];
    view.speed=[view control:@"1×" selector:@selector(cycle)];
    view.leaveButton=[view control:@"退出" selector:@selector(leave)];
    UIStackView *bar=[[UIStackView alloc] initWithArrangedSubviews:@[view.status,view.pause,view.speed,view.again,view.leaveButton]];
    view.bar=bar;
    bar.translatesAutoresizingMaskIntoConstraints=NO;
    bar.backgroundColor=[UIColor colorWithWhite:0.06 alpha:0.9];
    bar.layer.cornerRadius=12;
    bar.spacing=3;
    bar.layoutMarginsRelativeArrangement=YES;
    bar.layoutMargins=UIEdgeInsetsMake(2,10,2,6);
    [view addSubview:bar];
    [window addSubview:view];
    UILayoutGuide *guide=view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:guide.centerXAnchor],
        [bar.topAnchor constraintEqualToAnchor:guide.topAnchor constant:4],
        [bar.widthAnchor constraintLessThanOrEqualToAnchor:guide.widthAnchor constant:-8],
        [view.status.widthAnchor constraintGreaterThanOrEqualToConstant:75],
    ]];
    [NSNotificationCenter.defaultCenter addObserver:view selector:@selector(clockChanged:)
        name:BPPCombatClockChanged object:nil];
    return view;
}
- (UIButton *)control:(NSString *)text selector:(SEL)selector {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    b.tintColor=[UIColor colorWithRed:1 green:0.82 blue:0.46 alpha:1];
    [b setTitle:text forState:UIControlStateNormal];
    [b addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
    [b.widthAnchor constraintGreaterThanOrEqualToConstant:46].active=YES;
    [b.heightAnchor constraintEqualToConstant:44].active=YES;
    return b;
}
- (void)leave { self.exitAction(); }
- (void)replay { if (self.again.enabled) self.replayAction(); }
- (void)cycle { if (self.speed.enabled) BPPCombatStatusCycleSpeed(); }
- (void)pauseGame { if (self.pause.enabled) BPPCombatStatusTogglePause(); }
- (void)clockChanged:(NSNotification *)note {
    self.clock=note.userInfo;
    [self showPhase:self.phase label:self.status.text];
}
- (void)showPhase:(NRPhase)phase label:(NSString *)label {
    self.phase=phase;
    NRControls controls=NRPlaybackControls(phase,[self.clock[@"active"] boolValue]);
    self.pause.enabled=controls.clock;
    self.speed.enabled=controls.clock;
    self.again.enabled=controls.replay;
    self.leaveButton.enabled=controls.exit;
    [self.pause setTitle:[self.clock[@"paused"] boolValue] ? @"继续" : @"暂停" forState:UIControlStateNormal];
    [self.speed setTitle:self.clock[@"speed"] ?: @"1×" forState:UIControlStateNormal];
    self.status.text=phase==NRPlaying ? self.clock[@"time"] ?: @"播放中" : label;
    [self.superview bringSubviewToFront:self];
}
@end
