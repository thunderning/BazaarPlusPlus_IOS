#pragma once

#include <stdbool.h>
#include <stdint.h>

// Returned hero/rank tokens have static lifetime. Common is never a replay hero.
const char *NRIHero(const char *text);
const char *NRIHeroAlternative(const char *hero);
typedef struct {
    const char *hero, *rank, *name;
} NRIParticipant;
NRIParticipant NRIOpponent(NRIParticipant payload, NRIParticipant archive);

typedef struct {
    uintptr_t target;
    const char *original, *applied;
} NRIClaim;
typedef struct {
    NRIClaim menu, player, opponent;
    bool warm;
} NRIScope;

// Targets are strong runtime handles owned by the caller. Consume transfers
// them to the cleanup stack before any call that can reenter the engine.
bool NRIClaimIdentity(NRIClaim *claim, uintptr_t target, const char *original, const char *hero);
NRIScope NRIConsume(NRIScope *scope);
bool NRIMatches(NRIClaim claim, bool sameTarget, const char *currentHero);
bool NRIRefresh(NRIScope scope, bool methodAvailable);
unsigned NRISkinArity(bool loadout, bool pair, bool single);
