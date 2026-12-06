#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Diagnostic-only control-plane handshake. This protocol never grants memory.
@protocol ZNDonorControlPingV1 <NSObject>
- (void)znDonorPingWithProtocolVersion:(NSUInteger)protocolVersion
                         guestBundleID:(NSString *)guestBundleID
                                 nonce:(NSString *)nonce
                                 reply:(void (^)(NSUInteger protocolVersion,
                                                 NSString *nonce,
                                                 BOOL accepted))reply;
@end

NS_ASSUME_NONNULL_END
