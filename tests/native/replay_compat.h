// Use -include for the GNUstep capture fixture. Its runtime typedefs Method.
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#define Method BPPTestMethod
#import "UnityRuntime.h"
#undef Method
#endif
