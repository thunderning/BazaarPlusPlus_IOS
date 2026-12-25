#include "RankDisplayMath.h"
#include <assert.h>
#include <string.h>

int main(void) {
    BPPRankData d = {4, 7, 3000, false, false, {"Mak", 2200, 19, true}};
    char out[64];
    BPPRankPlaque p = BPPRankCompact(d);
    assert(!strcmp(p.overall, "IV · 3000") && p.emblem && !strcmp(p.hero, "#19 · 2200"));
    assert(!strcmp(BPPRankRoman(5), "V") && !*BPPRankRoman(6) && !*BPPRankRoman(-1));
#define CHECK(mode,end,legendary,expected) \
    assert(!strcmp(BPPRankLabel(out, mode, end, &d, "native", legendary, 12, 2), expected))
    CHECK(BPPRankDefault, false, false, "native");
    CHECK(BPPRankFixed, true, false, "native");
    CHECK(BPPRankFixed, false, true, "999999");
    CHECK(BPPRankBlank, false, true, "");
    assert(!BPPRankVisible(BPPRankBlank, "x") && !BPPRankVisible(BPPRankHero, ""));
    CHECK(BPPRankOverall, false, false, "IV | 3000");
    CHECK(BPPRankOverall, true, true, "#7 | 3000");
    CHECK(BPPRankDual, false, false, "native");
    CHECK(BPPRankDual, true, false, "#19 | 2200");
    CHECK(BPPRankHero, false, false, "#19 | 2200");
    d.random = true;
    CHECK(BPPRankHero, false, true, "native");
    CHECK(BPPRankHero, true, true, "#7 | 3000");
    d.legendary = true;
    p = BPPRankCompact(d);
    assert(!p.emblem && !strcmp(p.hero, "—") && !strcmp(p.overall, "#7 · 3000"));
    d.position = d.division = d.hero.score = 0;
    d.random = false;
    CHECK(BPPRankDual, true, true, "#12 | 3000");
    CHECK(BPPRankOverall, false, false, "II | 3000");
    p = BPPRankCompact(d);
    assert(p.emblem && !strcmp(p.hero, "—") && !strcmp(p.overall, "3000"));
    d.peak = -1;
    CHECK(BPPRankOverall, false, false, "native");
    assert(!strcmp(BPPRankLabel(out, BPPRankHero, true, NULL, NULL, true, 42, 0), "42"));
    assert(!strcmp(BPPRankLabel(out, BPPRankDefault, false, NULL, "", false, 0, 1), "I"));
    BPPRankHeroRow rows[] = {{"B",2,0,0},{"A",2,1,0},{" ",9,2,0},{"D",3,-1,0},{"C",0,4,0}};
    assert(BPPRankRoster(rows, 5, "a", false) == 3);
    assert(rows[0].score == 3 && !rows[0].position && rows[1].selected && !rows[2].selected);
}
