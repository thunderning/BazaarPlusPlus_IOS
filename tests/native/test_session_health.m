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

static void Check(BPPSessionHealth *session, int clean, int prevWarnings, int prevResets,
                  int warnings, int resets) {
    NSDictionary *fields = [session diagnosticFields];
    assert(fields.count == 7);
    for (id value in fields.allValues) assert([value isKindOfClass:NSNumber.class]);
    assert([[fields objectForKey:@"prevSessionClean"] intValue] == clean);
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
#ifdef __APPLE__
        NSString *suite = NSUUID.UUID.UUIDString;
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
#else
        NSUserDefaults *store = [MemoryDefaults new];
#endif
        BPPSessionHealth *first = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(first, 1, 0, 0, 0, 0);
        [first recordMemoryWarning];
        [first recordMemoryWarning];
        [first recordWebProcessReset];
        Check(first, 1, 0, 0, 2, 1);
        // Simulate an abrupt foreground exit without lifecycle callbacks.
        [store setInteger:345 forKey:@"BPPSessionHealthPeakMB"];
        BPPSessionHealth *second = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(second, 0, 2, 1, 0, 0);
        assert([[[second diagnosticFields] objectForKey:@"prevPeakMB"] intValue] == 345);
        [second setClean:YES];
        [second recordWebProcessReset];
        BPPSessionHealth *third = [[BPPSessionHealth alloc] initWithDefaults:store];
        Check(third, 1, 0, 1, 0, 0);
        [third setClean:YES];
        [third setClean:NO];
        Check([[BPPSessionHealth alloc] initWithDefaults:store], 0, 0, 0, 0, 0);
#ifdef __APPLE__
        [store removePersistentDomainForName:suite];
#endif
    }
    return 0;
}
