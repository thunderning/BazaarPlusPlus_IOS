#import "NativeReplayOverlay.h"
#import "CombatClockView.h"

@interface NRReplayOverlay ()
@property(nonatomic) UIStackView *actions;
@property(nonatomic) UIButton *again,*leaveButton;
@property(nonatomic,copy) dispatch_block_t exitAction,replayAction;
@end

@implementation NRReplayOverlay

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return !self.hidden && CGRectContainsPoint(self.actions.frame,point);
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
    view.hidden=YES;
    view.exitAction=exit;
    view.replayAction=replay;
    view.leaveButton=[view control:@"退出回放" selector:@selector(leave)];
    view.again=[view control:@"重播" selector:@selector(replay)];
    UIStackView *actions=[[UIStackView alloc] initWithArrangedSubviews:@[view.leaveButton,view.again]];
    view.actions=actions;
    actions.translatesAutoresizingMaskIntoConstraints=NO;
    actions.spacing=6;
    [view addSubview:actions];
    [window addSubview:view];
    UILayoutGuide *guide=view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [actions.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:8],
        [actions.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-6],
    ]];
    return view;
}

- (UIButton *)control:(NSString *)text selector:(SEL)selector {
    UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];
    button.tintColor=[UIColor colorWithRed:1 green:0.82 blue:0.46 alpha:1];
    button.backgroundColor=[UIColor colorWithWhite:0.06 alpha:0.9];
    button.layer.cornerRadius=10;
    [button setTitle:text forState:UIControlStateNormal];
    [button addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
    // Greater-than constraints allow UIStackView to collapse just one control.
    NSLayoutConstraint *width=[button.widthAnchor constraintGreaterThanOrEqualToConstant:76];
    width.priority=UILayoutPriorityDefaultHigh;
    width.active=YES;
    [button.heightAnchor constraintEqualToConstant:44].active=YES;
    return button;
}

- (void)leave { if (!self.leaveButton.hidden) self.exitAction(); }
- (void)replay { if (!self.again.hidden) self.replayAction(); }

- (void)showControls:(NRControls)controls {
    if (self.again.hidden==!controls.replay && self.leaveButton.hidden==!controls.exit &&
        self.hidden==!(controls.replay || controls.exit)) return;
    self.again.hidden=!controls.replay;
    self.leaveButton.hidden=!controls.exit;
    self.hidden=!(controls.replay || controls.exit);
    [self ensureFront];
}

- (void)ensureFront {
    if (self.hidden) return;
    BOOL above=NO;
    for (UIView *view in self.superview.subviews) {
        if (above && ![view isKindOfClass:CombatClockView.class]) {
            [self.superview bringSubviewToFront:self];
            break;
        }
        if (view==self) above=YES;
    }
}
@end
