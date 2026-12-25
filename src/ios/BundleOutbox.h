#pragma once
#import <Foundation/Foundation.h>

// Call on BPPHistoryQueue. Non-nil paths allow isolated local stores.
NSString *BPPBundleOutboxDirectory(void);
NSArray *BPPBundleOutboxEntries(NSString *path);
NSData *BPPBundleOutboxRead(NSString *path, NSString *bundleID);
BOOL BPPBundleOutboxPut(NSString *path, NSData *bundle, NSError **error);
BOOL BPPBundleOutboxSetState(NSString *path, NSString *bundleID, NSString *state);
BOOL BPPBundleOutboxClean(NSString *path, int64_t nowMs, NSUInteger capacity);
