#import <Foundation/Foundation.h>

struct Il2CppObject;
NSDictionary *ReadHistoryLoadout(struct Il2CppObject *player);
void InstallEncounterTooltips(void);
NSDictionary *ReadTenWinRun(void);
void ItemTooltipTouchBegan(void);
extern NSNotificationName const BPPItemTooltipVisibilityChanged;
extern NSNotificationName const BPPShortcutHudChanged;
BOOL BPPDebugPerfHUDIsEnabled(void);
void BPPDebugPerfHUDSetEnabled(BOOL enabled);
