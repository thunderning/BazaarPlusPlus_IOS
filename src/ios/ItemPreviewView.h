#import "UnityRuntime.h"

@interface ItemPreviewView : NSObject
@property(nonatomic) BOOL upgradeOn;
@property(nonatomic) BOOL enchantOn;
- (instancetype)initWithContent:(Object *)content fontSource:(Object *)fontSource;
- (BOOL)belongsTo:(Object *)content;
- (void)showUpgrade:(NSString *)upgrade enchantment:(NSString *)enchantment;
- (void)remove;
@end
