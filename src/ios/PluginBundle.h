#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the resolved directory containing BPPCatalog assets (host.html, _framework, etc.).
NSString *BPPResourceDirectory(void);

/// Resolves a relative resource path inside the active BPPCatalog directory.
NSString *BPPResourcePath(NSString *relativePath);

/// Returns YES if the current host process is The Bazaar (safe guard for global tweak folders).
BOOL BPPShouldActivateInCurrentProcess(void);

#ifdef __cplusplus
}
#endif
