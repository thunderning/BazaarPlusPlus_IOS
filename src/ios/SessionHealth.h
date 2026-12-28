#pragma once
#import <Foundation/Foundation.h>

void BPPSessionHealthStart(void);
void BPPSessionHealthRecordMemoryWarning(void);
void BPPSessionHealthRecordWebProcessReset(void);
NSUInteger BPPSessionHealthSampleFootprint(void);
NSDictionary *BPPSessionHealthDiagnosticFields(void);

// One instance per launch. The defaults store can be isolated in host tests.
@interface BPPSessionHealth : NSObject {
    NSUserDefaults *_defaults;
    NSDictionary *_previous;
    NSUInteger _warnings, _resets, _peak;
    BOOL _clean, _inBackground;
}
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults;
- (void)setClean:(BOOL)clean;
- (void)setInBackground:(BOOL)inBackground;
- (void)recordMemoryWarning;
- (void)recordWebProcessReset;
- (NSDictionary *)diagnosticFields;
@end
