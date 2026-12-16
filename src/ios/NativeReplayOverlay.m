#import "NativeReplayOverlay.h"
#import "CombatStatus.h"
#import "NativeReplayOverlayState.h"

@interface NRReplayOverlay ()
@property(nonatomic) UIStackView *bar;
@property(nonatomic) UILabel *status;
@property(nonatomic) UIButton *again,*pause,*speed,*leaveButton;
@property(nonatomic,copy) dispatch_block_t exitAction,replayAction;
@property(nonatomic) NSDictionary *clock;
@end

@implementation NRReplayOverlay {
    NRBarState _display;
}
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
    view.pause=[view control:nil selector:@selector(pauseGame)];
    view.speed=[view control:nil selector:@selector(cycle)];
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
        name:BPPReplayClockChanged object:nil];
    return view;
}
- (UIButton *)control:(NSString *)text selector:(SEL)selector {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    b.tintColor=[UIColor colorWithRed:1 green:0.82 blue:0.46 alpha:1];
    if (text) [b setTitle:text forState:UIControlStateNormal];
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
    [self showPhase:_display.phase label:nil];
}
- (void)showPhase:(NRPhase)phase label:(NSString *)label {
    unsigned changes=NRBarUpdate(&_display,phase,self.clock,label);
    if (changes & NRClockEnabled) self.pause.enabled=self.speed.enabled=_display.controls.clock;
    if (changes & NRReplayEnabled) self.again.enabled=_display.controls.replay;
    if (changes & NRExitEnabled) self.leaveButton.enabled=_display.controls.exit;
    if (changes & NRPauseTitle) [self.pause setTitle:_display.pauseTitle forState:UIControlStateNormal];
    if (changes & NRSpeedTitle) [self.speed setTitle:_display.speedTitle forState:UIControlStateNormal];
    if (changes & NRStatusText) self.status.text=_display.status;
    if (changes & NRFront) [self.superview bringSubviewToFront:self];
}
@end
