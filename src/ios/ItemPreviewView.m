#import "ItemPreviewView.h"

@interface ItemPreviewView ()
@property(nonatomic) UISwitch *upgrade;
@property(nonatomic) UISwitch *enchant;
@property(nonatomic) UILabel *upgradeLabel;
@property(nonatomic) UILabel *enchantmentLabel;
@property(nonatomic) UIScrollView *scroll;
@property(nonatomic) UIStackView *content;
@end

@implementation ItemPreviewView

static UIColor *TextColor(void) {
    return [UIColor colorWithRed:.98 green:.91 blue:.78 alpha:1];
}

static UILabel *TextLabel(void) {
    UILabel *label = [UILabel new];
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:14];
    label.textColor = TextColor();
    return label;
}

static UIStackView *SwitchRow(NSString *title, UISwitch *control) {
    UILabel *label = TextLabel();
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    label.isAccessibilityElement = NO;
    control.accessibilityLabel = title;
    control.onTintColor = [UIColor colorWithRed:.58 green:.36 blue:.13 alpha:1];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, control]];
    label.text = title;
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    [control setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return row;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor colorWithRed:.10 green:.07 blue:.04 alpha:.98];
    self.layer.cornerRadius = 11;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [UIColor colorWithRed:.54 green:.37 blue:.20 alpha:1].CGColor;
    self.clipsToBounds = YES;
    self.upgrade = [UISwitch new];
    self.enchant = [UISwitch new];
    self.upgradeLabel = TextLabel();
    self.enchantmentLabel = TextLabel();
    self.upgradeLabel.hidden = YES;
    self.enchantmentLabel.hidden = YES;
    self.scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
    self.scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self addSubview:self.scroll];

    self.content = [[UIStackView alloc] initWithArrangedSubviews:@[
        SwitchRow(@"升级预览", self.upgrade), SwitchRow(@"附魔效果", self.enchant),
        self.upgradeLabel, self.enchantmentLabel]];
    self.content.axis = UILayoutConstraintAxisVertical;
    self.content.spacing = 4;
    self.content.layoutMargins = UIEdgeInsetsMake(5, 12, 8, 12);
    self.content.layoutMarginsRelativeArrangement = YES;
    self.content.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scroll addSubview:self.content];
    UILayoutGuide *guide = self.scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.content.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [self.content.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
        [self.content.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [self.content.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [self.content.widthAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.widthAnchor],
    ]];
    return self;
}

- (void)setUpgradeText:(NSString *)text {
    self.upgradeLabel.text = text;
    self.upgradeLabel.hidden = !text.length;
}

- (void)setEnchantmentText:(NSAttributedString *)text {
    self.enchantmentLabel.attributedText = text;
    self.enchantmentLabel.hidden = !text.length;
}

- (void)resetScroll {
    self.scroll.contentOffset = CGPointZero;
}

- (void)positionInWindow:(UIWindow *)window description:(CGRect)description {
    if (!window) return;
    if (self.superview != window) {
        UIView *game = window.rootViewController.view;
        if (game.superview == window) [window insertSubview:self aboveSubview:game];
        else [window addSubview:self];
    }
    CGRect safe = UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets);
    CGRect column = CGRectIntersection(safe, description);
    BOOL anchored = !CGRectIsNull(column) && CGRectGetWidth(column) >= 160;
    CGFloat desiredWidth = anchored ? CGRectGetWidth(column) : MAX(188, CGRectGetWidth(safe) * .28);
    CGFloat width = MIN(CGRectGetWidth(safe) - 16, desiredWidth);
    CGSize size = [self.content systemLayoutSizeFittingSize:CGSizeMake(width, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = MIN(ceil(size.height), CGRectGetHeight(safe) * .65);
    CGFloat trailing = anchored ? MIN(CGRectGetMaxX(column), CGRectGetMaxX(safe) - 8) : CGRectGetMaxX(safe) - 8;
    CGFloat bottom = CGRectGetMaxY(safe) - 8;
    CGFloat top = anchored ? MIN(CGRectGetMaxY(column) + 4, bottom - height) : bottom - height;
    self.frame = CGRectMake(MAX(CGRectGetMinX(safe) + 8, trailing - width), top, width, height);
}
@end
