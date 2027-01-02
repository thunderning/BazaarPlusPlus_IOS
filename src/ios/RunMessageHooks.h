#pragma once
#import "UnityRuntime.h"

typedef enum { BPPInitialized, BPPStateSync, BPPGameSim, BPPCombatSim } BPPRunMessage;
typedef void (*BPPRunObserver)(BPPRunMessage kind, Object *message);
// Borrowed message. Subscribers must copy values synchronously.
BOOL BPPSubscribeRunMessages(BPPRunObserver observer);
void BPPInstallRunMessageHooks(void);
// Private nonvirtual dispatch only. The caller verifies owner, arity and parameter ABI.
BOOL BPPInstallPrivateVoidHook(const MethodInfo *method, void *replacement, void **originalSlot);
// Caller validates the exact non-generic animation signature, including Task return.
BOOL BPPInstallAnimationHook(const MethodInfo *method, void *replacement, void **originalSlot);
const char *BPPRunMessageHooksHealthStatus(void);
