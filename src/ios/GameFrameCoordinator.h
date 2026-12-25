#pragma once

#import "UnityRuntime.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GameFrameSnapshot : NSObject
@property(nonatomic) NSTimeInterval now;
@property(nonatomic) BOOL isLowFreq;
@property(nonatomic) BOOL isFallbackTick;
@property(nonatomic, nullable) ClassInfo *dataClass;
@property(nonatomic, nullable) Object *appState;
@property(nonatomic, nullable) Object *currentState;
@property(nonatomic, nullable) Object *run;
@property(nonatomic, nullable) Object *player;
@property(nonatomic, nullable) Object *tooltipParent;
@property(nonatomic, nullable) Object *primaryController;
@property(nonatomic) BOOL primaryVisible;
@property(nonatomic, nullable) Object *primaryCurrentCard;
@property(nonatomic) BOOL isInCombat;
@property(nonatomic, copy, nullable) NSString *role;
@property(nonatomic) BOOL combat;
@property(nonatomic) BOOL endOfRun;
@property(nonatomic) BOOL clockInRun;
@property(nonatomic) BOOL isReplay;
@property(nonatomic) BOOL hasPopupManager;
@property(nonatomic, nullable) Object *mobileSkillOverlay;
@property(nonatomic) BOOL hasPopup;
@property(nonatomic) BOOL isSettingsOpen;
@property(nonatomic) BOOL inspecting;
@property(nonatomic) BOOL changing;
@property(nonatomic, copy, nullable) NSString *activeScene;
@property(nonatomic, copy) NSString *chgReason;
@property(nonatomic) BOOL settingsAnchorAvailable;
@property(nonatomic) BOOL settingsInRun;
@property(nonatomic) BOOL inGameScene;
@end

NSString * _Nullable EncounterRoleForAppState(Object * _Nullable appState);

@interface GameFrameCoordinator : NSObject
+ (instancetype)sharedCoordinator;

@property(nonatomic, readonly) BOOL hasCanvasCallback;
@property(nonatomic, copy, nullable) BOOL (^inspectingProvider)(void);
@property(nonatomic, copy, nullable) void (^onCanvasCallbackStatus)(BOOL ready);
@property(nonatomic, copy, nullable) void (^onFrame)(GameFrameSnapshot *snapshot);

- (void)start;
- (void)requestFightHistory;

- (BOOL)shouldScanSettingsWithMounted:(BOOL)isMounted
                                  now:(NSTimeInterval)now
                      hasPopupManager:(BOOL)hasPopupManager
                       isSettingsOpen:(BOOL)isSettingsOpen;

- (BOOL)shouldRefreshEncounterInventoryForSnapshot:(GameFrameSnapshot *)snapshot
                                     tooltipActive:(BOOL)tooltipActive;

- (BOOL)shouldPrewarmEnchantmentsForSnapshot:(GameFrameSnapshot *)snapshot
                                 enchantAlways:(BOOL)enchantAlways
                           sceneEnchantDefault:(BOOL)sceneEnchantDefault;
@end

NS_ASSUME_NONNULL_END
