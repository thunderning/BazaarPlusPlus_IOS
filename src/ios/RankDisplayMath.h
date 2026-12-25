#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef enum {
    BPPRankDefault, BPPRankDual, BPPRankOverall, BPPRankHero, BPPRankBlank, BPPRankFixed
} BPPRankMode;

typedef struct {
    const char *id;
    int score, position;
    bool selected;
} BPPRankHeroRow;

typedef struct {
    int division, position, peak;
    bool legendary, random;
    BPPRankHeroRow hero;
} BPPRankData;

typedef struct {
    char overall[64], hero[64];
    bool emblem;
} BPPRankPlaque;

const char *BPPRankRoman(int division);
BPPRankPlaque BPPRankCompact(BPPRankData data);
size_t BPPRankRoster(BPPRankHeroRow *rows, size_t count, const char *selected, bool random);
// The result aliases either original or the caller's 64-byte buffer.
const char *BPPRankLabel(char out[64], BPPRankMode mode, bool end, const BPPRankData *data,
                         const char *original, bool legendary, int position, int division);
bool BPPRankVisible(BPPRankMode mode, const char *text);
