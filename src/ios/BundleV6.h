#pragma once
#import <Foundation/Foundation.h>

BOOL BPPBundleV6Identifier(NSString *value);
NSString *BPPBundleV6ULID(int64_t milliseconds);
// The summary and battles are private copies of history snapshots with serverRunId,
// playerAccountId, playerDisplayName, opponent.accountId, encounterId and replayParts.
// Optional events are [seq, timestampMs, kind, payloadJson]. Screenshot takes bytes,
// content_type, width, height, quality and captured_at_ms.
NSData *BPPBundleV6Build(NSDictionary *summary, NSArray *battles, NSDictionary *screenshot, NSError **error);
BOOL BPPBundleV6Validate(NSData *bundleBytes, NSError **error);
// Returns identity and whole-file digest fields only after validation.
NSDictionary *BPPBundleV6Inspect(NSData *bundleBytes, NSError **error);
