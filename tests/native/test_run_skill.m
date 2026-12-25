#import "RunSkillStore.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        assert(BPPSkillVisible(YES, YES, NO, YES));
        assert(!BPPSkillVisible(NO, YES, NO, YES));
        assert(!BPPSkillVisible(YES, YES, YES, YES));
        assert(!BPPSkillVisible(YES, NO, NO, YES));
        assert(!BPPSkillVisible(YES, YES, NO, NO));
        NSString *line = @"本局累计：+3 金币";
        NSString *once = BPPSkillText(@"说明",line);
        assert([once isEqual:@"说明\n本局累计：+3 金币"]);
        assert([BPPSkillText(once,line) isEqual:once]);
        assert([BPPSkillText(@"",line) isEqual:line]);
        assert([BPPSkillText(@"说明",nil) isEqual:@"说明"]);
        assert(!BPPSkillResumeID(nil,nil));
        assert(!BPPSkillResumeID(@" ",nil));
        assert(!BPPSkillResumeID(@"old",@"new"));
        assert([BPPSkillResumeID(@"current",nil) isEqual:@"current"]);
        assert([BPPSkillResumeID(@"current",@"current") isEqual:@"current"]);
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        assert([BPPSkillOverlayText(binding,1,@"a",@"说明",line) isEqual:once]);
        assert([BPPSkillOverlayText(binding,1,@"a",once,line) isEqual:once]);
        NSString *changed = BPPSkillOverlayText(binding,1,@"a",once,@"本局累计：+6 金币");
        assert([changed isEqual:@"说明\n本局累计：+6 金币"]);
        assert([BPPSkillOverlayText(binding,1,@"a",changed,nil) isEqual:@"说明"]);
        assert(!binding.count);
        BPPSkillOverlayText(binding,1,@"a",@"说明",line);
        assert([BPPSkillOverlayText(binding,2,@"a",once,line) isEqual:@"说明"]);
        BPPSkillOverlayText(binding,2,@"a",@"说明",line);
        assert([BPPSkillOverlayText(binding,2,@"b",once,line) isEqual:@"说明"]);
        assert([BPPSkillOverlayText(binding,3,@"b",@"新说明",line) isEqual:@"新说明\n本局累计：+3 金币"]);
        assert([BPPSkillOverlayText(binding,3,@"b",@"异步更新",line) isEqual:@"异步更新\n本局累计：+3 金币"]);
        assert([BPPSkillOverlayText(binding,3,@"b",@"原生已改写",nil) isEqual:@"原生已改写"]);
        assert(!binding.count);
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *file = BPPSkillPath(dir,@"abc"), *other = BPPSkillPath(dir,@"../other");
        assert([file.lastPathComponent isEqual:@"run-BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD.json"]);
        assert([other.stringByDeletingLastPathComponent isEqual:dir]);
        assert(!BPPSkillPath(dir,@"") && !BPPLoadSkills(file));
        assert(!BPPSaveSkills(nil,@"{}"));
        assert(BPPSaveSkills(file,@"{}") && BPPSaveSkills(other,@"bad"));
        assert(!BPPLoadSkills(other));
        NSString *json = @"{\"MessageIds\":[\"sim:1\"]}";
        assert(BPPSaveSkills(file,json));
        assert([BPPLoadSkills(file) isEqual:json]);
        assert(!BPPSaveSkills([file stringByAppendingPathComponent:@"not-a-dir"],json));
        BPPPruneSkills(file);
        assert([BPPLoadSkills(file) isEqual:json]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:other]);
        assert([NSFileManager.defaultManager removeItemAtPath:dir error:NULL]);
    }
    return 0;
}
