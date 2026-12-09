#import <Foundation/Foundation.h>

void InstallEncounterTooltips(void);
NSDictionary *ReadTenWinRun(void);
void ItemTooltipTouchBegan(void);
extern NSNotificationName const BPPItemTooltipVisibilityChanged;
extern NSNotificationName const BPPShortcutHudChanged;
BOOL BPPDebugPerfHUDIsEnabled(void);
void BPPDebugPerfHUDSetEnabled(BOOL enabled);
