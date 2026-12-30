#import "NetworkLatencyView.h"
#import "NetworkLatency.h"

static UIColor *RGB(int r, int g, int b, CGFloat alpha) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:alpha];
}

static UIColor *Ink(void) { return RGB(245, 227, 186, 1); }
static UIColor *InkMuted(void) { return RGB(176, 161, 135, 1); }
static UIColor *InkSoft(void) { return RGB(199, 178, 145, 1); }
static UIColor *RuleStrong(CGFloat alpha) { return RGB(184, 138, 61, alpha); }
static UIColor *Outline(CGFloat alpha) { return RGB(13, 9, 5, alpha); }
static UIColor *Failure(CGFloat alpha) { return RGB(230, 102, 79, alpha); }

static UIColor *TierColor(BPPLatencyTier tier, BOOL text) {
    switch (tier) {
        case BPPGood: return text ? Ink() : RGB(158, 204, 138, 1);
        case BPPSlow: return RGB(235, 158, 87, 1);
        case BPPBad: case BPPError: return Failure(1);
        case BPPWaiting: return InkMuted();
    }
}

static void DrawBars(CGContextRef ctx, const CGRect *rects, int count, UIColor *color) {
    CGContextSetFillColorWithColor(ctx, color.CGColor);
    for (int i = 0; i < count; ++i) {
        CGFloat radius = rects[i].size.width * .5;
        CGPathRef path = CGPathCreateWithRoundedRect(rects[i], radius, radius, NULL);
        CGContextAddPath(ctx, path);
        CGPathRelease(path);
    }
    CGContextFillPath(ctx);
}

static void DrawSignalIcon(CGContextRef ctx, CGRect box, int bars, BPPLatencyTier tier,
                           BOOL includeHalo, BOOL isPopover) {
    // Normalized bounds in the 64x64 signal artwork.
    static const CGRect halo[] = {
        {{.0938, .5625}, {.2188, .3750}},
        {{.3906, .3438}, {.2188, .5938}},
        {{.6875, .0938}, {.2188, .8438}}
    };
    static const CGRect track[] = {
        {{.1094, .5781}, {.1875, .3125}},
        {{.4062, .3594}, {.1875, .5312}},
        {{.7031, .1094}, {.1875, .7812}}
    };
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, box.origin.x, box.origin.y);
    CGContextScaleCTM(ctx, box.size.width, box.size.height);
    if (includeHalo) DrawBars(ctx, halo, 3, Outline(.65));
    UIColor *base = tier == BPPError ? Failure(isPopover ? .40 : .42)
        : isPopover ? [Ink() colorWithAlphaComponent:.22] : RGB(232, 236, 242, .34);
    DrawBars(ctx, track, 3, base);
    if (bars > 0) DrawBars(ctx, track, MIN(bars, 3), TierColor(tier, NO));
    CGContextRestoreGState(ctx);
}

@interface BPPLatencySignalView : UIView
- (instancetype)initForPopover:(BOOL)popover;
- (void)showTier:(BPPLatencyTier)tier;
@end

@implementation BPPLatencySignalView {
    BOOL _popover;
    BPPLatencyTier _tier;
}

- (instancetype)initForPopover:(BOOL)popover {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _popover = popover;
    self.userInteractionEnabled = NO;
    self.opaque = NO;
    self.contentMode = UIViewContentModeRedraw;
    return self;
}

- (void)showTier:(BPPLatencyTier)tier {
    _tier = tier;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    DrawSignalIcon(UIGraphicsGetCurrentContext(), self.bounds, BPPLatencyBars(_tier), _tier, !_popover, _popover);
}
@end

static UILabel *CardLabel(UIView *card, CGFloat size, UIFontWeight weight, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = [UIFont systemFontOfSize:size weight:weight];
    label.textColor = color;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = .65;
    [card addSubview:label];
    return label;
}

static NSAttributedString *RowValue(NSString *value, UIColor *color, UIFont *font, NSString *suffix) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:value
        attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color}];
    if (suffix.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:suffix
            attributes:@{NSFontAttributeName:[UIFont systemFontOfSize:11], NSForegroundColorAttributeName:InkMuted()}]];
    }
    return text;
}

@implementation BPPNetworkLatencyView {
    BPPNetworkLatency *_probe;
    BPPLatencyLocale _locale;
    BPPLatencySample _sample;
    BOOL _stale;
    BPPLatencySignalView *_badge, *_header;
    UIView *_card, *_divider;
    CALayer *_inner;
    CGRect _cardBox;
    UILabel *_title, *_tip, *_pingKey, *_ping, *_nodeKey, *_node;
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
    _badge = [[BPPLatencySignalView alloc] initForPopover:NO];
    [self addSubview:_badge];
    _card = [UIView new];
    _card.hidden = YES;
    _card.backgroundColor = RGB(17, 11, 6, .96);
    _card.layer.cornerRadius = 8;
    _card.layer.borderWidth = 1;
    _card.layer.borderColor = RuleStrong(.85).CGColor;
    _card.layer.shadowColor = Outline(1).CGColor;
    _card.layer.shadowOpacity = .55;
    _card.layer.shadowRadius = 8;
    _card.layer.shadowOffset = CGSizeMake(0, 3);
    _inner = [CALayer layer];
    _inner.cornerRadius = 6;
    _inner.borderWidth = .5;
    _inner.borderColor = RuleStrong(.24).CGColor;
    _inner.actions = @{@"bounds": NSNull.null, @"position": NSNull.null};
    [_card.layer addSublayer:_inner];
    _header = [[BPPLatencySignalView alloc] initForPopover:YES];
    _header.frame = CGRectMake(13.5, 13.5, 17, 17);
    [_card addSubview:_header];
    _title = CardLabel(_card, 14.5, UIFontWeightSemibold, Ink());
    _tip = CardLabel(_card, 11.5, UIFontWeightRegular, InkSoft());
    _divider = [UIView new];
    _divider.backgroundColor = RuleStrong(.32);
    [_card addSubview:_divider];
    _pingKey = CardLabel(_card, 12.5, UIFontWeightRegular, InkMuted());
    _nodeKey = CardLabel(_card, 12.5, UIFontWeightRegular, InkMuted());
    _ping = CardLabel(_card, 13, UIFontWeightSemibold, InkMuted());
    _node = CardLabel(_card, 12.5, UIFontWeightRegular, InkSoft());
    _ping.textAlignment = _node.textAlignment = NSTextAlignmentRight;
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

- (void)layoutCardWithTip:(BOOL)hasTip {
    CGRect frame = _cardBox;
    if (!hasTip) frame.size.height = 102;
    _card.frame = frame;
    _inner.frame = CGRectInset(_card.bounds, 2.5, 2.5);
    CGFloat width = frame.size.width, divTop = hasTip ? 58 : 41;
    _title.frame = CGRectMake(38, 10, width - 53, 22);
    _tip.hidden = !hasTip;
    _tip.frame = CGRectMake(38, 33, width - 53, 18);
    _divider.frame = CGRectMake(15, divTop, width - 30, 1);
    _pingKey.frame = CGRectMake(15, divTop + 7, 54, 22);
    _nodeKey.frame = CGRectMake(15, divTop + 29, 54, 22);
    _ping.frame = CGRectMake(69, divTop + 7, width - 84, 22);
    _node.frame = CGRectMake(69, divTop + 29, width - 84, 22);
}

- (void)display:(BPPLatencySample)sample stale:(BOOL)stale {
    _sample = sample;
    _stale = stale;
    BPPLatencyTier tier = BPPLatencyClassify(sample);
    _badge.alpha = tier == BPPWaiting ? .72 : stale ? .60 : 1;
    [_badge showTier:tier];
    [_header showTier:tier];
    static NSString *const pingKeys[] = {@"Ping", @"延迟", @"延遲"};
    static NSString *const nodeKeys[] = {@"Node", @"节点", @"節點"};
    static NSString *const titles[][3] = {
        {@"Checking connection…", @"正在检测网络…", @"正在檢測網路…"},
        {@"Connection is good", @"网络通畅", @"網路順暢"},
        {@"Connection is slow", @"网络偏慢", @"網路偏慢"},
        {@"Connection is poor", @"网络很卡", @"網路很卡"},
        {@"Can't reach the server", @"连不上服务器", @"連不上伺服器"},
        {@"Server is having trouble", @"服务器暂时异常", @"伺服器暫時異常"}
    };
    static NSString *const tips[][3] = {
        {@"Try another network or proxy", @"可尝试切换网络或代理节点", @"可嘗試切換網路或代理節點"},
        {@"It should recover shortly", @"稍后会自动恢复", @"稍後會自動恢復"},
        {@"Check your network or proxy", @"请检查网络或代理", @"請檢查網路或代理"}
    };
    static NSString *const errors[][3] = {
        {@"Timeout", @"超时", @"逾時"}, {@"Offline", @"离线", @"離線"}, {@"Error", @"异常", @"異常"}
    };
    BOOL serverError = sample.failure == BPPHttpError;
    _title.text = titles[serverError ? 5 : tier][_locale];
    _title.textColor = TierColor(tier, YES);
    _tip.text = tier == BPPError ? tips[serverError ? 1 : 2][_locale] :
        (tier == BPPSlow || tier == BPPBad) ? tips[0][_locale] : nil;
    _pingKey.text = pingKeys[_locale];
    _nodeKey.text = nodeKeys[_locale];

    NSString *ping = @"--", *unit = nil;
    if (tier == BPPError) {
        int error = sample.failure == BPPTimeout ? 0 : sample.failure == BPPOffline ? 1 : 2;
        ping = errors[error][_locale];
    } else if (tier != BPPWaiting) {
        BOOL seconds = sample.ms >= 1000;
        ping = seconds ? [NSString stringWithFormat:@"%.1f", sample.ms / 1000.0]
                       : [NSString stringWithFormat:@"%d", sample.ms];
        unit = seconds ? @" s" : @" ms";
    }
    _ping.attributedText = RowValue(ping, _title.textColor, _ping.font, unit);

    const char *city = BPPEdgeCity(sample.pop, _locale);
    NSString *name = city ? @(city) : nil;
    NSString *pop = sample.pop[0] ? [NSString stringWithUTF8String:sample.pop] : nil;
    NSString *code = name && pop ? [NSString stringWithFormat:@" (%@)", pop] : nil;
    _node.attributedText = RowValue(name ?: pop ?: @"--", pop ? InkSoft() : InkMuted(), _node.font, code);
    [self layoutCardWithTip:_tip.text.length > 0];
    self.accessibilityLabel = [NSString stringWithFormat:@"%@, %@ %@, %@ %@",
        _title.text, _pingKey.text, _ping.text, _nodeKey.text, _node.text];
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
    CGFloat size = layout.iconSize;
    _badge.frame = CGRectMake(CGRectGetMidX(self.bounds) - size / 2, CGRectGetMidY(self.bounds) - size / 2, size, size);
    _cardBox = CGRectMake(card.x - hit.x, card.y - hit.y, card.width, card.height);
    [self display:_sample stale:_stale];
    self.hidden = NO;
    [_probe setVisible:YES];
}
@end
