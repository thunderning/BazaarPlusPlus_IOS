#pragma once
#import "UnityRuntime.h"

NSString *BPPHistoryInstance(Object *identifier);
NSDictionary *BPPHistoryRank(Object *response);
NSDictionary *BPPHistoryOpponentRank(Object *rank, Object *division, Object *rating);
