#pragma once
#import "UnityRuntime.h"

NSString *BPPHistoryProfileName(Object *value);
NSString *BPPHistoryOpponentAccount(Object *sim);
NSString *BPPHistoryInstance(Object *identifier);
NSDictionary *BPPHistoryRank(Object *response);
NSDictionary *BPPHistoryOpponentRank(Object *rank, Object *division, Object *rating);
