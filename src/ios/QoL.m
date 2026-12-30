#import "QoL.h"
#include <float.h>

static float BPPHitExtent(float length, float rowScale, float controlScale) {
    if (!isfinite(length) || length <= 0 || !isfinite(rowScale) || rowScale == 0 ||
        !isfinite(controlScale) || controlScale == 0) return 0;
    double extent = length * fabs((double)rowScale) / fabs((double)controlScale);
    if (extent > FLT_MAX) return 0;
    // Round inward so a scaled edge never extends into the next row.
    float result = (float)extent;
    return result > extent ? nextafterf(result, 0) : result;
}

BPPSettingsSize BPPToggleHitSize(float width, float height, float rowX, float rowY,
                                 float controlX, float controlY) {
    float w = BPPHitExtent(width, rowX, controlX);
    float h = BPPHitExtent(height, rowY, controlY);
    return w > 0 && h > 0 ? (BPPSettingsSize){w, h} : (BPPSettingsSize){0};
}

BOOL BPPToggleHitMatches(BPPToggleHitCache previous, BPPToggleHitCache current) {
    return isfinite(current.x) && isfinite(current.y) &&
        isfinite(current.width) && current.width > 0 && isfinite(current.height) && current.height > 0 &&
        isfinite(current.hit.width) && current.hit.width > 0 &&
        isfinite(current.hit.height) && current.hit.height > 0 &&
        previous.x == current.x && previous.y == current.y &&
        previous.width == current.width && previous.height == current.height &&
        previous.hit.width == current.hit.width && previous.hit.height == current.hit.height;
}

static int ChoicePreference(NSUserDefaults *defaults, NSString *key, int row) {
    id value = [defaults objectForKey:key];
    if ([value isKindOfClass:NSNumber.class]) {
        int index = BPPChoiceIndex(row, [value integerValue]);
        if ([value isEqualToNumber:@(BPPChoiceValue(row, index))]) return BPPChoiceValue(row, index);
    }
    return BPPChoiceValue(row, 0);
}

int BPPFramePreference(NSUserDefaults *defaults) {
    return ChoicePreference(defaults, BPPFrameMode, BPPModeRow);
}

int BPPPreviewPercent(NSUserDefaults *defaults) {
    return ChoicePreference(defaults, BPPPreviewSize, BPPSizeRow);
}

int BPPRankPreference(NSUserDefaults *defaults) {
    id value = [defaults objectForKey:BPPRankDisplayMode];
    return [value isKindOfClass:NSNumber.class] ? BPPChoiceIndex(4, [value integerValue]) : 0;
}
#include <math.h>

BOOL BPPHapticsPreference(NSUserDefaults *defaults) {
    return ![defaults objectForKey:BPPHapticsKey] || [defaults boolForKey:BPPHapticsKey];
}

BOOL BPPLatencyPreference(NSUserDefaults *defaults) {
    return ![defaults objectForKey:BPPNetworkLatencyKey] || [defaults boolForKey:BPPNetworkLatencyKey];
}

BOOL BPPRunSkillPreference(NSUserDefaults *defaults) {
    return ![defaults objectForKey:EnableRunSkillImpact] || [defaults boolForKey:EnableRunSkillImpact];
}

BOOL BPPFramesPreference(NSUserDefaults *defaults) {
    NSString *marker = @"BPPFramesHandleFixV1";
    if (![defaults boolForKey:marker]) {
        [defaults setBool:NO forKey:BPPFrames];
        [defaults setBool:YES forKey:marker];
    }
    return [defaults boolForKey:BPPFrames];
}

static NSString *Trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *QoLBase(NSString *current, NSString *original, NSString *written) {
    return [current isEqual:written] ? original : current;
}

NSString *QoLAppendMissing(NSString *base, NSString *missing) {
    if (!missing.length || [base containsString:missing]) return base;
    return Trim(base).length ? [base stringByAppendingFormat:@"\n%@", missing] : missing;
}

NSString *QoLTitle(NSString *base, NSString *english) {
    NSString *name = Trim(english);
    if (!Trim(base).length || !name.length || [Trim(base) isEqual:name]) return base;
    NSString *suffix = [NSString stringWithFormat:@"\n<size=52%%>%@</size>", name];
    return [base hasSuffix:suffix] ? base : [base stringByAppendingString:suffix];
}

static NSString *RewardLine(NSString *value) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
        if (Trim(part).length) [parts addObject:Trim(part)];
    return BPPScaleInnerSizes([parts componentsJoinedByString:@" "], 76);
}

NSString *BPPScaleInnerSizes(NSString *value, int percent) {
    if (percent == 100 || !value.length) return value;
    NSMutableString *text = [NSMutableString stringWithString:value];
    NSRegularExpression *sizes = [NSRegularExpression regularExpressionWithPattern:@"<size=([0-9]+)%>"
        options:NSRegularExpressionCaseInsensitive error:NULL];
    for (NSTextCheckingResult *match in [[sizes matchesInString:text options:0 range:NSMakeRange(0,text.length)] reverseObjectEnumerator]) {
        NSRange range = [match rangeAtIndex:1];
        double scaled = nearbyint([text substringWithRange:range].doubleValue * percent / 100.0);
        [text replaceCharactersInRange:range withString:[NSString stringWithFormat:@"%.0f", MAX(1., scaled)]];
    }
    return text;
}

NSString *QoLReward(NSString *base, NSString *passive, NSString *active) {
    if (!Trim(base).length) return base;
    NSMutableOrderedSet *lines = [NSMutableOrderedSet orderedSet];
    for (NSString *line in @[RewardLine(passive), RewardLine(active)])
        if (line.length) [lines addObject:line];
    if (!lines.count) return base;
    NSString *suffix = [NSString stringWithFormat:@"\n<size=76%%>%@</size>", [lines.array componentsJoinedByString:@" / "]];
    return [base hasSuffix:suffix] ? base : [Trim(base) stringByAppendingString:suffix];
}

NSString *QoLMissing(NSSet *present, NSString *language) {
    NSArray *tags = [@"Weapon Friend Aquatic Tool Vehicle Food Trap Toy Potion Reagent Relic Dragon Core Tech Dinosaur Apparel Property Loot Instrument Drone Ray" componentsSeparatedByString:@" "];
    BOOL traditional = [language hasPrefix:@"zh-t"];
    BOOL chinese = !language.length || [language hasPrefix:@"zh"];
    NSArray *names = !chinese ? tags : [(traditional ?
        @"武器 夥伴 水生 工具 載具 食物 陷阱 玩具 藥水 試劑 遺物 龍 核心 科技 恐龍 服飾 地產 戰利品 樂器 無人機 射線" :
        @"武器 伙伴 水生 工具 载具 食物 陷阱 玩具 药水 试剂 遗物 龙 核心 科技 恐龙 服饰 地产 战利品 乐器 无人机 射线") componentsSeparatedByString:@" "];
    NSMutableArray *missing = [NSMutableArray array];
    for (NSUInteger i = 0; i < tags.count; i++)
        if (![present containsObject:[tags objectAtIndex:i]]) [missing addObject:[names objectAtIndex:i]];
    if (!missing.count) return nil;
    return [(traditional ? @"尚缺類型： " : chinese ? @"尚缺类型： " : @"Missing Types: ")
        stringByAppendingString:[missing componentsJoinedByString:@", "]];
}
