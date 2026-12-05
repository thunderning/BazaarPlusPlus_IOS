#import "UnityRuntime.h"

@interface ItemPreviewView : NSObject
@property(nonatomic) BOOL upgradeOn;
@property(nonatomic) BOOL enchantOn;
- (instancetype)initWithContent:(Object *)content fontSource:(Object *)fontSource switchSprite:(Object *)sprite;
- (BOOL)belongsTo:(Object *)content;
- (void)showUpgrade:(NSString *)upgrade enchantment:(NSString *)enchantment;
- (void)remove;
@end
