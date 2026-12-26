#import "ZNXPCShmemEnvelope.h"

static NSString * const ZNXPCShmemErrorDomain = @"com.zn.tests.xpc-shmem";
static const uint64_t ZNXPCShmemMaximumBytes = 16ULL * 1024ULL * 1024ULL;

@implementation ZNXPCShmemEnvelope {
    xpc_object_t _sharedMemoryObject;
}

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (nullable instancetype)initWithRegionID:(NSUUID *)regionID
                             generationID:(NSUUID *)generationID
                                byteLength:(uint64_t)byteLength
                        sharedMemoryObject:(xpc_object_t)sharedMemoryObject
                                     error:(NSError **)error {
    if (!regionID || !generationID || !sharedMemoryObject ||
        xpc_get_type(sharedMemoryObject) != XPC_TYPE_SHMEM ||
        byteLength == 0 || byteLength > ZNXPCShmemMaximumBytes ||
        (byteLength % 4096ULL) != 0) {
        if (error) {
            *error = [NSError errorWithDomain:ZNXPCShmemErrorDomain
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid XPC shmem envelope fields."}];
        }
        return nil;
    }

    self = [super init];
    if (self) {
        _regionID = [regionID copy];
        _generationID = [generationID copy];
        _byteLength = byteLength;
        _sharedMemoryObject = xpc_retain(sharedMemoryObject);
    }
    return self;
}

- (void)dealloc {
    if (_sharedMemoryObject) {
        xpc_release(_sharedMemoryObject);
        _sharedMemoryObject = NULL;
    }
}

- (xpc_object_t)sharedMemoryObject {
    return _sharedMemoryObject;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    if (![coder isKindOfClass:[NSXPCCoder class]] ||
        !_sharedMemoryObject ||
        xpc_get_type(_sharedMemoryObject) != XPC_TYPE_SHMEM) {
        [NSException raise:NSInvalidArgumentException
                    format:@"ZNXPCShmemEnvelope is only valid with NSXPCCoder and XPC_TYPE_SHMEM."];
    }

    [coder encodeObject:_regionID forKey:@"regionID"];
    [coder encodeObject:_generationID forKey:@"generationID"];
    [coder encodeInt64:(int64_t)_byteLength forKey:@"byteLength"];
    [(NSXPCCoder *)coder encodeXPCObject:_sharedMemoryObject forKey:@"sharedMemory"];
}

- (nullable instancetype)initWithCoder:(NSCoder *)coder {
    if (![coder isKindOfClass:[NSXPCCoder class]]) {
        return nil;
    }

    NSUUID *regionID = [coder decodeObjectOfClass:[NSUUID class] forKey:@"regionID"];
    NSUUID *generationID = [coder decodeObjectOfClass:[NSUUID class] forKey:@"generationID"];
    int64_t signedLength = [coder decodeInt64ForKey:@"byteLength"];
    xpc_object_t sharedMemory = [(NSXPCCoder *)coder decodeXPCObjectOfType:XPC_TYPE_SHMEM
                                                                    forKey:@"sharedMemory"];

    if (!regionID || !generationID || signedLength <= 0 || !sharedMemory) {
        return nil;
    }

    NSError *error = nil;
    return [self initWithRegionID:regionID
                     generationID:generationID
                        byteLength:(uint64_t)signedLength
                sharedMemoryObject:sharedMemory
                             error:&error];
}

@end
