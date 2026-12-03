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

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID);
