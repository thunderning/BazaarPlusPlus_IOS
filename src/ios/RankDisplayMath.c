#include "RankDisplayMath.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

const char *BPPRankRoman(int division) {
    static const char *const roman[] = {"", "I", "II", "III", "IV", "V"};
    return division >= 1 && division <= 5 ? roman[division] : "";
}

static bool HasID(const char *id) {
    return id && id[strspn(id, " \t\r\n\v\f")];
}

static int CompareRows(const void *a, const void *b) {
    const BPPRankHeroRow *x = a, *y = b;
    if (x->score != y->score) return x->score > y->score ? -1 : 1;
    if (x->position != y->position)
        return !y->position || (x->position && x->position < y->position) ? -1 : 1;
    return strcasecmp(x->id, y->id);
}

size_t BPPRankRoster(BPPRankHeroRow *rows, size_t count, const char *selected, bool random) {
    if (!rows) return 0;
    size_t n = 0;
    for (size_t i = 0; i < count; i++) {
        BPPRankHeroRow row = rows[i];
        if (!HasID(row.id) || row.score <= 0) continue;
        row.selected = !random && HasID(selected) && !strcasecmp(selected, row.id);
        if (row.position < 0) row.position = 0;
        rows[n++] = row;
    }
    qsort(rows, n, sizeof(*rows), CompareRows);
    return n;
}

static void Score(char *out, int position, int division, int score, const char *separator) {
    char prefix[24] = "";
    if (position > 0) snprintf(prefix, sizeof(prefix), "#%d", position);
    else snprintf(prefix, sizeof(prefix), "%s", BPPRankRoman(division));
    if (score > 0) snprintf(out, 64, "%s%s%d", prefix, *prefix ? separator : "", score);
    else snprintf(out, 64, "%s", *prefix ? prefix : "—");
}

BPPRankPlaque BPPRankCompact(BPPRankData d) {
    BPPRankPlaque result = {.emblem = !d.random && HasID(d.hero.id)};
    Score(result.overall, d.legendary ? d.position : 0, d.legendary ? 0 : d.division, d.peak, " · ");
    if (result.emblem && d.hero.score > 0) Score(result.hero, d.hero.position, 0, d.hero.score, " · ");
    else strcpy(result.hero, "—");
    return result;
}

const char *BPPRankLabel(char out[64], BPPRankMode mode, bool end, const BPPRankData *d,
                         const char *original, bool legendary, int position, int division) {
    if (mode == BPPRankBlank) return "";
    if (mode == BPPRankFixed && legendary) return "999999";
    bool hero = mode == BPPRankHero || (end && mode == BPPRankDual);
    if (hero && d && !d->random && d->hero.score > 0) {
        Score(out, d->hero.position, 0, d->hero.score, " | ");
        return out;
    }
    if ((mode == BPPRankOverall || (hero && end)) && d && d->peak > 0) {
        Score(out, legendary ? (d->position > 0 ? d->position : position) : 0,
              legendary ? 0 : (d->division > 0 ? d->division : division), d->peak, " | ");
        return out;
    }
    if (original && *original) return original;
    if (!legendary) return BPPRankRoman(division);
    if (position <= 0) return "";
    snprintf(out, 64, "%d", position);
    return out;
}

bool BPPRankVisible(BPPRankMode mode, const char *text) {
    return mode != BPPRankBlank && text && *text;
}
