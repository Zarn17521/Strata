#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

NS_ASSUME_NONNULL_BEGIN

// Public C ABI for code loaded inside LiveProcess (including NxNative).
// Returns a retained dictionary, or NULL when Donor is not enabled/available.
// The caller must CFRelease the returned dictionary.
// Values: endpoint (NSXPCListenerEndpoint), group (NSString), guest (NSString),
// test/enabled/guestExtension (CFBoolean), executionMode (NSString),
// protocolVersion (CFNumber).
CF_EXPORT CFDictionaryRef _Nullable ZNLiveProcessCopyDonorBootstrap(void) CF_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END
