#pragma once
#import <Foundation/Foundation.h>

// Call on BPPHistoryQueue. Non-nil paths allow isolated local stores.
NSString *BPPBundleOutboxDirectory(void);
NSArray *BPPBundleOutboxEntries(NSString *path);
NSData *BPPBundleOutboxRead(NSString *path, NSString *bundleID);
BOOL BPPBundleOutboxPut(NSString *path, NSData *bundle, NSError **error);
BOOL BPPBundleOutboxSetState(NSString *path, NSString *bundleID, NSString *state);
BOOL BPPBundleOutboxClean(NSString *path, int64_t nowMs, NSUInteger capacity);
NSDictionary *BPPBundleOutboxSummary(NSString *root);
NSDictionary *BPPBundleOutboxNextDue(NSString *root, int64_t nowSec);
BOOL BPPBundleOutboxMarkSent(NSString *root, NSString *bundleID);
BOOL BPPBundleOutboxMarkFailed(NSString *root, NSString *bundleID, NSString *reason);
BOOL BPPBundleOutboxRecordRetry(NSString *root, NSString *bundleID, int64_t nextDueSec, NSString *reason);
NSData *BPPBundleOutboxVerifiedData(NSString *root, NSDictionary *row, NSString **digest);
