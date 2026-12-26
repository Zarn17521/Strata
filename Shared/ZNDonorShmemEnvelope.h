#import <Foundation/Foundation.h>
#include <xpc/xpc.h>
#include <sys/mman.h>

// XPC shared-memory transport for the Donor probe. It has an @implementation, so
// import it from exactly one .m file per target (Library host and LiveProcess).
@interface ZNDonorShmemEnvelope : NSObject <NSSecureCoding>
- (nullable instancetype)initWithSharedMapping:(nonnull void *)mapping length:(size_t)length;
// Returns the mapped length, or 0. The caller owns the mapping and must munmap it.
- (size_t)mapRegion:(void * _Nullable * _Nonnull)mapping;
@end

@implementation ZNDonorShmemEnvelope {
    xpc_object_t _object;
    uint64_t _length;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithSharedMapping:(void *)mapping length:(size_t)length {
    self = [super init];
    if (!self) return nil;
    _object = xpc_shmem_create(mapping, length);
    _length = length;
    return _object ? self : nil;
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (!self || ![coder isKindOfClass:NSXPCCoder.class]) return nil;
    _length = (uint64_t)[coder decodeInt64ForKey:@"length"];
    _object = [(NSXPCCoder *)coder decodeXPCObjectOfType:XPC_TYPE_SHMEM forKey:@"shmem"];
    return (_object && _length) ? self : nil;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    if (![coder isKindOfClass:NSXPCCoder.class]) return;
    [coder encodeInt64:(int64_t)_length forKey:@"length"];
    [(NSXPCCoder *)coder encodeXPCObject:_object forKey:@"shmem"];
}
- (size_t)mapRegion:(void **)mapping {
    void *region = NULL;
    size_t mapped = _object ? xpc_shmem_map(_object, &region) : 0;
    if (!mapped || !region) return 0;
    if (mapped != _length) { munmap(region, mapped); return 0; }
    *mapping = region;
    return mapped;
}
@end

static inline void ZNDonorAllowShmemClasses(NSXPCInterface * _Nonnull interface) {
    [interface setClasses:[NSSet setWithObject:ZNDonorShmemEnvelope.class]
              forSelector:NSSelectorFromString(@"prepareShmemProbeVariant:reply:")
            argumentIndex:0
                  ofReply:YES];
}
