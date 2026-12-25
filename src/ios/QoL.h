#include <math.h>
#import <Foundation/Foundation.h>

#define EnableRunSkillImpact @"EnableRunSkillImpact"
BOOL BPPRunSkillPreference(NSUserDefaults *defaults);
#define BPPNames @"BPPBilingualNames"
#define BPPFrames @"BPPFramePriority"
#define BPPRankDisplayMode @"BPPRankDisplayMode"
int BPPRankPreference(NSUserDefaults *defaults);
#define BPPScale @"BPPRenderScale"

// GCHandle is uintptr_t. Keep the full pointer width across NSNumber storage.
static inline uintptr_t BPPHandleFromNumber(NSNumber *number) {
    return number ? (uintptr_t)number.unsignedLongLongValue : 0;
}

BOOL BPPFramesPreference(NSUserDefaults *defaults);

static inline int ScalePercent(NSInteger n) {
    return n == 80 || n == 67 || n == 50 ? (int)n : 100;
}
typedef struct {
    float labelMinY, labelMaxY, choiceMinX, choiceMaxX, choiceMinY, choiceMaxY;
} BPPDropdownRowLayout;

static inline BPPDropdownRowLayout BPPDropdownLayout(void) {
    return (BPPDropdownRowLayout){.64f, 1, 0, .40f, 0, .58f};
}

static inline float BPPDropdownWidth(float nativeControl, float sectionWidth) {
    if (nativeControl > 0 && sectionWidth > 0 && nativeControl <= sectionWidth * .60f) return nativeControl;
    if (sectionWidth > 0) return sectionWidth * BPPDropdownLayout().choiceMaxX;
    return nativeControl > 0 ? nativeControl : 0;
}

static inline float BPPDropdownGroupHeight(float rowHeight, float spacing, NSUInteger count) {
    if (count == 0 || rowHeight <= 0) return 0;
    float gap = spacing > 0 ? spacing : 0;
    return rowHeight * (float)count + gap * (float)(count - 1);
}

static inline float BPPDropdownRowHeight(float toggle, float nativeRow, float controlHeight, BOOL stacked) {
    if (stacked && controlHeight > 0 && nativeRow >= fmaxf(controlHeight * 1.25f, 40.f)) return nativeRow;
    if (nativeRow >= toggle * 2.f) return nativeRow;
    return toggle * 2.1f;
}

static inline int BPPChoiceValue(int row, int index) {
    static const int scales[] = {100, 80, 67, 50};
    if (row == 2 && index >= 0 && index < 4) return scales[index];
    if (row == 4 && index >= 0 && index < 6) return index;
    if (row == 3 && index >= 0 && index < 3) return index;
    return -1;
}

static inline int BPPChoiceIndex(int row, NSInteger value) {
    for (int i = 0; i < 6; ++i)
        if (value >= 0 && BPPChoiceValue(row, i) == value) return i;
    return 0;
}

static inline NSArray<NSString *> *BPPChoiceOptions(int row, NSString *language) {
    if (row == 2) return @[@"100%", @"80%", @"67%", @"50%"];
    NSString *lang = language.lowercaseString;
    if (row == 4) {
        if ([lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"])
            return @[@"預設", @"雙徽章", @"總榜雙顯", @"英雄分", @"無人知曉", @"戰力爆表"];
        if (!lang.length || [lang hasPrefix:@"zh"])
            return @[@"默认", @"双徽章", @"总榜双显", @"英雄分", @"无人知晓", @"战力爆表"];
        return @[@"Default", @"Dual emblems", @"Overall + rating", @"Hero rating", @"Hidden", @"999999"];
    }
    if (row != 3) return @[];
    if ([lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"])
        return @[@"智能（擋住就換左側）", @"右側（原版）", @"始終左側"];
    if (!lang.length || [lang hasPrefix:@"zh"])
        return @[@"智能（挡住就换左侧）", @"右侧（原版）", @"始终左侧"];
    return @[@"Auto (left when covering)", @"Right (native)", @"Always left"];
}

static inline int NextScale(NSInteger n) {
    switch (ScalePercent(n)) {
        case 100: return 80;
        case 80: return 67;
        case 67: return 50;
        default: return 100;
    }
}
static inline int CapChange(BOOL enabled, BOOL adaptive, BOOL capped, BOOL held) {
    if (!enabled) return held ? 1 : 0;
    return !adaptive && capped ? -1 : 0;
}
static inline int FrameTarget(BOOL sync, int refresh, int preference) {
    return sync ? refresh : MAX(0, MIN(preference, 120));
}
static inline NSNumber *QoLSavedTiming(NSNumber *saved, float current) {
    return saved ?: @(current);
}

NSString *QoLAppendMissing(NSString *base, NSString *missing);
NSString *QoLTitle(NSString *base, NSString *english);
NSString *QoLReward(NSString *base, NSString *passive, NSString *active);
NSString *QoLBase(NSString *current, NSString *original, NSString *written);
NSString *QoLMissing(NSSet *present, NSString *language);
