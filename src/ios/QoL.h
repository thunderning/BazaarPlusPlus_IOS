#include <math.h>
#import <Foundation/Foundation.h>

#define BPPHapticsKey @"BPPHaptics"
BOOL BPPHapticsPreference(NSUserDefaults *defaults);
#define BPPNetworkLatencyKey @"BPPNetworkLatency"
BOOL BPPLatencyPreference(NSUserDefaults *defaults);
#define EnableRunSkillImpact @"EnableRunSkillImpact"
BOOL BPPRunSkillPreference(NSUserDefaults *defaults);
#define BPPNames @"BPPBilingualNames"
#define BPPFrames @"BPPFramePriority"
#define BPPRankDisplayMode @"BPPRankDisplayMode"
int BPPRankPreference(NSUserDefaults *defaults);
#define BPPFrameMode @"BPPFrameRateMode"
#define BPPPreviewSize @"BPPTouchPreviewTextSize"
enum { BPPModeRow = 5, BPPSizeRow, BPPExtraCount };
int BPPFramePreference(NSUserDefaults *defaults);
int BPPPreviewPercent(NSUserDefaults *defaults);
static inline float BPPScaledFontSize(float base, int percent) {
    return base * (percent / 100.0f);
}
#define BPPScale @"BPPRenderScale"

// GCHandle is uintptr_t. Keep the full pointer width across NSNumber storage.
static inline uintptr_t BPPHandleFromNumber(NSNumber *number) {
    return number ? (uintptr_t)number.unsignedLongLongValue : 0;
}

BOOL BPPFramesPreference(NSUserDefaults *defaults);

typedef struct { float width, height; } BPPSettingsSize;
// Zero size disables the hit area until both transforms have usable geometry.
BPPSettingsSize BPPToggleHitSize(float width, float height, float rowX, float rowY,
                                 float controlX, float controlY);
typedef struct {
    float x, y, width, height;
    BPPSettingsSize hit;
} BPPToggleHitCache;
BOOL BPPToggleHitMatches(BPPToggleHitCache previous, BPPToggleHitCache current);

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
    static const int sizes[] = {75, 90, 100};
    if (row == BPPSizeRow && index >= 0 && index < 3) return sizes[index];
    if (row == BPPModeRow && index >= 0 && index < 4) return index;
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
    if (row == BPPSizeRow) return @[@"75%", @"90%", @"100%"];
    NSString *lang = language.lowercaseString;
    if (row == BPPModeRow) {
        if ([lang hasPrefix:@"zh-t"] || [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-hk"])
            return @[@"遊戲預設", @"30", @"自動（觸控60/靜止30）", @"60"];
        if (!lang.length || [lang hasPrefix:@"zh"])
            return @[@"游戏默认", @"30", @"自动（触控60/静止30）", @"60"];
        return @[@"Game default", @"30", @"Auto (touch 60 / idle 30)", @"60"];
    }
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
static inline BOOL BPPFrameControlEnabled(int request, BOOL priority) {
    return request > 0 || priority;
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
NSString *BPPScaleInnerSizes(NSString *value, int percent);
NSString *QoLReward(NSString *base, NSString *passive, NSString *active);
NSString *QoLBase(NSString *current, NSString *original, NSString *written);
NSString *QoLMissing(NSSet *present, NSString *language);
