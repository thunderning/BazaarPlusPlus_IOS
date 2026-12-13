#pragma once
#import "UnityRuntime.h"

// Main thread only. Never follows an event source, target or card reference.
Object *BPPBoardSim(Object *board, BOOL *known);
NSData *BPPProjectSim(Object *sim, unsigned *frames, BOOL *won, NSString **reason);
