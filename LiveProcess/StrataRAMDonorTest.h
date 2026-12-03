#import <Foundation/Foundation.h>

@protocol ZNRAMDonorTestHost
- (void)ping:(uint64_t)sequence reply:(void (^)(uint64_t echoedSequence, double hostTimestamp))reply;
@end

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID);
