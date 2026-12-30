#import "QoL.h"
#include <assert.h>
#include <float.h>

// Keep migration tests isolated from the test runner's persistent defaults.
@interface QoLTestDefaults : NSUserDefaults {
    NSMutableDictionary *values;
}
@end
@implementation QoLTestDefaults
- (id)objectForKey:(NSString *)key {
    return [values objectForKey:key];
}
- (BOOL)boolForKey:(NSString *)key {
    return [[values objectForKey:key] boolValue];
}
- (void)setObject:(id)obj forKey:(NSString *)key {
    if (!values) values = [NSMutableDictionary dictionary];
    [values setObject:obj forKey:key];
}
- (void)setBool:(BOOL)value forKey:(NSString *)key {
    if (!values) values = [NSMutableDictionary dictionary];
    [values setObject:@(value) forKey:key];
}
@end

static void testToggleHitSize(void) {
    BPPSettingsSize size = BPPToggleHitSize(320, 44, -2, 1, 0.5f, -2);
    assert(size.width == 1280 && size.height == 22);
    size = BPPToggleHitSize(320, 44, 1, 1, 1, 3);
    assert(size.width == 320 && size.height > 14 && size.height * 3.0 <= 44);
    float invalid[] = {0, -1, NAN, INFINITY, -INFINITY};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); i++) {
        for (int j = 0; j < 6; j++) {
            if (j >= 2 && invalid[i] == -1) continue;
            float args[] = {320, 44, 1, 1, 1, 1};
            args[j] = invalid[i];
            size = BPPToggleHitSize(args[0], args[1], args[2], args[3], args[4], args[5]);
            assert(size.width == 0 && size.height == 0);
        }
    }
    size = BPPToggleHitSize(320, 44, FLT_MAX, 1, FLT_MIN, 1);
    assert(size.width == 0 && size.height == 0);
}

static void testToggleHitCache(void) {
    BPPToggleHitCache cached = {-160, -22, 320, 44, BPPToggleHitSize(320, 44, 1, 1, 1, 1)};
    BPPToggleHitCache current = cached;
    assert(BPPToggleHitMatches(cached, current));
    current.hit = BPPToggleHitSize(320, 44, 2, 1, 1, 1);
    assert(!BPPToggleHitMatches(cached, current));
    current.hit = BPPToggleHitSize(320, 44, 1, 1, 1, 2);
    assert(!BPPToggleHitMatches(cached, current));
    current = cached;
    current.x += 1;
    assert(!BPPToggleHitMatches(cached, current));
    current = cached;
    current.y += 1;
    assert(!BPPToggleHitMatches(cached, current));

    BPPToggleHitCache empty = {0};
    assert(!BPPToggleHitMatches(empty, empty));
    current = cached;
    current.width = 0;
    assert(!BPPToggleHitMatches(current, current));
    current = cached;
    current.hit = BPPToggleHitSize(320, 44, 1, 1, 0, 1);
    assert(!BPPToggleHitMatches(current, current));
    current = cached;
    current.y = INFINITY;
    assert(!BPPToggleHitMatches(current, current));
}

int main(void) {
    testToggleHitSize();
    testToggleHitCache();
    @autoreleasepool {
        QoLTestDefaults *settings = [QoLTestDefaults new];
        assert(BPPFramePreference(settings) == 0 && BPPPreviewPercent(settings) == 75);
        assert(BPPScaledFontSize(39.f, BPPPreviewPercent(settings)) == 29.25f);
        assert(fabsf(BPPScaledFontSize(39.f, 90) - 35.1f) < .001f);
        assert(BPPScaledFontSize(40.95f, 100) == 40.95f);
        for (int row = BPPModeRow; row <= BPPSizeRow; ++row) {
            int count = row == BPPModeRow ? 4 : 3;
            for (NSString *lang in @[@"en", @"zh-Hans", @"zh-Hant"])
                assert(BPPChoiceOptions(row, lang).count == (NSUInteger)count);
            assert(BPPChoiceValue(row, -1) == -1 && BPPChoiceValue(row, count) == -1);
            for (int i = 0; i < count; ++i) {
                int value = BPPChoiceValue(row, i);
                assert(BPPChoiceIndex(row, value) == i);
                [settings setObject:@(value) forKey:row == BPPModeRow ? BPPFrameMode : BPPPreviewSize];
                assert((row == BPPModeRow ? BPPFramePreference(settings) : BPPPreviewPercent(settings)) == value);
            }
        }
        for (id bad in @[@(-1), @85, @90.5, @"100", @999]) {
            [settings setObject:bad forKey:BPPFrameMode];
            [settings setObject:bad forKey:BPPPreviewSize];
            assert(BPPFramePreference(settings) == 0 && BPPPreviewPercent(settings) == 75);
        }
        BPPDropdownRowLayout layout = BPPDropdownLayout();
        assert(layout.choiceMinX == 0 && layout.choiceMaxX >= .34f && layout.choiceMaxX <= .42f);
        assert(layout.choiceMinY == 0 && layout.choiceMaxY > 0);
        assert(layout.choiceMaxY < layout.labelMinY && layout.labelMinY < layout.labelMaxY);
        assert(layout.labelMaxY == 1);
        assert(BPPDropdownWidth(280, 950) == 280);
        assert(BPPDropdownWidth(570, 950) == 570);
        assert(BPPDropdownWidth(900, 950) == 950 * layout.choiceMaxX);
        assert(BPPDropdownWidth(0, 950) == 950 * layout.choiceMaxX);
        assert(BPPDropdownWidth(280, 0) == 280);
        assert(BPPDropdownWidth(0, 0) == 0);
        assert(BPPDropdownGroupHeight(92, 0, 2) == 184);
        assert(BPPDropdownGroupHeight(92, 12, 2) == 196);
        assert(BPPDropdownGroupHeight(92, -5, 2) == 184);
        assert(BPPDropdownGroupHeight(92, 12, 1) == 92);
        assert(BPPDropdownGroupHeight(92, 12, 0) == 0);
        assert(BPPDropdownGroupHeight(0, 12, 2) == 0);
        assert(BPPDropdownRowHeight(80, 92, 52, YES) == 92);
        assert(BPPDropdownRowHeight(80, 50, 52, YES) >= 160);
        assert(BPPDropdownRowHeight(80, 92, 52, NO) >= 160);
        assert(BPPDropdownRowHeight(80, 40, 0, YES) >= 160);
        assert(BPPDropdownRowHeight(80, 40, 24, YES) == 40);
        assert(BPPDropdownRowHeight(80, 39, 24, YES) >= 160);
        assert(BPPDropdownRowHeight(56, 86, 56, YES) == 86);
        assert(BPPDropdownRowHeight(56, 70, 56, YES) == 70);
        assert(BPPDropdownRowHeight(56, 69, 56, YES) >= 112);
        assert(BPPDropdownRowHeight(44, 118, 48, NO) == 118);
        assert(BPPDropdownRowHeight(44, 0, 48, NO) >= 88);
        assert(BPPDropdownRowHeight(60, 48, 48, NO) >= 120);
        assert(BPPDropdownRowHeight(60, 120, 48, NO) == 120);

        const int scales[] = {100, 80, 67, 50};
        for (int row = 2; row <= 4; row++) {
            int count = row == 2 ? 4 : row == 3 ? 3 : 6;
            for (int i = 0; i < count; i++) {
                int value = row == 2 ? scales[i] : i;
                assert(BPPChoiceValue(row, i) == value);
                assert(BPPChoiceIndex(row, value) == i);
            }
            assert(BPPChoiceValue(row, -1) == -1 && BPPChoiceValue(row, count) == -1);
            assert(BPPChoiceIndex(row, -1) == 0 && BPPChoiceIndex(row, 999) == 0);
            for (NSString *lang in @[@"zh-Hans", @"zh-Hant", @"en"]) {
                NSArray *options = BPPChoiceOptions(row, lang);
                assert(options.count == (NSUInteger)count);
                for (NSString *opt in options) assert(![opt containsString:@"?"]);
            }
        }
        assert([[BPPChoiceOptions(3, @"zh-Hant") lastObject] isEqual:@"始終左側"]);
        assert([[BPPChoiceOptions(3, @"zh-Hans") lastObject] isEqual:@"始终左侧"]);
        assert([[BPPChoiceOptions(3, @"en") lastObject] isEqual:@"Always left"]);
        uintptr_t handle = 0x0000000123456780ULL;
        assert(BPPHandleFromNumber(@(handle)) == 0x0000000123456780ULL);
        assert(BPPHandleFromNumber(nil) == 0 && BPPHandleFromNumber(@0) == 0);
        NSUserDefaults *defaults = [QoLTestDefaults new];
        assert(BPPLatencyPreference(defaults));
        [defaults setBool:NO forKey:BPPNetworkLatencyKey];
        assert(!BPPLatencyPreference(defaults));
        [defaults setBool:YES forKey:BPPNetworkLatencyKey];
        assert(BPPLatencyPreference(defaults));
        assert(BPPRankPreference(defaults) == 0 && ![defaults objectForKey:BPPRankDisplayMode]);
        assert(BPPDropdownGroupHeight(70, 5, 3) == 220);
        assert([[BPPChoiceOptions(4, @"zh-Hant") lastObject] isEqual:@"戰力爆表"]);
        assert([[BPPChoiceOptions(4, @"en") firstObject] isEqual:@"Default"]);
        assert(BPPRunSkillPreference(defaults));
        [defaults setBool:NO forKey:EnableRunSkillImpact];
        assert(!BPPRunSkillPreference(defaults));
        [defaults setBool:YES forKey:EnableRunSkillImpact];
        assert(BPPRunSkillPreference(defaults));
        [defaults setBool:YES forKey:BPPNames];
        [defaults setBool:YES forKey:BPPFrames];
        assert(!BPPFramesPreference(defaults));
        assert(![defaults boolForKey:BPPFrames] && [defaults boolForKey:@"BPPFramesHandleFixV1"]);
        assert([defaults boolForKey:BPPNames]);
        [defaults setBool:YES forKey:BPPFrames];
        assert(BPPFramesPreference(defaults));

        assert(ScalePercent(-1) == 100 && ScalePercent(101) == 100 && ScalePercent(0) == 100);
        assert(NextScale(100) == 80 && NextScale(80) == 67 && NextScale(67) == 50 && NextScale(50) == 100);
        assert(FrameTarget(YES, 144, 30) == 144 && FrameTarget(NO, 60, 144) == 120);
        assert(FrameTarget(NO, 60, -1) == 0 && FrameTarget(NO, 60, 45) == 45);
        assert(CapChange(BPPFrameControlEnabled(30, NO), NO, YES, NO) == -1);
        assert(CapChange(BPPFrameControlEnabled(60, NO), NO, YES, NO) == -1);
        assert(CapChange(BPPFrameControlEnabled(60, NO), YES, YES, NO) == 0);
        assert(CapChange(BPPFrameControlEnabled(0, YES), NO, YES, NO) == -1);
        assert(CapChange(BPPFrameControlEnabled(0, NO), NO, NO, YES) == 1);
        assert(CapChange(YES, YES, YES, NO) == 0 && CapChange(YES, NO, YES, NO) == -1);
        assert(CapChange(YES, NO, NO, YES) == 0 && CapChange(NO, NO, NO, YES) == 1);
        assert(CapChange(NO, NO, NO, NO) == 0);
        NSNumber *saved = QoLSavedTiming(nil, 33.25f);
        saved = QoLSavedTiming(saved, 8.33f);
        assert(saved.floatValue == 33.25f);
        assert(QoLSavedTiming(nil, 16.5f).floatValue == 16.5f);
        assert([QoLAppendMissing(nil, @"M") isEqual:@"M"]);
        assert([QoLAppendMissing(@"", @"M") isEqual:@"M"]);
        assert([QoLAppendMissing(@" \n\t", @"M") isEqual:@"M"]);
        assert([QoLAppendMissing(@"P", @"M") isEqual:@"P\nM"]);
        assert([QoLAppendMissing(@"P\nM", @"M") isEqual:@"P\nM"]);
        assert([QoLAppendMissing(@"P", nil) isEqual:@"P"]);
        NSString *title = QoLTitle(@"剑", @" Sword ");
        assert([title isEqual:@"剑\n<size=52%>Sword</size>"]);
        assert([QoLTitle(title, @"Sword") isEqual:title]);
        assert([QoLTitle(@"Sword", @" Sword ") isEqual:@"Sword"]);
        assert([QoLTitle(@"剑", nil) isEqual:@"剑"]);
        NSString *missing = QoLMissing([NSSet setWithObject:@"Weapon"], @"en");
        assert([missing hasPrefix:@"Missing Types: Friend, Aquatic"] && ![missing containsString:@"Merchant"]);
        assert([QoLMissing(nil, @"zh-tw") hasPrefix:@"尚缺類型： 武器"]);
        assert([QoLMissing(nil, @"zh-cn") hasPrefix:@"尚缺类型： 武器"]);
        NSString *inner = @"<size=85%>A</size>\n<size=100%>B</size><size=12>C</size>";
        assert([BPPScaleInnerSizes(inner, 75) isEqual:@"<size=64%>A</size>\n<size=75%>B</size><size=12>C</size>"]);
        assert([BPPScaleInnerSizes(inner, 90) isEqual:@"<size=76%>A</size>\n<size=90%>B</size><size=12>C</size>"]);
        assert([BPPScaleInnerSizes(inner, 100) isEqual:inner]);
        assert([QoLReward(@"Q", @"<size=80%>A</size>", nil) containsString:@"<size=61%>"]);
        NSString *text = QoLReward(@" Q ", @"A\nB", @" A B ");
        assert([text isEqual:@"Q\n<size=76%>A B</size>"]);
        assert([QoLReward(text, @"A B", nil) isEqual:text]);
        assert([QoLReward(@"Q", @"A", @"B") isEqual:@"Q\n<size=76%>A / B</size>"]);
        assert([QoLReward(@"Q", nil, nil) isEqual:@"Q"]);
        assert([QoLBase(text, @" Q ", text) isEqual:@" Q "]);
        assert([QoLBase(@"New", @" Q ", text) isEqual:@"New"]);
    }
    return 0;
}
