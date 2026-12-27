#import <Foundation/Foundation.h>

// Serial queue only. A nil tag starts a session with the given reason.
BOOL BPPDebugWrite(BOOL enabled, NSString *directory, NSString *build, NSMutableDictionary *recent,
                   NSTimeInterval now, NSString *tag, NSString *message);
