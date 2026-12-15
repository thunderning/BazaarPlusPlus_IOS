#pragma once
#import "UnityRuntime.h"

// All inputs except NSData remain on Unity's main thread.
Object *NRLatest(void);
Object *NRCombat(Object *sequence);
NSArray<NSData *> *NREncode(Object *sequence, NSDictionary **summary, NSString **reason);
NSDictionary *NRRebuild(NSArray<NSData *> *parts, NSDictionary *expected, BOOL lobby, NSString **reason);
NSDictionary *NRDecodeSequence(NSArray *parts,NSDictionary *expected,BOOL lobby,NSString **why,Object **output);
