#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the fixed 16 MiB two-process XPC shmem probe.
/// Must be called off the main thread. Returns YES only after a receiver-side
/// map/read/write/munmap acknowledgement and sender-side shared-write check.
FOUNDATION_EXPORT BOOL ZNRunXPCShmemProbe(NSXPCListenerEndpoint *endpoint,
                                         NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
