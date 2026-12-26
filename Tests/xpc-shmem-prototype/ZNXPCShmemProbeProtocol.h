#import <Foundation/Foundation.h>
#import "ZNXPCShmemEnvelope.h"

NS_ASSUME_NONNULL_BEGIN

@protocol ZNXPCShmemProbeProtocol
- (void)roundTripEnvelope:(ZNXPCShmemEnvelope *)envelope
                withReply:(void (^)(BOOL success,
                                    uint64_t mappedLength,
                                    NSString *regionID,
                                    NSString *generationID,
                                    NSString *status))reply;
@end

/// Apply this exact allowlist to the receiving NSXPCInterface.
FOUNDATION_EXPORT NSXPCInterface *ZNXPCShmemProbeInterface(void);

NS_ASSUME_NONNULL_END
