#include "BundleV6MsgPack.h"
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <zlib.h>

void BPPMPFree(BPPMP *w) {
    free(w->bytes);
    *w = (BPPMP){0};
}

static void append(BPPMP *w, const void *p, size_t n) {
    if (w->failed || !n) return;
    if (!p || n > SIZE_MAX - w->length) { w->failed = true; return; }
    size_t need = w->length + n;
    if (need > w->capacity) {
        size_t cap = need > SIZE_MAX / 2 ? need : need * 2;
        if (cap < 256) cap = 256;
        void *next = realloc(w->bytes, cap);
        if (!next) { w->failed = true; return; }
        w->capacity = cap;
        w->bytes = next;
    }
    memcpy(w->bytes + w->length, p, n);
    w->length = need;
}

static void emit(BPPMP *w, uint8_t tag, uint64_t v, unsigned n) {
    uint8_t bytes[9] = {tag};
    for (unsigned i = n; i; i--, v >>= 8) bytes[i] = (uint8_t)v;
    append(w, bytes, n + 1);
}

void BPPMPNil(BPPMP *w) { emit(w, 0xc0, 0, 0); }
void BPPMPBool(BPPMP *w, bool v) { emit(w, v ? 0xc3 : 0xc2, 0, 0); }

void BPPMPUInt(BPPMP *w, uint64_t v) {
    if (v < 128) emit(w, v, 0, 0);
    else if (v <= UINT8_MAX) emit(w, 0xcc, v, 1);
    else if (v <= UINT16_MAX) emit(w, 0xcd, v, 2);
    else if (v <= UINT32_MAX) emit(w, 0xce, v, 4);
    else emit(w, 0xcf, v, 8);
}

void BPPMPInt(BPPMP *w, int64_t v) {
    if (v >= 0) BPPMPUInt(w, v);
    else if (v >= -32) emit(w, v, 0, 0);
    else if (v >= INT8_MIN) emit(w, 0xd0, v, 1);
    else if (v >= INT16_MIN) emit(w, 0xd1, v, 2);
    else if (v >= INT32_MIN) emit(w, 0xd2, v, 4);
    else emit(w, 0xd3, v, 8);
}

static void prefix(BPPMP *w, size_t n, uint8_t fixed, uint8_t wide) {
    if (n > UINT32_MAX) w->failed = true;
    else if (fixed && n < (fixed == 0xa0 ? 32u : 16u)) emit(w, fixed | n, 0, 0);
    else if (n <= UINT8_MAX && wide < 0xdc) emit(w, wide - 1, n, 1);
    else if (n <= UINT16_MAX) emit(w, wide, n, 2);
    else emit(w, wide + 1, n, 4);
}

void BPPMPArray(BPPMP *w, size_t n) { prefix(w, n, 0x90, 0xdc); }
void BPPMPMap(BPPMP *w, size_t n) { prefix(w, n, 0x80, 0xde); }
void BPPMPStr(BPPMP *w, const void *p, size_t n) {
    prefix(w, n, 0xa0, 0xda);
    append(w, p, n);
}
void BPPMPBin(BPPMP *w, const void *p, size_t n) {
    prefix(w, n, 0, 0xc5);
    append(w, p, n);
}

bool BPPMPGzip(const BPPMP *src, BPPMP *dst) {
    if (src->failed || src == dst || src->length > UINT_MAX) return false;
    z_stream z = {0};
    if (deflateInit2(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15+16, 8, Z_DEFAULT_STRATEGY) != Z_OK)
        return false;
    z.next_in = src->bytes;
    z.avail_in = (uInt)src->length;
    int status;
    do {
        uint8_t buffer[16384];
        z.next_out = buffer;
        z.avail_out = sizeof buffer;
        status = deflate(&z, Z_FINISH);
        append(dst, buffer, sizeof buffer - z.avail_out);
    } while (status == Z_OK && !dst->failed);
    deflateEnd(&z);
    return status == Z_STREAM_END && !dst->failed;
}
