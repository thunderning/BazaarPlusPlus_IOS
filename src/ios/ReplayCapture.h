#pragma once
#import "UnityRuntime.h"

// Main thread only. Only detached scalar records and diagnostic counts escape.
Object *BPPBoardSim(Object *board, BOOL *known);
NSData *BPPProjectSim(Object *sim, Object *replay, NSDictionary *sample, NSDictionary **templates,
                      unsigned *frames, BOOL *won, NSString **reason);
