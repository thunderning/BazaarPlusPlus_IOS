#import "UnityRuntime.h"

typedef NSArray<NSString *> *(*BPPReadTags)(Object *, ClassInfo *);
void BPPTooltipExtras(Object *controller, Object *card, Object *data, Object *model,
    Object *enchant, Object *player, Object *passive, NSString *language, BPPReadTags readTags);
