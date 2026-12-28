#import "SessionHealth.h"
#include <assert.h>

// Exercise NSUserDefaults scalar conversion without touching the user's defaults.
@interface MemoryDefaults : NSUserDefaults {
    NSMutableDictionary *_values;
}
@end
@implementation MemoryDefaults
- (id)objectForKey:(NSString *)key { return [_values objectForKey:key]; }
- (void)setObject:(id)value forKey:(NSString *)key {
    if (!_values) _values = [NSMutableDictionary new];
    [_values setObject:value forKey:key];
}
@end

static void Check(BPPSessionHealth *session, int clean, int background, int prevWarnings,
                  int prevResets, int warnings, int resets) {
    NSDictionary *fields = [session diagnosticFields];
    assert(fields.count == 8);
    for (id value in fields.allValues) assert([value isKindOfClass:NSNumber.class]);
    assert([[fields objectForKey:@"prevSessionClean"] intValue] == clean);
    assert([[fields objectForKey:@"prevInBackground"] intValue] == background);
    assert([[fields objectForKey:@"prevMemWarnings"] intValue] == prevWarnings);
    assert([[fields objectForKey:@"prevWebResets"] intValue] == prevResets);
    assert([[fields objectForKey:@"memWarnings"] intValue] == warnings);
    assert([[fields objectForKey:@"webResets"] intValue] == resets);
#ifndef __APPLE__
    assert(![[fields objectForKey:@"footprintMB"] intValue]);
#endif
}

int main(void) {
    @autoreleasepool {
        assert([BPPSessionHealthDiagnosticFields() isEqual:@{}]);
#ifdef __APPLE__
        NSString *suite = NSUUID.UUID.UUIDString;
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
#else
        NSUserDefaults *store = [MemoryDefaults new];
#endif
        BPPSessionHealth *first = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(first, 1, 0, 0, 0, 0, 0);
        [first recordMemoryWarning];
        [first recordMemoryWarning];
        [first recordWebProcessReset];
        Check(first, 1, 0, 0, 0, 2, 1);
        // Simulate an abrupt foreground exit without lifecycle callbacks.
        [store setInteger:345 forKey:@"BPPSessionHealthPeakMB"];
        BPPSessionHealth *second = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(second, 0, 0, 2, 1, 0, 0);
        assert([[[second diagnosticFields] objectForKey:@"prevPeakMB"] intValue] == 345);
        // A background reset must not turn an interrupted session into a clean exit.
        [second setInBackground:YES];
        [second recordWebProcessReset];
        BPPSessionHealth *third = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(third, 0, 1, 0, 1, 0, 0);
        assert(![store boolForKey:@"BPPSessionHealthInBackground"]);
        [third setInBackground:YES];
        [third setInBackground:NO];
        BPPSessionHealth *fourth = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(fourth, 0, 0, 0, 0, 0, 0);
        [fourth setInBackground:YES];
        [fourth setClean:YES];
        Check([[BPPSessionHealth alloc] initWithDefaults:store], 1, 1, 0, 0, 0, 0);
#ifdef __APPLE__
        [store removePersistentDomainForName:suite];
#endif
    }
    return 0;
}
