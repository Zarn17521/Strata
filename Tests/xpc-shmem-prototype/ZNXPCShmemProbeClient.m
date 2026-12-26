#import "ZNXPCShmemProbeClient.h"
#import "ZNXPCShmemProbeProtocol.h"
#import <fcntl.h>
#import <sys/mman.h>
#import <sys/stat.h>
#import <unistd.h>
#import <string.h>

static const uint64_t ZNProbeBytes = 16ULL * 1024ULL * 1024ULL;
static const uint8_t ZNProbeInput[8] = {'Z','N','S','H','M','E','M','1'};
static const uint8_t ZNProbeOutput[8] = {'Z','N','A','C','K','0','0','1'};
static NSString * const ZNProbeErrorDomain = @"com.zn.tests.xpc-shmem";

static BOOL ZNProbeFail(NSError **error, NSInteger code, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:ZNProbeErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return NO;
}

BOOL ZNRunXPCShmemProbe(NSXPCListenerEndpoint *endpoint, NSError **error) {
    if (!endpoint) return ZNProbeFail(error, 1, @"Missing receiver listener endpoint.");

    NSString *fileName = [NSString stringWithFormat:@"zn-xpc-shmem-%@.bin", NSUUID.UUID.UUIDString];
    NSString *filePath = [NSTemporaryDirectory() stringByAppendingPathComponent:fileName];
    int fd = open(filePath.fileSystemRepresentation, O_CREAT | O_EXCL | O_RDWR, 0600);
    if (fd < 0) return ZNProbeFail(error, 2, @"Could not create temporary shared backing file.");

    void *localRegion = MAP_FAILED;
    xpc_object_t shmem = NULL;
    ZNXPCShmemEnvelope *envelope = nil;
    NSXPCConnection *connection = nil;
    __block BOOL receiverUnmapped = NO;
    __block BOOL receivedReply = NO;
    __block BOOL replySuccess = NO;
    __block uint64_t receiverLength = 0;
    __block NSString *replyRegionID = @"";
    __block NSString *replyGenerationID = @"";
    __block NSString *replyStatus = @"NO_REPLY";

    NSUUID *regionID = NSUUID.UUID;
    NSUUID *generationID = NSUUID.UUID;
    BOOL backingCanBeDeleted = NO;

    if (ftruncate(fd, (off_t)ZNProbeBytes) != 0) {
        close(fd);
        unlink(filePath.fileSystemRepresentation);
        return ZNProbeFail(error, 3, @"Could not size the shared backing file.");
    }

    localRegion = mmap(NULL, (size_t)ZNProbeBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (localRegion == MAP_FAILED) {
        close(fd);
        unlink(filePath.fileSystemRepresentation);
        return ZNProbeFail(error, 4, @"Could not create the MAP_SHARED sender mapping.");
    }

    memcpy(localRegion, ZNProbeInput, sizeof(ZNProbeInput));
    shmem = xpc_shmem_create(localRegion, (size_t)ZNProbeBytes);
    if (!shmem || xpc_get_type(shmem) != XPC_TYPE_SHMEM) {
        if (shmem) xpc_release(shmem);
        munmap(localRegion, (size_t)ZNProbeBytes);
        close(fd);
        unlink(filePath.fileSystemRepresentation);
        return ZNProbeFail(error, 5, @"xpc_shmem_create did not return XPC_TYPE_SHMEM.");
    }

    NSError *envelopeError = nil;
    envelope = [[ZNXPCShmemEnvelope alloc] initWithRegionID:regionID
                                               generationID:generationID
                                                  byteLength:ZNProbeBytes
                                          sharedMemoryObject:shmem
                                                       error:&envelopeError];
    xpc_release(shmem);
    shmem = NULL;
    if (!envelope) {
        munmap(localRegion, (size_t)ZNProbeBytes);
        close(fd);
        unlink(filePath.fileSystemRepresentation);
        if (error) *error = envelopeError;
        return NO;
    }

    dispatch_semaphore_t completed = dispatch_semaphore_create(0);
    connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    connection.remoteObjectInterface = ZNXPCShmemProbeInterface();
    connection.invalidationHandler = ^{
        dispatch_semaphore_signal(completed);
    };
    [connection resume];

    id<ZNXPCShmemProbeProtocol> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *proxyError) {
        replyStatus = proxyError.localizedDescription ?: @"XPC_PROXY_ERROR";
        dispatch_semaphore_signal(completed);
    }];

    [proxy roundTripEnvelope:envelope
                  withReply:^(BOOL success,
                              BOOL unmapped,
                              uint64_t mappedLength,
                              NSString *returnedRegionID,
                              NSString *returnedGenerationID,
                              NSString *status) {
        replySuccess = success;
        receiverUnmapped = unmapped;
        receiverLength = mappedLength;
        replyRegionID = [returnedRegionID copy] ?: @"";
        replyGenerationID = [returnedGenerationID copy] ?: @"";
        replyStatus = [status copy] ?: @"EMPTY_STATUS";
        receivedReply = YES;
        dispatch_semaphore_signal(completed);
    }];

    long waitResult = dispatch_semaphore_wait(completed,
        dispatch_time(DISPATCH_TIME_NOW, 20LL * NSEC_PER_SEC));

    // Invalidate after a reply/timeout. A timeout is NOT proof that the receiver unmapped.
    [connection invalidate];
    connection = nil;

    if (waitResult == 0 && receivedReply && receiverUnmapped) {
        backingCanBeDeleted = YES;
    }

    BOOL senderSawReceiverWrite = (memcmp((uint8_t *)localRegion + ZNProbeBytes - sizeof(ZNProbeOutput),
                                         ZNProbeOutput,
                                         sizeof(ZNProbeOutput)) == 0);
    BOOL identityMatches = [replyRegionID isEqualToString:regionID.UUIDString] &&
                           [replyGenerationID isEqualToString:generationID.UUIDString];
    BOOL passed = (waitResult == 0 && receivedReply && replySuccess &&
                   receiverUnmapped && receiverLength == ZNProbeBytes &&
                   identityMatches && senderSawReceiverWrite &&
                   [replyStatus isEqualToString:@"MAPPED_READ_WRITE_UNMAPPED"]);

    munmap(localRegion, (size_t)ZNProbeBytes);
    close(fd);
    if (backingCanBeDeleted) {
        unlink(filePath.fileSystemRepresentation);
    } else {
        // Keep the backing file quarantined if the receiver did not confirm unmap.
        NSLog(@"ZN XPC shmem probe: backing file quarantined pending process-exit reconciliation: %@", filePath);
    }

    if (!passed) {
        NSString *message = [NSString stringWithFormat:
            @"XPC shmem probe failed or timed out. status=%@ length=%llu receiverUnmapped=%@ identityMatches=%@ sharedWrite=%@ backingFile=%@",
            replyStatus, (unsigned long long)receiverLength,
            receiverUnmapped ? @"YES" : @"NO",
            identityMatches ? @"YES" : @"NO",
            senderSawReceiverWrite ? @"YES" : @"NO",
            backingCanBeDeleted ? @"released" : filePath];
        return ZNProbeFail(error, 6, message);
    }

    return YES;
}
