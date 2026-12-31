#include "NativeReplayIdentity.h"
#include <assert.h>
#include <string.h>

int main(void) {
    assert(!NRIHero(NULL) && !NRIHero("") && !NRIHero("Common") && !NRIHero("0"));
    assert(!NRIHero("Vanessa,Dooley") && !NRIHero("unknown"));
    assert(!strcmp(NRIHero("Pygmalion"), "Pygmalien"));
    assert(!strcmp(NRIHeroAlternative(NRIHero("Hero8")), "Hero8"));
    NRIParticipant archive = {"Stelle", "Gold", "old"};
    NRIParticipant chosen = NRIOpponent((NRIParticipant){"Jules","Diamond","recorded"}, archive);
    assert(!strcmp(chosen.hero,"Jules") && !strcmp(chosen.rank,"Diamond") && !strcmp(chosen.name,"recorded"));
    chosen = NRIOpponent((NRIParticipant){"Common","9",""}, archive);
    assert(!strcmp(chosen.hero,"Stelle") && !strcmp(chosen.rank,"Gold") && !strcmp(chosen.name,"old"));
    assert(!NRIOpponent((NRIParticipant){0}, (NRIParticipant){0}).hero);
    assert(NRISkinArity(true,true,true)==2 && NRISkinArity(true,false,true)==1);
    assert(NRISkinArity(false,true,true)==1 && !NRISkinArity(true,false,false));

    NRIScope scope = {0};
    assert(!NRIClaimIdentity(&scope.player, 1, "Mak", "Common"));
    assert(!NRIClaimIdentity(&scope.player, 0, "Mak", "Vanessa"));
    assert(NRIClaimIdentity(&scope.player, 1, "Mak", "Vanessa"));
    assert(!NRIClaimIdentity(&scope.player, 2, "Jules", "Dooley"));
    assert(!NRIRefresh(scope,true)); // cold board
    scope.warm = true;
    assert(NRIRefresh(scope,true) && !NRIRefresh(scope,false)); // 13334
    assert(NRIClaimIdentity(&scope.menu, 3, "Stelle", "Vanessa"));
    assert(NRIClaimIdentity(&scope.opponent, 4, NULL, "Hero8"));
    NRIScope failed = NRIConsume(&scope); // interrupted immediately after preparation
    assert(!scope.player.target && !scope.menu.target && !scope.opponent.target && !scope.warm);
    assert(NRIMatches(failed.player,true,"Vanessa") && !strcmp(failed.player.original,"Mak"));
    assert(!NRIMatches(failed.menu,true,"Dooley")); // subsequent user selection
    assert(!NRIMatches(failed.player,false,"Vanessa")); // another run, same hero
    assert(NRIMatches(failed.opponent,true,"TheDragons"));
    assert(!NRIMatches(failed.opponent,false,"Hero8"));
    assert(!NRIMatches(failed.opponent,true,"Mak"));
    // Reentrant cleanup and native post-combat exits never acquire ownership.
    assert(!NRIMatches(NRIConsume(&scope).opponent,true,"Hero8"));
    assert(!NRIMatches(NRIConsume(&scope).player,true,"Vanessa"));
}
