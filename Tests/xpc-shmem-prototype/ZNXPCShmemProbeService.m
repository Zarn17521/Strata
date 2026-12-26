#import "ZNXPCShmemProbeProtocol.h"
#import <sys/mman.h>
#import <string.h>

static const uint64_t ZNXPCShmemProbeBytes = 16ULL * 1024ULL * 1024ULL;
static const uint8_t ZNXPCShmemProbeInput[8] = {'Z','N','S','H','M','E','M','1'};
static const uint8_t ZNXPCShmemProbeOutput[8] = {'Z','N','A','C','K','0','0','1'};

NSXPCInterface *ZNXPCShmemProbeInterface(void) {
    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNXPCShmemProbeProtocol)];
    [interface setClasses:[NSSet setWithObject:[ZNXPCShmemEnvelope class]]
              forSelector:@selector(roundTripEnvelope:withReply:)
            argumentIndex:0
                  ofReply:NO];
    return interface;
}

/// Export this object only from an isolated test listener/extension process.
/// Do not add it to the production Donor endpoint until the two-process test passes.
@interface ZNXPCShmemProbeService : NSObject <ZNXPCShmemProbeProtocol>
@end

@implementation ZNXPCShmemProbeService

- (void)roundTripEnvelope:(ZNXPCShmemEnvelope *)envelope
                withReply:(void (^)(BOOL, BOOL, uint64_t, NSString *, NSString *, NSString *))reply {
    if (![envelope isKindOfClass:[ZNXPCShmemEnvelope class]] ||
        envelope.byteLength != ZNXPCShmemProbeBytes ||
        xpc_get_type(envelope.sharedMemoryObject) != XPC_TYPE_SHMEM) {
        reply(NO, YES, 0, envelope.regionID.UUIDString ?: @"", envelope.generationID.UUIDString ?: @"", @"REJECTED_INVALID_ENVELOPE");
        return;
    }

    void *mappedRegion = NULL;
    size_t mappedLength = xpc_shmem_map(envelope.sharedMemoryObject, &mappedRegion);
    if (!mappedRegion || mappedLength != ZNXPCShmemProbeBytes) {
        BOOL unmapped = YES; // No receiver mapping remains when xpc_shmem_map returns no region.
        if (mappedRegion && mappedLength > 0) {
            unmapped = (munmap(mappedRegion, mappedLength) == 0);
        }
        reply(NO, unmapped, (uint64_t)mappedLength, envelope.regionID.UUIDString, envelope.generationID.UUIDString, @"MAP_FAILED_OR_WRONG_LENGTH");
        return;
    }

    uint8_t *bytes = (uint8_t *)mappedRegion;
    BOOL inputMatches = (memcmp(bytes, ZNXPCShmemProbeInput, sizeof(ZNXPCShmemProbeInput)) == 0);
    if (inputMatches) {
        memcpy(bytes + mappedLength - sizeof(ZNXPCShmemProbeOutput),
               ZNXPCShmemProbeOutput,
               sizeof(ZNXPCShmemProbeOutput));
    }

    // The receiver's unmap result is reported separately from content validation.
    int unmapResult = munmap(mappedRegion, mappedLength);
    BOOL receiverUnmapped = (unmapResult == 0);
    BOOL success = inputMatches && receiverUnmapped;
    reply(success,
          receiverUnmapped,
          (uint64_t)mappedLength,
          envelope.regionID.UUIDString,
          envelope.generationID.UUIDString,
          success ? @"MAPPED_READ_WRITE_UNMAPPED" : @"CONTENT_OR_UNMAP_CHECK_FAILED");
}

@end
