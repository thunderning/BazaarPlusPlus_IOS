#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

// Zero initialize. A failed write latches failed until BPPMPFree.
typedef struct {
    uint8_t *bytes;
    size_t length, capacity;
    bool failed;
} BPPMP;

void BPPMPFree(BPPMP *w);
void BPPMPNil(BPPMP *w);
void BPPMPBool(BPPMP *w, bool value);
void BPPMPInt(BPPMP *w, int64_t value);
void BPPMPUInt(BPPMP *w, uint64_t value);
void BPPMPStr(BPPMP *w, const void *utf8, size_t length);
void BPPMPBin(BPPMP *w, const void *bytes, size_t length);
void BPPMPArray(BPPMP *w, size_t count);
void BPPMPMap(BPPMP *w, size_t count);
bool BPPMPGzip(const BPPMP *src, BPPMP *dst);
