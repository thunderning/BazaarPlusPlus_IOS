#pragma once
#import <Foundation/Foundation.h>

NSString *BPPSkillPath(NSString *directory, NSString *run);
NSString *BPPLoadSkills(NSString *path);
BOOL BPPSaveSkills(NSString *path, NSString *json);
void BPPPruneSkills(NSString *path);
BOOL BPPSkillVisible(BOOL enabled, BOOL live, BOOL replay, BOOL equipped);
NSString *BPPSkillResumeID(NSString *cached, NSString *network);
NSString *BPPSkillOverlayText(NSMutableDictionary *binding, int32_t version, NSString *instance,
                              NSString *current, NSString *line);
NSString *BPPSkillText(NSString *native, NSString *line);
