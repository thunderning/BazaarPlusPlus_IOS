#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>

// Run on the history queue after the transaction commits.
BOOL NRPruneAt(sqlite3 *db,NSString *root);
