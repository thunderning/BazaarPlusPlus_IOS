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
