#import <Foundation/Foundation.h>
#import "ZNXPCShmemEnvelope.h"

NS_ASSUME_NONNULL_BEGIN

@protocol ZNXPCShmemProbeProtocol
- (void)roundTripEnvelope:(ZNXPCShmemEnvelope *)envelope
                withReply:(void (^)(BOOL success,
                                    BOOL receiverUnmapped,
                                    uint64_t mappedLength,
                                    NSString *regionID,
                                    NSString *generationID,
                                    NSString *status))reply;
@end

/// Apply this exact allowlist to the receiving NSXPCInterface.
FOUNDATION_EXPORT NSXPCInterface *ZNXPCShmemProbeInterface(void);

/// Run only from a background test thread. The receiver must be a distinct process.
FOUNDATION_EXPORT BOOL ZNRunXPCShmemProbe(NSXPCListenerEndpoint *endpoint,
                                         NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
