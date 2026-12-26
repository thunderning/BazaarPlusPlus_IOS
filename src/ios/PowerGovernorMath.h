#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef enum { BPPGameFPS, BPPFixed30, BPPAutoFPS, BPPFixed60 } BPPFrameModeValue;
typedef enum { BPPProtected, BPPPlaying, BPPLobby, BPPPanel } BPPDisplayContext;
typedef struct {
    BPPDisplayContext context;
    uintptr_t state;
    double since;
    bool ownsInterval, yielded;
} BPPIdleState;

int BPPRequestedFPS(int mode, double idle, BPPDisplayContext context);
static inline int BPPIdleFPS(int target, int preference, int maximum) {
    return target > 0 ? target : preference > 0 ? preference : maximum;
}
bool BPPIdleDue(BPPIdleState *idle, double now, double touch, BPPDisplayContext context, uintptr_t state);
// Returns zero for no write. Caller commits ownership only after a successful setter.
int BPPIntervalRequest(BPPIdleState *idle, bool due, int fps, int current);

typedef struct { int original; bool held; } BPPSampleOverride;
int BPPSampleRequest(BPPSampleOverride *saved, bool limited, int current, int minimum);
