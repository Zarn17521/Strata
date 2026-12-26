#import <Foundation/Foundation.h>
#import <xpc/xpc.h>

NS_ASSUME_NONNULL_BEGIN

/// Narrow secure-coding carrier for one XPC_TYPE_SHMEM object.
/// The object must wrap an already MAP_SHARED-backed region.
@interface ZNXPCShmemEnvelope : NSObject <NSSecureCoding>

@property(nonatomic, readonly) NSUUID *regionID;
@property(nonatomic, readonly) NSUUID *generationID;
@property(nonatomic, readonly) uint64_t byteLength;
@property(nonatomic, readonly) xpc_object_t sharedMemoryObject;

- (nullable instancetype)initWithRegionID:(NSUUID *)regionID
                             generationID:(NSUUID *)generationID
                                byteLength:(uint64_t)byteLength
                        sharedMemoryObject:(xpc_object_t)sharedMemoryObject
                                     error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
