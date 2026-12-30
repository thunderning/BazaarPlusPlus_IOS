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
static inline double BPPRenderedFPS(int32_t previous, int32_t current, double elapsed) {
    int64_t frames = (int64_t)current - previous;
    // Allow sampling jitter above 120 Hz, but reject discontinuities and counter resets.
    if (elapsed <= 0 || frames < 0 || frames > 240 * elapsed) return -1;
    return frames / elapsed;
}
static inline int BPPIdleFPS(int target, int preference, int maximum) {
    return target > 0 ? target : preference > 0 ? preference : maximum;
}
// The panel settles independently of WebView activity. Context/state transitions reset ownership checks.
bool BPPIdleDue(BPPIdleState *idle, double now, double touch, BPPDisplayContext context, uintptr_t state);
// Returns zero for no write. Caller commits ownership only after a successful setter.
int BPPIntervalRequest(BPPIdleState *idle, bool due, int fps, int current);

typedef struct { int original; bool held; } BPPSampleOverride;
int BPPSampleRequest(BPPSampleOverride *saved, bool limited, int current, int minimum);

typedef enum {
    BPPUploadBuffer, BPPMipmapLimit, BPPShadows, BPPShadowDistance, BPPSSAO, BPPUpscaling
} BPPQualityOption;
typedef struct { double original, written; bool held; } BPPQualityOverride;
// Commit the updated snapshot only if the corresponding write succeeds.
double BPPQualityRequest(BPPQualityOverride *saved, BPPQualityOption option, double current,
                         bool limited, bool priority, int scale, int linear);
