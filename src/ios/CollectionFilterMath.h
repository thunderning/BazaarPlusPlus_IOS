#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef enum { BPPAll, BPPUnowned, BPPOwned } BPPOwnership;
typedef struct { int total, owned, unowned; } BPPCollectionCounts;
typedef struct { float offset, scale; bool below; } BPPCollectionLayout;

bool BPPCollectionMatches(int cost, BPPOwnership mode);
BPPCollectionCounts BPPCollectionCount(const int *costs, size_t count);
int BPPCollectionCountForMode(BPPCollectionCounts counts, BPPOwnership mode);
BPPOwnership BPPCollectionResolveMode(BPPOwnership mode, bool anyTab);
BPPCollectionLayout BPPCollectionPlacement(bool visible, float width, float pivot, float gemsLeft);
