#include "NativeReplayIdentity.h"
#include <stddef.h>
#include <string.h>
#include <strings.h>

static const char *match(const char *text, const char *const *options) {
    if (text && *text)
        for (; *options; ++options)
            if (!strcasecmp(text, *options)) return *options;
    return NULL;
}

const char *NRIHero(const char *text) {
    static const char *const heroes[] = {
        "Vanessa", "Pygmalien", "Dooley", "Mak", "Stelle", "Jules", "Karnok", "TheDragons", NULL
    };
    if (text && !strcasecmp(text, "Hero8")) return "TheDragons";
    if (text && !strcasecmp(text, "Pygmalion")) return "Pygmalien";
    return match(text, heroes);
}

const char *NRIHeroAlternative(const char *hero) {
    return hero && !strcmp(hero, "TheDragons") ? "Hero8" : NULL;
}

NRIParticipant NRIOpponent(NRIParticipant payload, NRIParticipant archive) {
    static const char *const ranks[] = {"Bronze", "Silver", "Gold", "Diamond", "Legendary", NULL};
    const char *hero = NRIHero(payload.hero), *rank = match(payload.rank, ranks);
    return (NRIParticipant){
        hero ? hero : NRIHero(archive.hero),
        rank ? rank : match(archive.rank, ranks),
        payload.name && *payload.name ? payload.name : archive.name
    };
}

bool NRIClaimIdentity(NRIClaim *claim, uintptr_t target, const char *original, const char *hero) {
    const char *applied = NRIHero(hero);
    if (claim->target || !target || !applied) return false;
    *claim = (NRIClaim){target, original, applied};
    return true;
}

NRIScope NRIConsume(NRIScope *scope) {
    NRIScope owned = *scope;
    *scope = (NRIScope){0};
    return owned;
}

bool NRIMatches(NRIClaim claim, bool sameTarget, const char *currentHero) {
    const char *hero = NRIHero(currentHero);
    return claim.target && sameTarget && hero && !strcmp(hero, claim.applied);
}

bool NRIRefresh(NRIScope scope, bool methodAvailable) {
    return scope.player.target && scope.warm && methodAvailable;
}

unsigned NRISkinArity(bool loadout, bool pair, bool single) {
    return loadout && pair ? 2 : single ? 1 : 0;
}
