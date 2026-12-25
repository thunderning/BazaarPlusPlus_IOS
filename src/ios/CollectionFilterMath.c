#include "CollectionFilterMath.h"
#include <math.h>

bool BPPCollectionMatches(int cost, BPPOwnership mode) {
    return mode == BPPUnowned ? cost > 0 : mode == BPPOwned ? cost == 0 : true;
}

BPPCollectionCounts BPPCollectionCount(const int *costs, size_t count) {
    BPPCollectionCounts c = {0};
    for (size_t i = 0; i < count; ++i) {
        c.total++;
        c.owned += BPPCollectionMatches(costs[i], BPPOwned);
        c.unowned += BPPCollectionMatches(costs[i], BPPUnowned);
    }
    return c;
}

int BPPCollectionCountForMode(BPPCollectionCounts c, BPPOwnership mode) {
    return mode == BPPUnowned ? c.unowned : mode == BPPOwned ? c.owned : c.total;
}

BPPOwnership BPPCollectionResolveMode(BPPOwnership mode, bool anyTab) {
    return anyTab ? mode : BPPAll;
}

BPPCollectionLayout BPPCollectionPlacement(bool visible, float width, float pivot, float gemsLeft) {
    float available = gemsLeft + width * pivot - 22;
    if (width <= 0 || !isfinite(available) || available < width * .5f) return (BPPCollectionLayout){0};
    float left = visible ? width + 22 : 0;
    bool below = visible && available - left < width * .5f;
    if (below) left = fmaxf(0, available - width);
    float scale = fminf(1, (available - left) / width);
    return (BPPCollectionLayout){left - width * pivot * (1 - scale), scale, below};
}
