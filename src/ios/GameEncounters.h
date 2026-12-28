#import <Foundation/Foundation.h>

struct Il2CppObject;
NSString *ReadHistoryGameModeID(struct Il2CppObject *run);
NSDictionary *ReadHistoryPlayerAttributes(struct Il2CppObject *player);
NSDictionary *ReadHistoryLoadout(struct Il2CppObject *player);
NSString *ReadHistoryTooltip(NSDictionary *snapshot);
void InstallEncounterTooltips(void);
BOOL BPPTooltipWaitingForReveal(struct Il2CppObject *controller);
void BPPConcealDockTransition(struct Il2CppObject *controller, BOOL hidden);
NSDictionary *ReadTenWinRun(void);
void ItemTooltipTouchBegan(void);
extern NSNotificationName const BPPItemTooltipVisibilityChanged;
extern NSNotificationName const BPPShortcutHudChanged;
BOOL BPPDebugPerfHUDIsEnabled(void);
void BPPDebugPerfHUDSetEnabled(BOOL enabled);
const char *BPPTooltipFadeHealthStatus(void);
