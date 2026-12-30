#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef enum { BPPWaiting, BPPGood, BPPSlow, BPPBad, BPPError } BPPLatencyTier;
typedef enum { BPPNoFailure, BPPTimeout, BPPOffline, BPPHttpError, BPPTransport } BPPLatencyFailure;
typedef enum { BPPEnglish, BPPSimplified, BPPTraditional } BPPLatencyLocale;

typedef struct {
    int ms;
    BPPLatencyFailure failure;
    char pop[4];
    double at;
} BPPLatencySample;

typedef struct {
    double lastTick, nextPing;
    uint64_t generation;
    bool visible, inFlight, cold;
} BPPLatencyState;

enum { BPPCancelPing = 1, BPPStartPing = 2, BPPResetPing = 4 };
int BPPLatencyTick(BPPLatencyState *state, double now, bool visible, bool pathChanged);
bool BPPLatencyFinish(BPPLatencyState *state, uint64_t generation, double now, BPPLatencySample sample);
int BPPLatencyMilliseconds(double seconds);
BPPLatencyTier BPPLatencyClassify(BPPLatencySample sample);
int BPPLatencyBars(BPPLatencyTier tier);
bool BPPLatencyStale(BPPLatencySample sample, double now);
bool BPPParseCFRay(const char *header, char pop[4]);
const char *BPPEdgeCity(const char *pop, BPPLatencyLocale locale);
