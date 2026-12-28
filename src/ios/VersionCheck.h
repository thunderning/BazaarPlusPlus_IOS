#pragma once
#import <Foundation/Foundation.h>

// Main thread, driven by the live lobby snapshot.
void BPPVersionCheckOnLobbyIdle(void);
void BPPVersionCheckOnSettingsOpened(BOOL inRun);
NSString *BPPVersionCheckSettingsSummary(NSString *language);
void BPPVersionCheckDismissBanner(void);

// Safe on the diagnostic export queue.
NSDictionary *BPPVersionCheckDiagnosticFields(void);
