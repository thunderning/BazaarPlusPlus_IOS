#import "UnityRuntime.h"

@interface ItemPreviewView : NSObject
@property(nonatomic) BOOL upgradeOn;
@property(nonatomic) BOOL enchantOn;
@property(nonatomic, readonly) BOOL hasLayout;
- (instancetype)initWithScroll:(Object *)scroll fontSource:(Object *)fontSource switchSprite:(Object *)sprite;
- (BOOL)belongsTo:(Object *)content;
- (void)showUpgrade:(NSString *)upgrade enchantment:(NSString *)enchantment;
- (void)syncLayoutWithContent;
- (void)invalidateLayout;
- (void)remove;
@end
