#import "NetworkLatencyView.h"
#import "NetworkLatency.h"

@implementation BPPNetworkLatencyView {
    BPPNetworkLatency *_probe;
    BPPLatencyLocale _locale;
    BPPLatencySample _sample;
    UIView *_card;
    UILabel *_title, *_ping, *_node;
    UITapGestureRecognizer *_outside;
    NSTimer *_dismiss;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.hidden = YES;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.backgroundColor = UIColor.clearColor;
    [self addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    _card = [UIView new];
    _card.hidden = YES;
    _card.backgroundColor = [UIColor colorWithRed:.13 green:.09 blue:.07 alpha:.97];
    _card.layer.cornerRadius = 10;
    _card.layer.borderWidth = 1.5;
    _card.layer.borderColor = [UIColor colorWithRed:.72 green:.49 blue:.28 alpha:1].CGColor;
    _title = [UILabel new];
    _ping = [UILabel new];
    _node = [UILabel new];
    for (UILabel *label in @[_title, _ping, _node]) {
        label.textColor = [UIColor colorWithRed:1 green:.89 blue:.71 alpha:1];
        label.font = [UIFont systemFontOfSize:label == _node ? 13 : 15 weight:UIFontWeightSemibold];
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = .7;
        [_card addSubview:label];
    }
    [self addSubview:_card];
    _outside = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(outside:)];
    _outside.cancelsTouchesInView = NO;
    _outside.delaysTouchesEnded = NO;
    _probe = [BPPNetworkLatency new];
    __weak typeof(self) weakSelf = self;
    _probe.onSample = ^(BPPLatencySample sample, BOOL stale) {
        [weakSelf display:sample stale:stale];
    };
    return self;
}

- (void)display:(BPPLatencySample)sample stale:(BOOL)stale {
    _sample = sample;
    self.alpha = stale ? .5 : 1;
    [self setNeedsDisplay];
    static NSString *const titles[][3] = {
        {@"Checking connection…", @"正在检测网络…", @"正在檢測網路…"},
        {@"Connection is good", @"网络通畅", @"網路順暢"},
        {@"Connection is slow", @"网络偏慢", @"網路偏慢"},
        {@"Connection is poor", @"网络很卡", @"網路很卡"},
        {@"Can't reach the server", @"连不上服务器", @"連不上伺服器"},
        {@"Server is having trouble", @"服务器暂时异常", @"伺服器暫時異常"}
    };
    static NSString *const errors[][3] = {
        {@"--", @"--", @"--"}, {@"Timeout", @"超时", @"逾時"}, {@"Offline", @"离线", @"離線"},
        {@"HTTP error", @"HTTP 异常", @"HTTP 異常"}, {@"Transport error", @"传输异常", @"傳輸異常"}
    };
    _title.text = titles[sample.failure == BPPHttpError ? 5 : BPPLatencyClassify(sample)][_locale];
    _ping.text = sample.ms ? [NSString stringWithFormat:@"%d ms", sample.ms] : errors[sample.failure][_locale];
    const char *city = BPPEdgeCity(sample.pop, _locale);
    NSString *name = city ? [NSString stringWithUTF8String:city] : nil;
    NSString *pop = sample.pop[0] ? [NSString stringWithUTF8String:sample.pop] : @"--";
    NSString *node = name ? [NSString stringWithFormat:@"%@ · %@", name, pop] : pop;
    _node.text = [@"Cloudflare   " stringByAppendingString:node];
    self.accessibilityLabel = [NSString stringWithFormat:@"%@, %@, %@", _title.text, _ping.text, _node.text];
}

- (void)drawRect:(CGRect)rect {
    int bars = BPPLatencyBars(BPPLatencyClassify(_sample));
    UIColor *color = bars == 3 ? UIColor.systemGreenColor : bars == 2 ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    CGContextSetShadowWithColor(UIGraphicsGetCurrentContext(), CGSizeMake(0, 1), 2, UIColor.blackColor.CGColor);
    CGFloat left = CGRectGetMidX(self.bounds) - 12, bottom = CGRectGetMidY(self.bounds) + 9.5;
    for (int i = 0; i < 3; i++) {
        [(i < bars ? color : [UIColor colorWithWhite:1 alpha:.44]) setFill];
        CGFloat height = 7 + 6 * i;
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(left + 9 * i, bottom - height, 6, height)
                                    cornerRadius:1.5] fill];
    }
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return [super pointInside:point withEvent:event] || (!_card.hidden && CGRectContainsPoint(_card.frame, point));
}

- (void)outside:(UITapGestureRecognizer *)tap {
    if (![self pointInside:[tap locationInView:self] withEvent:nil]) [self closeCard];
}

- (void)closeCard {
    [_dismiss invalidate];
    _dismiss = nil;
    [_outside.view removeGestureRecognizer:_outside];
    _card.hidden = YES;
}

- (void)toggle {
    if (!_card.hidden) { [self closeCard]; return; }
    _card.hidden = NO;
    [self.window bringSubviewToFront:self];
    [self.window addGestureRecognizer:_outside];
    __weak typeof(self) weakSelf = self;
    _dismiss = [NSTimer scheduledTimerWithTimeInterval:4 repeats:NO block:^(NSTimer *timer) {
        [weakSelf closeCard];
    }];
}

- (void)showLayout:(BPPLatencyLayout)layout language:(NSString *)language {
    if (!layout.valid) {
        self.hidden = YES;
        [self closeCard];
        [_probe setVisible:NO];
        return;
    }
    NSString *lang = language.lowercaseString;
    _locale = [lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"] ?
        BPPTraditional : (!lang.length || [lang hasPrefix:@"zh"] ? BPPSimplified : BPPEnglish);
    BPPRect hit = layout.hit, card = layout.card;
    self.frame = CGRectMake(hit.x, hit.y, hit.width, hit.height);
    _card.frame = CGRectMake(card.x - hit.x, card.y - hit.y, card.width, card.height);
    _title.frame = CGRectMake(12, 9, card.width - 24, 22);
    _ping.frame = CGRectMake(12, 35, card.width - 24, 22);
    _node.frame = CGRectMake(12, 60, card.width - 24, 22);
    self.hidden = NO;
    [_probe setVisible:YES];
    [self display:_sample stale:self.alpha < 1];
}
@end
