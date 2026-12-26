#import <Foundation/Foundation.h>

@protocol ZNRAMDonorTestHost
- (void)ping:(uint64_t)sequence reply:(void (^)(uint64_t echoedSequence, double hostTimestamp))reply;

- (void)prepareSharedMemoryStage:(NSString *)stageToken
                          sizeMB:(NSUInteger)sizeMB
                           reply:(void (^)(BOOL ok, uint64_t hostPid,
                                            uint64_t hostMappedAddress,
                                            uint64_t regionSizeBytes,
                                            NSString * _Nullable errorMessage))reply;

- (void)verifyGuestSharedMemoryStage:(NSString *)stageToken
                              sizeMB:(NSUInteger)sizeMB
                guestToHostReadPassed:(BOOL)guestToHostReadPassed
                       byteMismatches:(uint64_t)byteMismatches
                                reply:(void (^)(BOOL verified,
                                                uint64_t hostByteMismatches,
                                                NSString * _Nullable errorMessage))reply;

- (void)finishSharedMemoryStage:(NSString *)stageToken
                         sizeMB:(NSUInteger)sizeMB
               guestMunmapPassed:(BOOL)guestMunmapPassed
                          reply:(void (^)(BOOL hostMunmapPassed,
                                          BOOL fileUnlinked,
                                          BOOL releasePassed,
                                          uint64_t hostMappedAddress,
                                          NSString * _Nullable errorMessage))reply;
@end


// Versioned Guest Bridge contract. The Host implements this contract on the
// opt-in diagnostic endpoint; LiveProcess exercises it with a bounded smoke test.
// It is not yet the always-on production channel or an NxNative allocator adapter.
static const NSUInteger ZNDonorGuestBridgeProtocolVersion = 1;

@class ZNDonorShmemEnvelope;

@protocol ZNDonorGuestBridgeV1
// Diagnostic XPC shmem footprint probe. Not used by the production allocator.
- (void)prepareShmemProbeVariant:(NSUInteger)variant
                           reply:(void (^)(ZNDonorShmemEnvelope * _Nullable envelope,
                                           uint64_t hostFootprintBytes,
                                           NSString * _Nullable errorMessage))reply;
- (void)finishShmemProbeWithNonce:(uint64_t)nonce
                            reply:(void (^)(BOOL sameMemory, uint64_t hostFootprintBytes))reply;
- (void)ping:(uint64_t)sequence reply:(void (^)(uint64_t echoedSequence, double hostTimestamp))reply;
- (void)prepareSharedMemoryStage:(NSString *)stageToken
                          sizeMB:(NSUInteger)sizeMB
                           reply:(void (^)(BOOL ok, uint64_t hostPid, uint64_t hostMappedAddress,
                                            uint64_t regionSizeBytes, NSString * _Nullable errorMessage))reply;
- (void)verifyGuestSharedMemoryStage:(NSString *)stageToken
                              sizeMB:(NSUInteger)sizeMB
                guestToHostReadPassed:(BOOL)guestToHostReadPassed
                       byteMismatches:(uint64_t)byteMismatches
                                reply:(void (^)(BOOL verified, uint64_t hostByteMismatches,
                                                NSString * _Nullable errorMessage))reply;
- (void)finishSharedMemoryStage:(NSString *)stageToken
                         sizeMB:(NSUInteger)sizeMB
               guestMunmapPassed:(BOOL)guestMunmapPassed
                          reply:(void (^)(BOOL hostMunmapPassed, BOOL fileUnlinked,
                                          BOOL releasePassed, uint64_t hostMappedAddress,
                                          NSString * _Nullable errorMessage))reply;
- (void)openDonorSessionForGuestBundleID:(NSString *)guestBundleID
                         protocolVersion:(NSUInteger)protocolVersion
                      requestedFeatures:(NSArray<NSString *> *)requestedFeatures
                                  reply:(void (^)(BOOL accepted,
                                                  NSString * _Nullable sessionToken,
                                                  NSUInteger negotiatedVersion,
                                                  uint64_t maximumRegionBytes,
                                                  NSArray<NSString *> * _Nullable enabledFeatures,
                                                  NSString * _Nullable errorMessage))reply;

- (void)requestDonorRegionForSession:(NSString *)sessionToken
                            minimumBytes:(uint64_t)minimumBytes
                           preferredBytes:(uint64_t)preferredBytes
                               alignment:(uint64_t)alignment
                                  purpose:(NSString *)purpose
                                    reply:(void (^)(BOOL accepted,
                                                    NSString * _Nullable regionID,
                                                    NSString * _Nullable appGroupRelativePath,
                                                    uint64_t regionSizeBytes,
                                                    NSString * _Nullable errorMessage))reply;

- (void)confirmDonorRegionMappedForSession:(NSString *)sessionToken
                                  regionID:(NSString *)regionID
                           guestMappedBytes:(uint64_t)guestMappedBytes
                                      reply:(void (^)(BOOL accepted,
                                                      NSString * _Nullable errorMessage))reply;

- (void)releaseDonorRegionForSession:(NSString *)sessionToken
                            regionID:(NSString *)regionID
                   guestUnmapConfirmed:(BOOL)guestUnmapConfirmed
                                 reply:(void (^)(BOOL released,
                                                 NSString * _Nullable errorMessage))reply;

- (void)closeDonorSession:(NSString *)sessionToken
                    reply:(void (^)(BOOL closed,
                                    NSString * _Nullable errorMessage))reply;
@end


/// SideStore-owned Provider contract. Kept separate from the guest-facing
/// ZNDonorGuestBridgeV1 so diagnostic/test methods never become Provider API.
static const NSUInteger ZNDonorProviderProtocolVersion = 1;
@protocol ZNDonorProviderV1
- (void)ping:(uint64_t)sequence reply:(void (^)(uint64_t echoedSequence, double providerTimestamp))reply;
- (void)openDonorSessionForGuestBundleID:(NSString *)guestBundleID
                         protocolVersion:(NSUInteger)protocolVersion
                      requestedFeatures:(NSArray<NSString *> *)requestedFeatures
                                  reply:(void (^)(BOOL accepted, NSString * _Nullable sessionToken,
                                                  NSUInteger negotiatedVersion, uint64_t maximumRegionBytes,
                                                  NSArray<NSString *> * _Nullable enabledFeatures,
                                                  NSString * _Nullable errorMessage))reply;
- (void)requestDonorRegionForSession:(NSString *)sessionToken
                         minimumBytes:(uint64_t)minimumBytes
                        preferredBytes:(uint64_t)preferredBytes
                            alignment:(uint64_t)alignment
                               purpose:(NSString *)purpose
                                 reply:(void (^)(BOOL accepted, NSString * _Nullable regionID,
                                                 NSString * _Nullable appGroupRelativePath,
                                                 uint64_t regionSizeBytes,
                                                 NSString * _Nullable errorMessage))reply;
- (void)confirmDonorRegionMappedForSession:(NSString *)sessionToken
                                  regionID:(NSString *)regionID
                           guestMappedBytes:(uint64_t)guestMappedBytes
                                      reply:(void (^)(BOOL accepted, NSString * _Nullable errorMessage))reply;
- (void)releaseDonorRegionForSession:(NSString *)sessionToken
                            regionID:(NSString *)regionID
                   guestUnmapConfirmed:(BOOL)guestUnmapConfirmed
                                 reply:(void (^)(BOOL released, NSString * _Nullable errorMessage))reply;
- (void)closeDonorSession:(NSString *)sessionToken
                    reply:(void (^)(BOOL closed, NSString * _Nullable errorMessage))reply;
@end

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID, NSString *guestBundleID);
