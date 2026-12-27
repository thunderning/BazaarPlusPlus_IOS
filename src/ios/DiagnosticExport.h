#pragma once
#import <Foundation/Foundation.h>

// Call on the log writer's queue. Only the metadata-only result is bridge safe.
NSDictionary *BPPDiagnosticSnapshot(NSString *cache, BOOL enabled, BOOL includeContents);

// Run off the main thread with a content snapshot. Only fixed fields enter summary.txt.
NSDictionary *BPPDiagnosticExport(NSString *cache, NSDictionary *snapshot, NSDictionary *fields);
NSString *BPPDiagnosticDirectory(NSString *cache);
