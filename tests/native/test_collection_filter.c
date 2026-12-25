#include "CollectionFilterMath.h"
#include <assert.h>
#include <math.h>

int main(void) {
    BPPCollectionCounts c = BPPCollectionCount((int[]){0,1,2,-1}, 4);
    assert(BPPCollectionCountForMode(c, BPPAll) == 4);
    assert(BPPCollectionCountForMode(c, BPPUnowned) == 2);
    assert(BPPCollectionCountForMode(c, BPPOwned) == 1);
    assert(!BPPCollectionMatches(-1, BPPOwned) && BPPCollectionMatches(-1, BPPAll));
    assert(!BPPCollectionCount(NULL, 0).total);
    assert(BPPCollectionResolveMode(BPPOwned, false) == BPPAll);
    assert(BPPCollectionResolveMode(BPPUnowned, true) == BPPUnowned);
    BPPCollectionLayout p = BPPCollectionPlacement(true, 200, .5f, 344);
    assert(p.scale == 1 && !p.below && p.offset == 222);
    p = BPPCollectionPlacement(true, 200, .5f, 244);
    assert(p.scale == .5f && !p.below && p.offset == 172);
    p = BPPCollectionPlacement(true, 200, .5f, 150);
    assert(p.below && p.scale == 1 && p.offset == 28);
    p = BPPCollectionPlacement(false, 200, .5f, 22);
    assert(!p.below && p.scale == .5f && p.offset == -50);
    assert(!BPPCollectionPlacement(true, 200, .5f, 21).scale);
    assert(!BPPCollectionPlacement(false, 0, 0, 600).scale);
    assert(!BPPCollectionPlacement(true, 100, 0, NAN).scale);
}
