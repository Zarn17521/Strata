#import "StrataRAMDonorTest.h"
#import <mach/mach.h>
#import <os/proc.h>
#import <sys/mman.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <errno.h>
#import <unistd.h>
#import <string.h>
#import <float.h>


static NSDictionary *ZNMemorySample(void) {
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    BOOL ok = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS;
    uint64_t available = os_proc_available_memory();
    return @{
        @"footprintReported": @(ok),
        @"footprintBytes": @(ok ? vm.phys_footprint : 0),
        @"availableBytes": @(available),
        @"sampledAt": @(NSDate.date.timeIntervalSince1970)
    };
}

static BOOL ZNPing(NSXPCConnection *connection, uint64_t sequence, double timeoutSeconds,
                   double *latencyMS, NSUInteger *timeouts, NSUInteger *disconnects) {
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block BOOL replied = NO;
    __block uint64_t echoed = UINT64_MAX;
    double started = NSProcessInfo.processInfo.systemUptime;
    id<ZNRAMDonorTestHost> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        (void)error;
        dispatch_semaphore_signal(semaphore);
    }];
    [proxy ping:sequence reply:^(uint64_t echoedSequence, double hostTimestamp) {
        (void)hostTimestamp;
        echoed = echoedSequence;
        replied = YES;
        dispatch_semaphore_signal(semaphore);
    }];
    long wait = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSeconds * NSEC_PER_SEC)));
    double elapsed = (NSProcessInfo.processInfo.systemUptime - started) * 1000.0;
    if (wait != 0) {
        (*timeouts)++;
        return NO;
    }
    if (!replied || echoed != sequence) {
        (*disconnects)++;
        return NO;
    }
    *latencyMS = elapsed;
    return YES;
}

static uint8_t ZNHostPatternByte(size_t offset) {
    static const uint8_t magic[] = {'Z','N','M','A','P','S','H','R'};
    if (offset < sizeof(magic)) return magic[offset];
    return (uint8_t)((offset * 131u + (offset >> 8) * 17u + 0x5Au) & 0xFFu);
}
static uint8_t ZNGuestPatternByte(size_t offset) {
    static const uint8_t magic[] = {'Z','N','G','U','E','S','T','2'};
    if (offset < sizeof(magic)) return magic[offset];
    return (uint8_t)((offset * 29u + (offset >> 7) * 11u + 0xA5u) & 0xFFu);
}

static BOOL ZNWaitForReply(dispatch_semaphore_t semaphore, NSTimeInterval timeout) {
    return dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) == 0;
}

static NSMutableDictionary *ZNRunSharedMemoryStage(NSXPCConnection *connection, NSString *appGroupID,
                                                     NSUInteger megabytes, uint64_t *hostPidOut,
                                                     NSXPCConnection *intruderConnection,
                                                     NSMutableDictionary *connectionIsolation) {
    size_t size = (size_t)megabytes * 1024u * 1024u;
    NSString *token = NSUUID.UUID.UUIDString.lowercaseString;
    NSMutableDictionary *stage = [@{
        @"sizeMB":@(megabytes), @"regionSizeBytes":@(size),
        @"hostMmapPassed":@NO, @"guestMmapPassed":@NO,
        @"hostToGuestReadPassed":@NO, @"guestToHostReadPassed":@NO,
        @"sharedMemoryWritePassed":@NO, @"hostMunmapPassed":@NO,
        @"guestMunmapPassed":@NO, @"releasePassed":@NO,
        @"byteMismatches":@0, @"hostByteMismatches":@0,
        @"mappedAddress":@{@"host":[NSNull null], @"guest":[NSNull null]},
        @"stageToken":token
    } mutableCopy];

    dispatch_semaphore_t prepared = dispatch_semaphore_create(0);
    __block BOOL hostOK = NO;
    __block uint64_t hostPID = 0, hostAddress = 0, hostSize = 0;
    __block NSString *prepareError = nil;
    id<ZNRAMDonorTestHost> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        prepareError = error.localizedDescription ?: @"Host XPC prepare failed.";
        dispatch_semaphore_signal(prepared);
    }];
    [proxy prepareSharedMemoryStage:token sizeMB:megabytes reply:^(BOOL ok, uint64_t pid, uint64_t address, uint64_t bytes, NSString *errorMessage) {
        hostOK = ok; hostPID = pid; hostAddress = address; hostSize = bytes; prepareError = errorMessage;
        dispatch_semaphore_signal(prepared);
    }];
    BOOL prepareReply = ZNWaitForReply(prepared, 15.0);
    // Preserve the Host PID from a failure reply for diagnostics. Assign only
    // after the wait so a late XPC callback cannot write through this stack pointer.
    if (hostPidOut && hostPID) *hostPidOut = hostPID;
    if (!prepareReply || !hostOK || hostSize != size) {
        // The Host may have completed creation just as the reply timed out.
        // Ask it to dispose of this token even when Guest never received the mapping metadata.
        dispatch_semaphore_t abortSignal = dispatch_semaphore_create(0);
        id<ZNRAMDonorTestHost> abortProxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            (void)error; dispatch_semaphore_signal(abortSignal);
        }];
        [abortProxy finishSharedMemoryStage:token sizeMB:megabytes guestMunmapPassed:YES
                                     reply:^(BOOL hostUnmapped, BOOL unlinked, BOOL released, uint64_t address, NSString *message) {
            (void)hostUnmapped; (void)unlinked; (void)released; (void)address; (void)message;
            dispatch_semaphore_signal(abortSignal);
        }];
        (void)ZNWaitForReply(abortSignal, 5.0);
        stage[@"error"] = prepareError ?: @"Host did not prepare a valid shared mapping.";
        stage[@"releasePassed"] = @NO;
        if (intruderConnection) [intruderConnection invalidate];
        return stage;
    }
    stage[@"hostMmapPassed"] = @YES;
    stage[@"mappedAddress"] = @{@"host":@(hostAddress), @"guest":[NSNull null]};
    if (hostPidOut) *hostPidOut = hostPID;

    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics/SharedMemoryProof" isDirectory:YES];
    NSString *filename = [NSString stringWithFormat:@"shared-mem-%@.bin", token];
    NSURL *fileURL = [directory URLByAppendingPathComponent:filename];
    NSString *filePath = fileURL.path;
    // The stage token is generated locally as a UUID. Open the shared proof
    // directory and address the exact child filename with openat.
    int directoryFD = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    int fd = directoryFD >= 0
        ? openat(directoryFD, filename.fileSystemRepresentation, O_RDWR | O_NOFOLLOW, 0)
        : -1;
    int openError = errno;
    if (directoryFD >= 0) close(directoryFD);
    struct stat st = {0};
    BOOL fileValid = fd >= 0 && fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && (uint64_t)st.st_size == size;
    if (fd < 0) stage[@"error"] = [NSString stringWithFormat:@"Backing file open failed: %d", openError];
    void *mapping = fileValid ? mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) : MAP_FAILED;
    if (fd >= 0) close(fd);
    BOOL guestMapped = mapping != MAP_FAILED;
    stage[@"guestMmapPassed"] = @(guestMapped);
    if (guestMapped) {
        stage[@"mappedAddress"] = @{@"host":@(hostAddress), @"guest":@((uint64_t)(uintptr_t)mapping)};
        uint8_t *bytes = mapping;
        uint64_t mismatches = 0;
        for (size_t i = 0; i < size; i++) if (bytes[i] != ZNHostPatternByte(i)) mismatches++;
        stage[@"byteMismatches"] = @(mismatches);
        BOOL hostToGuest = mismatches == 0;
        stage[@"hostToGuestReadPassed"] = @(hostToGuest);
        for (size_t i = 0; i < size; i++) bytes[i] = ZNGuestPatternByte(i);
        BOOL writeSynced = msync(mapping, size, MS_SYNC) == 0;
        stage[@"sharedMemoryWritePassed"] = @(writeSynced);
        if (intruderConnection && connectionIsolation) {
            // A second XPC peer must neither finish another Guest's stage nor
            // trigger cleanup of that still-live stage when it disconnects.
            dispatch_semaphore_t intruderFinish = dispatch_semaphore_create(0);
            __block BOOL intruderHostUnmapped = NO, intruderUnlinked = NO, intruderReleased = NO;
            __block BOOL intruderXPCError = NO;
            id<ZNRAMDonorTestHost> intruderProxy = [intruderConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                (void)error; intruderXPCError = YES; dispatch_semaphore_signal(intruderFinish);
            }];
            [intruderProxy finishSharedMemoryStage:token sizeMB:megabytes guestMunmapPassed:YES
                                             reply:^(BOOL hostOK2, BOOL fileUnlinked, BOOL releaseOK, uint64_t address, NSString *message) {
                (void)address; (void)message;
                intruderHostUnmapped = hostOK2; intruderUnlinked = fileUnlinked; intruderReleased = releaseOK;
                dispatch_semaphore_signal(intruderFinish);
            }];
            BOOL intruderReply = ZNWaitForReply(intruderFinish, 10.0);
            BOOL wrongPeerRejected = intruderReply && !intruderXPCError &&
                                     !intruderHostUnmapped && !intruderUnlinked && !intruderReleased;
            connectionIsolation[@"wrongPeerFinishRejected"] = @(wrongPeerRejected);
            dispatch_semaphore_t peerInvalidated = dispatch_semaphore_create(0);
            intruderConnection.invalidationHandler = ^{ dispatch_semaphore_signal(peerInvalidated); };
            [intruderConnection invalidate];
            BOOL peerInvalidationObserved = ZNWaitForReply(peerInvalidated, 5.0);
            connectionIsolation[@"peerInvalidationObserved"] = @(peerInvalidationObserved);
            BOOL primaryFileSurvived = [NSFileManager.defaultManager fileExistsAtPath:filePath];
            connectionIsolation[@"primaryFileSurvivedPeerDisconnect"] = @(primaryFileSurvived);
        }
        dispatch_semaphore_t verified = dispatch_semaphore_create(0);
        __block BOOL hostVerified = NO;
        __block uint64_t hostMismatches = UINT64_MAX;
        __block NSString *verifyError = nil;
        id<ZNRAMDonorTestHost> verifyProxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            verifyError = error.localizedDescription ?: @"Host XPC verify failed.";
            dispatch_semaphore_signal(verified);
        }];
        [verifyProxy verifyGuestSharedMemoryStage:token sizeMB:megabytes
                            guestToHostReadPassed:writeSynced
                                   byteMismatches:mismatches
                                            reply:^(BOOL ok, uint64_t mismatchCount, NSString *errorMessage) {
            hostVerified = ok; hostMismatches = mismatchCount; verifyError = errorMessage;
            dispatch_semaphore_signal(verified);
        }];
        BOOL verifyReply = ZNWaitForReply(verified, 30.0);
        stage[@"hostByteMismatches"] = @(hostMismatches == UINT64_MAX ? 0 : hostMismatches);
        stage[@"guestToHostReadPassed"] = @(verifyReply && hostVerified && hostMismatches == 0);
        stage[@"sharedMemoryWritePassed"] = @(writeSynced && verifyReply && hostVerified && hostMismatches == 0);
        if (connectionIsolation) {
            BOOL isolated = [connectionIsolation[@"wrongPeerFinishRejected"] boolValue] &&
                            [connectionIsolation[@"peerInvalidationObserved"] boolValue] &&
                            [connectionIsolation[@"primaryFileSurvivedPeerDisconnect"] boolValue] &&
                            verifyReply && hostVerified && hostMismatches == 0;
            connectionIsolation[@"primaryStageSurvivedPeerDisconnect"] = @(verifyReply && hostVerified && hostMismatches == 0);
            connectionIsolation[@"passed"] = @(isolated);
        }
        if (!verifyReply) stage[@"error"] = verifyError ?: @"Host verification timed out.";
    } else {
        stage[@"error"] = @"Guest could not safely open, validate, or MAP_SHARED the Host backing file.";
    }

    if (intruderConnection) [intruderConnection invalidate];
    BOOL guestUnmapped = !guestMapped || munmap(mapping, size) == 0;
    stage[@"guestMunmapPassed"] = @(guestUnmapped);
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __block BOOL hostUnmapped = NO, unlinked = NO, released = NO;
    __block NSString *finishError = nil;
    id<ZNRAMDonorTestHost> finishProxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        finishError = error.localizedDescription ?: @"Host XPC cleanup failed.";
        dispatch_semaphore_signal(finished);
    }];
    [finishProxy finishSharedMemoryStage:token sizeMB:megabytes guestMunmapPassed:guestUnmapped
                                  reply:^(BOOL hostOK2, BOOL fileUnlinked, BOOL releaseOK, uint64_t address, NSString *errorMessage) {
        (void)address;
        hostUnmapped = hostOK2; unlinked = fileUnlinked; released = releaseOK; finishError = errorMessage;
        dispatch_semaphore_signal(finished);
    }];
    BOOL finishReply = ZNWaitForReply(finished, 15.0);
    stage[@"hostMunmapPassed"] = @(finishReply && hostUnmapped);
    stage[@"releasePassed"] = @(finishReply && released && guestUnmapped && hostUnmapped && unlinked);
    stage[@"fileUnlinked"] = @(finishReply && unlinked);
    if (!finishReply || !released) stage[@"cleanupError"] = finishError ?: @"One or more cleanup operations failed.";
    return stage;
}


static NSArray<NSDictionary *> *ZNRunVirtualMappingCapacityStages(NSString *appGroupID) {
    // This is deliberately a sparse, file-backed virtual-mapping probe, NOT a
    // production Donor allocation. Only three pages per stage are touched, so
    // a 1024 MiB maximum virtual mapping does not intentionally commit or fill 1024 MiB RAM.
    NSArray<NSNumber *> *sizesMB = @[@128, @256, @384, @512, @768, @1024];
    NSURL *root = appGroupID.length
        ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID]
        : nil;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics/VirtualMappingProof" isDirectory:YES];
    NSError *directoryError = nil;
    BOOL directoryReady = root && [NSFileManager.defaultManager createDirectoryAtURL:directory
                                                        withIntermediateDirectories:YES
                                                                         attributes:nil
                                                                              error:&directoryError];
    NSMutableArray<NSDictionary *> *results = [NSMutableArray arrayWithCapacity:sizesMB.count];
    BOOL stopAfterFailure = !directoryReady;
    for (NSNumber *number in sizesMB) {
        NSUInteger megabytes = number.unsignedIntegerValue;
        uint64_t requestedBytes = (uint64_t)megabytes * 1024ull * 1024ull;
        NSString *filename = [NSString stringWithFormat:@"virtual-map-%@.bin", NSUUID.UUID.UUIDString.lowercaseString];
        NSString *path = [directory URLByAppendingPathComponent:filename].path;
        int fd = -1;
        void *mapping = MAP_FAILED;
        BOOL mapPassed = NO, samplePassed = NO, unmapPassed = NO, removed = NO;
        NSUInteger samplePages = 0;
        NSString *errorMessage = nil;
        if (!stopAfterFailure) {
            fd = open(path.fileSystemRepresentation, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR);
            if (fd < 0) {
                errorMessage = [NSString stringWithFormat:@"Backing file open failed: %d", errno];
            } else if (ftruncate(fd, (off_t)requestedBytes) != 0) {
                errorMessage = [NSString stringWithFormat:@"Sparse file resize failed: %d", errno];
            } else {
                mapping = mmap(NULL, (size_t)requestedBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
                mapPassed = mapping != MAP_FAILED;
                if (!mapPassed) errorMessage = [NSString stringWithFormat:@"mmap failed: %d", errno];
            }
            if (mapPassed) {
                volatile uint8_t *bytes = (volatile uint8_t *)mapping;
                size_t page = (size_t)getpagesize();
                size_t offsets[] = {0, (size_t)(requestedBytes / 2u), (size_t)requestedBytes - page};
                samplePassed = YES;
                for (NSUInteger i = 0; i < sizeof(offsets) / sizeof(offsets[0]); i++) {
                    size_t offset = (offsets[i] / page) * page;
                    uint8_t expected = (uint8_t)(0x5Au + (uint8_t)i + (uint8_t)(megabytes & 0xFFu));
                    bytes[offset] = expected;
                    if (bytes[offset] != expected) samplePassed = NO;
                    samplePages++;
                }
                if (!samplePassed) errorMessage = @"Sparse mapping sample write/read mismatch.";
            }
        } else {
            errorMessage = @"Skipped because the previous capacity stage failed.";
        }
        if (mapping != MAP_FAILED) unmapPassed = munmap(mapping, (size_t)requestedBytes) == 0;
        if (fd >= 0) close(fd);
        if (path.length) {
            removed = unlink(path.fileSystemRepresentation) == 0 || access(path.fileSystemRepresentation, F_OK) != 0;
        }
        BOOL passed = !stopAfterFailure && mapPassed && samplePassed && unmapPassed && removed;
        NSDictionary *entry = @{
            @"sizeMB": @(megabytes),
            @"requestedVirtualBytes": @(requestedBytes),
            @"mappedVirtualBytes": @(mapPassed ? requestedBytes : 0),
            @"samplePagesTouched": @(samplePages),
            @"sampleBytesTouched": @(samplePages),
            @"mmapPassed": @(mapPassed),
            @"sampleWriteReadPassed": @(samplePassed),
            @"munmapPassed": @(unmapPassed),
            @"backingFileRemoved": @(removed),
            @"passed": @(passed),
            @"method": @"sparse-file-backed-virtual-mapping; three pages touched only",
            @"error": errorMessage ?: (passed ? @"" : @"One or more mapping or cleanup checks failed.")
        };
        [results addObject:entry];
        if (!passed) stopAfterFailure = YES;
    }
    return results;
}

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID, NSString *guestBundleID) {
    @autoreleasepool {
        NSDate *startedAt = NSDate.date;
        __block NSUInteger timeouts = 0, disconnects = 0, unexpectedInterruptions = 0;
        NSMutableArray<NSNumber *> *latencies = [NSMutableArray arrayWithCapacity:100];
        BOOL initialConnected = endpoint != nil, allRequestsPassed = NO, reconnectPassed = NO;
        NSXPCConnection *(^makeConnection)(void) = ^NSXPCConnection *{
            NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
            connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorGuestBridgeV1)];
            connection.interruptionHandler = ^{ @synchronized (latencies) { unexpectedInterruptions++; } };
            connection.invalidationHandler = ^{};
            [connection resume];
            return connection;
        };

        NSXPCConnection *connection = endpoint ? makeConnection() : nil;
        if (connection) {
            NSUInteger passed = 0;
            for (uint64_t sequence = 1; sequence <= 100; sequence++) {
                double latency = 0;
                if (ZNPing(connection, sequence, 2.0, &latency, &timeouts, &disconnects)) {
                    passed++; [latencies addObject:@(latency)];
                }
            }
            allRequestsPassed = passed == 100;
            [connection invalidate];
            NSXPCConnection *reconnected = makeConnection();
            double reconnectLatency = 0;
            reconnectPassed = ZNPing(reconnected, 101, 2.0, &reconnectLatency, &timeouts, &disconnects);
            [reconnected invalidate];
        }


        NSMutableArray<NSDictionary *> *stages = [NSMutableArray arrayWithCapacity:3];
        NSMutableArray<NSDictionary *> *repeatedCycles = [NSMutableArray arrayWithCapacity:5];
        NSMutableDictionary *connectionIsolation = [@{
            @"wrongPeerFinishRejected":@NO, @"peerInvalidationObserved":@NO,
            @"primaryFileSurvivedPeerDisconnect":@NO,
            @"primaryStageSurvivedPeerDisconnect":@NO, @"passed":@NO
        } mutableCopy];
        uint64_t hostPid = 0;
        if (endpoint) {
            NSXPCConnection *stageConnection = makeConnection();
            for (NSNumber *size in @[@16, @32, @64]) {
                uint64_t stageHostPid = 0;
                BOOL isolateThisStage = size.unsignedIntegerValue == 16;
                NSXPCConnection *intruderConnection = isolateThisStage ? makeConnection() : nil;
                NSDictionary *stage = ZNRunSharedMemoryStage(stageConnection, appGroupID,
                                                              size.unsignedIntegerValue, &stageHostPid,
                                                              intruderConnection,
                                                              isolateThisStage ? connectionIsolation : nil);
                if (!hostPid && stageHostPid) hostPid = stageHostPid;
                [stages addObject:stage];
            }
            // Repeated create/map/read/write/unmap/unlink cycles catch stale
            // tokens, leaked descriptors, and state retained between stages.
            for (NSUInteger cycle = 1; cycle <= 5; cycle++) {
                uint64_t cycleHostPid = 0;
                NSDictionary *raw = ZNRunSharedMemoryStage(stageConnection, appGroupID, 16, &cycleHostPid, nil, nil);
                NSMutableDictionary *cycleReport = [raw mutableCopy];
                cycleReport[@"cycle"] = @(cycle);
                [repeatedCycles addObject:cycleReport];
                if (!hostPid && cycleHostPid) hostPid = cycleHostPid;
            }
            [stageConnection invalidate];
        }
        BOOL stagesPassed = stages.count == 3;
        NSArray *requiredStageKeys = @[@"hostMmapPassed", @"guestMmapPassed", @"hostToGuestReadPassed",
                                       @"guestToHostReadPassed", @"sharedMemoryWritePassed",
                                       @"hostMunmapPassed", @"guestMunmapPassed", @"releasePassed"];
        BOOL (^stagePassed)(NSDictionary *) = ^BOOL(NSDictionary *stage) {
            for (NSString *key in requiredStageKeys) if (![stage[key] boolValue]) return NO;
            return [stage[@"byteMismatches"] unsignedLongLongValue] == 0 &&
                   [stage[@"hostByteMismatches"] unsignedLongLongValue] == 0;
        };
        for (NSDictionary *stage in stages) if (!stagePassed(stage)) stagesPassed = NO;
        BOOL repeatedCyclesPassed = repeatedCycles.count == 5;
        for (NSDictionary *cycle in repeatedCycles) if (!stagePassed(cycle)) repeatedCyclesPassed = NO;

        // Exercise the production Donor Bridge manager, not the smaller diagnostic
        // proof-stage API (which intentionally supports only 16/32/64 MiB and
        // touches every byte). Negotiate the live Auto budget, then sparsely map
        // that current ceiling without populating pages.
        NSMutableDictionary *managerCapacity = [@{
            @"activeLimitBytes": @0,
            @"firstRegionAccepted": @NO, @"guestSparseMapPassed": @NO,
            @"overLimitRejected": @NO, @"firstRegionReleased": @NO,
            @"backingFileRemoved": @NO, @"sessionClosed": @NO, @"passed": @NO,
            @"sessionOpenError": @"", @"firstRegionError": @"", @"guestMapError": @""
        } mutableCopy];
        if (endpoint && appGroupID.length) {
            NSXPCConnection *capacityConnection = makeConnection();
            id<ZNDonorGuestBridgeV1> capacityBridge = [capacityConnection remoteObjectProxyWithErrorHandler:^(NSError *error) { (void)error; }];
            dispatch_semaphore_t opened = dispatch_semaphore_create(0);
            __block BOOL sessionOpened = NO;
            __block NSString *capacitySession = nil;
            __block uint64_t negotiatedCapacityBytes = 0;
            [capacityBridge openDonorSessionForGuestBundleID:guestBundleID
                                             protocolVersion:ZNDonorGuestBridgeProtocolVersion
                                          requestedFeatures:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]
                                                      reply:^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maxBytes, NSArray<NSString *> *features, NSString *errorMessage) {
                (void)version; (void)features;
                sessionOpened = accepted; capacitySession = token; negotiatedCapacityBytes = maxBytes;
                managerCapacity[@"sessionOpenError"] = errorMessage ?: @"";
                managerCapacity[@"activeLimitBytes"] = @(maxBytes);
                dispatch_semaphore_signal(opened);
            }];
            BOOL openReply = ZNWaitForReply(opened, 15.0);
            __block NSString *capacityRegionID = nil;
            __block NSString *capacityRelativePath = nil;
            __block uint64_t capacityBytes = 0;
            __block BOOL firstAccepted = NO;
            __block NSString *firstRegionError = nil;
            if (openReply && sessionOpened && capacitySession.length) {
                dispatch_semaphore_t requested = dispatch_semaphore_create(0);
                [capacityBridge requestDonorRegionForSession:capacitySession
                                                 minimumBytes:16ull * 1024ull * 1024ull
                                                preferredBytes:negotiatedCapacityBytes
                                                    alignment:4096
                                                       purpose:@"sparse-auto-capacity-proof"
                                                         reply:^(BOOL accepted, NSString *regionID, NSString *relativePath, uint64_t bytes, NSString *errorMessage) {
                    firstRegionError = errorMessage; firstAccepted = accepted; capacityRegionID = regionID;
                    capacityRelativePath = relativePath; capacityBytes = bytes;
                    dispatch_semaphore_signal(requested);
                }];
                BOOL requestReply = ZNWaitForReply(requested, 20.0);
                firstAccepted = requestReply && firstAccepted && capacityRegionID.length &&
                                capacityBytes >= 16ull * 1024ull * 1024ull &&
                                capacityBytes <= negotiatedCapacityBytes &&
                                [capacityRelativePath hasPrefix:@"Library/StrataDonor/Regions/"] &&
                                ![capacityRelativePath containsString:@".."] &&
                                ![capacityRelativePath hasPrefix:@"/"];
                managerCapacity[@"firstRegionAccepted"] = @(firstAccepted);
                managerCapacity[@"firstRegionError"] = firstRegionError ?: (requestReply ? @"Provider rejected region without an error message." : @"Timed out waiting for Provider region reply.");
            }
            BOOL sparseGuestMapPassed = NO;
            NSString *capacityFilePath = nil;
            if (firstAccepted) {
                NSURL *groupRoot = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
                capacityFilePath = [groupRoot URLByAppendingPathComponent:capacityRelativePath].path;
                int capacityFD = open(capacityFilePath.fileSystemRepresentation, O_RDWR | O_NOFOLLOW);
                struct stat capacityStat = {0};
                int capacityOpenErrno = capacityFD < 0 ? errno : 0;
                int capacityStatResult = capacityFD >= 0 ? fstat(capacityFD, &capacityStat) : -1;
                int capacityStatErrno = capacityStatResult != 0 ? errno : 0;
                BOOL validFile = capacityFD >= 0 && capacityStatResult == 0 &&
                                 S_ISREG(capacityStat.st_mode) &&
                                 (uint64_t)capacityStat.st_size == capacityBytes;
                void *capacityMapping = validFile
                    ? mmap(NULL, (size_t)capacityBytes, PROT_READ | PROT_WRITE, MAP_SHARED, capacityFD, 0)
                    : MAP_FAILED;
                sparseGuestMapPassed = capacityMapping != MAP_FAILED;
                if (!validFile) managerCapacity[@"guestMapError"] = [NSString stringWithFormat:@"open errno=%d; fstat errno=%d; fileSize=%llu; expected=%llu", capacityOpenErrno, capacityStatErrno, (unsigned long long)capacityStat.st_size, (unsigned long long)capacityBytes];
                else if (capacityMapping == MAP_FAILED) managerCapacity[@"guestMapError"] = [NSString stringWithFormat:@"mmap errno=%d", errno];
                if (capacityMapping != MAP_FAILED) munmap(capacityMapping, (size_t)capacityBytes);
                if (capacityFD >= 0) close(capacityFD);
                managerCapacity[@"guestSparseMapPassed"] = @(sparseGuestMapPassed);
            }
            BOOL overLimitRejected = NO;
            if (firstAccepted && sparseGuestMapPassed) {
                dispatch_semaphore_t rejected = dispatch_semaphore_create(0);
                __block BOOL secondAccepted = YES;
                __block BOOL secondReply = NO;
                [capacityBridge requestDonorRegionForSession:capacitySession
                                                 minimumBytes:16ull * 1024ull * 1024ull
                                                preferredBytes:16ull * 1024ull * 1024ull
                                                    alignment:4096
                                                       purpose:@"over-limit-negative-proof"
                                                         reply:^(BOOL accepted, NSString *regionID, NSString *relativePath, uint64_t bytes, NSString *errorMessage) {
                    (void)regionID; (void)relativePath; (void)bytes; (void)errorMessage;
                    secondAccepted = accepted; secondReply = YES; dispatch_semaphore_signal(rejected);
                }];
                BOOL rejectionReply = ZNWaitForReply(rejected, 15.0);
                overLimitRejected = rejectionReply && secondReply && !secondAccepted;
                managerCapacity[@"overLimitRejected"] = @(overLimitRejected);
            }
            __block BOOL firstReleased = NO;
            if (firstAccepted && sparseGuestMapPassed) {
                dispatch_semaphore_t released = dispatch_semaphore_create(0);
                [capacityBridge releaseDonorRegionForSession:capacitySession regionID:capacityRegionID
                                         guestUnmapConfirmed:YES
                                                       reply:^(BOOL releasedOK, NSString *errorMessage) {
                    (void)errorMessage; firstReleased = releasedOK; dispatch_semaphore_signal(released);
                }];
                firstReleased = ZNWaitForReply(released, 15.0) && firstReleased;
                managerCapacity[@"firstRegionReleased"] = @(firstReleased);
            }
            BOOL backingFileRemoved = capacityFilePath.length &&
                ![NSFileManager.defaultManager fileExistsAtPath:capacityFilePath];
            managerCapacity[@"backingFileRemoved"] = @(backingFileRemoved);
            __block BOOL sessionClosed = NO;
            if (openReply && sessionOpened && capacitySession.length) {
                dispatch_semaphore_t closed = dispatch_semaphore_create(0);
                [capacityBridge closeDonorSession:capacitySession reply:^(BOOL closedOK, NSString *errorMessage) {
                    (void)errorMessage; sessionClosed = closedOK; dispatch_semaphore_signal(closed);
                }];
                sessionClosed = ZNWaitForReply(closed, 15.0) && sessionClosed;
                managerCapacity[@"sessionClosed"] = @(sessionClosed);
            }
            managerCapacity[@"passed"] = @(firstAccepted && sparseGuestMapPassed &&
                overLimitRejected && firstReleased && backingFileRemoved && sessionClosed);
            [capacityConnection invalidate];
        }
        // Request the full configured 1024 MiB target independently of the
        // Auto-capacity smoke test. A smaller live Provider quota is recorded as
        // BLOCKED_CAPACITY, not mislabeled as a successful 1 GiB test. If granted,
        // touch only three pages to prove the full virtual region maps without
        // intentionally committing or memset-filling 1 GiB of physical memory.
        NSMutableDictionary *fullCapacity1024 = [@{
            @"requestedMiB": @1024, @"requestedBytes": @(1024ull * 1024ull * 1024ull),
            @"status": @"NOT_RUN", @"requestAccepted": @NO, @"regionBytes": @0,
            @"guestSparseMapPassed": @NO, @"mapAcknowledged": @NO,
            @"guestUnmapPassed": @NO, @"regionReleased": @NO,
            @"sessionClosed": @NO, @"passed": @NO, @"error": @""
        } mutableCopy];
        if (endpoint && appGroupID.length && guestBundleID.length) {
            NSXPCConnection *fullConnection = makeConnection();
            id<ZNDonorGuestBridgeV1> fullBridge = [fullConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                fullCapacity1024[@"error"] = error.localizedDescription ?: @"1024 MiB test XPC error.";
            }];
            dispatch_semaphore_t fullOpened = dispatch_semaphore_create(0);
            __block BOOL fullSessionOK = NO;
            __block NSString *fullSessionToken = nil;
            __block uint64_t fullNegotiatedCapacityBytes = 0;
            [fullBridge openDonorSessionForGuestBundleID:guestBundleID
                                        protocolVersion:ZNDonorGuestBridgeProtocolVersion
                                     requestedFeatures:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]
                                                 reply:^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maxBytes, NSArray<NSString *> *features, NSString *errorMessage) {
                (void)features;
                fullSessionOK = accepted && version == ZNDonorGuestBridgeProtocolVersion;
                fullSessionToken = token;
                fullNegotiatedCapacityBytes = maxBytes;
                fullCapacity1024[@"negotiatedCapacityBytes"] = @(maxBytes);
                fullCapacity1024[@"negotiatedCapacityMiB"] = @(maxBytes / (1024ull * 1024ull));
                if (errorMessage.length) fullCapacity1024[@"error"] = errorMessage;
                dispatch_semaphore_signal(fullOpened);
            }];
            BOOL fullOpenReply = ZNWaitForReply(fullOpened, 15.0);
            if (fullOpenReply && fullSessionOK && fullSessionToken.length) {
                dispatch_semaphore_t fullRequested = dispatch_semaphore_create(0);
                __block BOOL fullRequestOK = NO;
                __block NSString *fullRegionID = nil;
                __block NSString *fullRelativePath = nil;
                __block uint64_t fullRegionBytes = 0;
                [fullBridge requestDonorRegionForSession:fullSessionToken
                                            minimumBytes:1024ull * 1024ull * 1024ull
                                           preferredBytes:1024ull * 1024ull * 1024ull
                                               alignment:4096
                                                  purpose:@"full-capacity-1024mib-test"
                                                    reply:^(BOOL accepted, NSString *regionID, NSString *relativePath, uint64_t bytes, NSString *errorMessage) {
                    fullRequestOK = accepted; fullRegionID = regionID;
                    fullRelativePath = relativePath; fullRegionBytes = bytes;
                    if (errorMessage.length) fullCapacity1024[@"error"] = errorMessage;
                    dispatch_semaphore_signal(fullRequested);
                }];
                BOOL fullRequestReply = ZNWaitForReply(fullRequested, 20.0);
                fullRequestOK = fullRequestReply && fullRequestOK && fullRegionID.length &&
                    fullRegionBytes == 1024ull * 1024ull * 1024ull &&
                    [fullRelativePath hasPrefix:@"Library/StrataDonor/Regions/"] &&
                    ![fullRelativePath containsString:@".."] && ![fullRelativePath hasPrefix:@"/"];
                fullCapacity1024[@"requestAccepted"] = @(fullRequestOK);
                fullCapacity1024[@"regionBytes"] = @(fullRegionBytes);
                if (fullRequestOK) {
                    NSURL *fullRoot = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
                    NSString *fullPath = [fullRoot URLByAppendingPathComponent:fullRelativePath].path;
                    int fullFD = open(fullPath.fileSystemRepresentation, O_RDWR | O_NOFOLLOW);
                    struct stat fullStat = {0};
                    BOOL fullFileOK = fullFD >= 0 && fstat(fullFD, &fullStat) == 0 &&
                        S_ISREG(fullStat.st_mode) && (uint64_t)fullStat.st_size == fullRegionBytes;
                    void *fullMapping = fullFileOK
                        ? mmap(NULL, (size_t)fullRegionBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fullFD, 0)
                        : MAP_FAILED;
                    BOOL fullMapped = fullMapping != MAP_FAILED;
                    if (fullMapped) {
                        volatile uint8_t *fullBytes = (volatile uint8_t *)fullMapping;
                        size_t pageSize = (size_t)getpagesize();
                        size_t offsets[] = {0, (size_t)(fullRegionBytes / 2u), (size_t)fullRegionBytes - pageSize};
                        fullMapped = YES;
                        for (NSUInteger pageIndex = 0; pageIndex < 3; pageIndex++) {
                            size_t offset = (offsets[pageIndex] / pageSize) * pageSize;
                            uint8_t expected = (uint8_t)(0xA1u + pageIndex);
                            fullBytes[offset] = expected;
                            if (fullBytes[offset] != expected) fullMapped = NO;
                        }
                    }
                    fullCapacity1024[@"guestSparseMapPassed"] = @(fullMapped);
                    __block BOOL fullAck = NO;
                    if (fullMapped) {
                        dispatch_semaphore_t fullAcknowledged = dispatch_semaphore_create(0);
                        [fullBridge confirmDonorRegionMappedForSession:fullSessionToken
                                                               regionID:fullRegionID
                                                        guestMappedBytes:fullRegionBytes
                                                                   reply:^(BOOL accepted, NSString *errorMessage) {
                            fullAck = accepted;
                            if (errorMessage.length) fullCapacity1024[@"error"] = errorMessage;
                            dispatch_semaphore_signal(fullAcknowledged);
                        }];
                        fullAck = ZNWaitForReply(fullAcknowledged, 15.0) && fullAck;
                    }
                    fullCapacity1024[@"mapAcknowledged"] = @(fullAck);
                    BOOL fullUnmapped = fullMapping == MAP_FAILED ||
                        munmap(fullMapping, (size_t)fullRegionBytes) == 0;
                    if (fullFD >= 0) close(fullFD);
                    fullCapacity1024[@"guestUnmapPassed"] = @(fullUnmapped);
                    __block BOOL fullReleased = NO;
                    if (fullUnmapped) {
                        dispatch_semaphore_t fullReleasedSignal = dispatch_semaphore_create(0);
                        [fullBridge releaseDonorRegionForSession:fullSessionToken
                                                       regionID:fullRegionID
                                              guestUnmapConfirmed:YES
                                                            reply:^(BOOL releasedOK, NSString *errorMessage) {
                            fullReleased = releasedOK;
                            if (errorMessage.length) fullCapacity1024[@"error"] = errorMessage;
                            dispatch_semaphore_signal(fullReleasedSignal);
                        }];
                        fullReleased = ZNWaitForReply(fullReleasedSignal, 15.0) && fullReleased;
                    }
                    fullCapacity1024[@"regionReleased"] = @(fullReleased);
                    fullCapacity1024[@"passed"] = @(fullMapped && fullAck && fullUnmapped && fullReleased);
                    fullCapacity1024[@"status"] = [fullCapacity1024[@"passed"] boolValue] ? @"PASS" : @"FAIL";
                } else {
                    fullCapacity1024[@"status"] = @"BLOCKED_CAPACITY";
                    if (![fullCapacity1024[@"error"] length]) {
                        fullCapacity1024[@"error"] = fullRequestReply
                            ? @"Provider did not grant the exact 1024 MiB request under its current configured/physical/Auto quota."
                            : @"Timed out waiting for the exact 1024 MiB Provider request.";
                    }
                }
                dispatch_semaphore_t fullClosed = dispatch_semaphore_create(0);
                __block BOOL fullCloseOK = NO;
                [fullBridge closeDonorSession:fullSessionToken reply:^(BOOL closedOK, NSString *errorMessage) {
                    fullCloseOK = closedOK;
                    if (errorMessage.length) fullCapacity1024[@"error"] = errorMessage;
                    dispatch_semaphore_signal(fullClosed);
                }];
                fullCloseOK = ZNWaitForReply(fullClosed, 15.0) && fullCloseOK;
                fullCapacity1024[@"sessionClosed"] = @(fullCloseOK);
                if ([fullCapacity1024[@"status"] isEqualToString:@"PASS"] && !fullCloseOK) {
                    fullCapacity1024[@"status"] = @"FAIL";
                    fullCapacity1024[@"passed"] = @NO;
                }
            } else {
                fullCapacity1024[@"status"] = @"BLOCKED_SESSION";
                fullCapacity1024[@"error"] = @"Could not open the production Guest Bridge session for the 1024 MiB test.";
            }
            [fullConnection invalidate];
        }

        // Simulate Guest disappearance while a Host mapping is live. Invalidate
        // the Guest XPC connection without finish(); the Host invalidation handler
        // must unmap, close, and unlink the backing file.
        NSMutableDictionary *disconnectCleanup = [@{
            @"preparePassed": @NO, @"connectionInvalidated": @NO,
            @"backingFileRemoved": @NO, @"passed": @NO
        } mutableCopy];
        if (endpoint && appGroupID.length) {
            NSXPCConnection *disconnectConnection = makeConnection();
            NSString *disconnectToken = NSUUID.UUID.UUIDString.lowercaseString;
            size_t disconnectSize = 16u * 1024u * 1024u;
            NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
            NSURL *proofDirectory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics/SharedMemoryProof" isDirectory:YES];
            NSString *filename = [NSString stringWithFormat:@"shared-mem-%@.bin", disconnectToken];
            NSString *path = [proofDirectory URLByAppendingPathComponent:filename].path;
            dispatch_semaphore_t prepared = dispatch_semaphore_create(0);
            __block BOOL hostPrepared = NO;
            __block uint64_t disconnectHostPID = 0, disconnectRegionSize = 0;
            __block NSString *prepareError = nil;
            id<ZNRAMDonorTestHost> disconnectProxy = [disconnectConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                prepareError = error.localizedDescription ?: @"Disconnect test XPC prepare failed.";
                dispatch_semaphore_signal(prepared);
            }];
            [disconnectProxy prepareSharedMemoryStage:disconnectToken sizeMB:16
                                                reply:^(BOOL ok, uint64_t pid, uint64_t address, uint64_t bytes, NSString *message) {
                (void)address;
                hostPrepared = ok; disconnectHostPID = pid; disconnectRegionSize = bytes; prepareError = message;
                dispatch_semaphore_signal(prepared);
            }];
            BOOL prepareReply = ZNWaitForReply(prepared, 15.0);
            BOOL validPrepare = prepareReply && hostPrepared && disconnectRegionSize == disconnectSize;
            disconnectCleanup[@"preparePassed"] = @(validPrepare);
            if (!hostPid && disconnectHostPID) hostPid = disconnectHostPID;
            [disconnectConnection invalidate];
            disconnectCleanup[@"connectionInvalidated"] = @YES;
            BOOL fileRemoved = NO;
            if (validPrepare) {
                for (NSUInteger attempt = 0; attempt < 50; attempt++) {
                    if (![NSFileManager.defaultManager fileExistsAtPath:path]) { fileRemoved = YES; break; }
                    usleep(100 * 1000);
                }
            }
            disconnectCleanup[@"backingFileRemoved"] = @(fileRemoved);
            disconnectCleanup[@"passed"] = @(validPrepare && fileRemoved);
            if (!validPrepare) disconnectCleanup[@"error"] = prepareError ?: @"Host did not create the disconnect-test mapping.";
            else if (!fileRemoved) disconnectCleanup[@"error"] = @"Backing file remained after Guest XPC invalidation.";
        }

        // Exercise the versioned production bridge through the same per-scene XPC
        // endpoint. The guest maps the Host-created App Group file before it is
        // marked usable, then unmaps before the Host releases it.
        NSMutableDictionary *bridgeSession = [@{
            @"openPassed":@NO, @"duplicateSessionRejected":@NO,
            @"wrongPeerRequestRejected":@NO, @"bridgeIntruderDisconnectObserved":@NO,
            @"primarySessionSurvivedPeerDisconnect":@NO, @"regionCreated":@NO,
            @"guestMapPassed":@NO, @"mapAcknowledged":@NO, @"guestUnmapPassed":@NO,
            @"regionReleased":@NO, @"sessionClosed":@NO, @"passed":@NO,
            @"sessionOpenError":@"", @"regionRequestError":@"", @"guestMapError":@""
        } mutableCopy];
        if (endpoint && appGroupID.length && guestBundleID.length) {
            NSXPCConnection *bridgeConnection = makeConnection();
            id<ZNDonorGuestBridgeV1> bridgeProxy = [bridgeConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                NSLog(@"[ZNDonorBridge] XPC error: %@", error);
            }];
            dispatch_semaphore_t opened = dispatch_semaphore_create(0);
            __block NSString *sessionToken = nil; __block BOOL openOK = NO;
            [bridgeProxy openDonorSessionForGuestBundleID:guestBundleID
                                          protocolVersion:ZNDonorGuestBridgeProtocolVersion
                                       requestedFeatures:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]
                                                   reply:^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maxBytes, NSArray<NSString *> *features, NSString *errorMessage) {
                (void)maxBytes; (void)features;
                bridgeSession[@"sessionOpenError"] = errorMessage ?: @"";
                openOK = accepted && version == ZNDonorGuestBridgeProtocolVersion;
                sessionToken = token; dispatch_semaphore_signal(opened);
            }];
            BOOL openReply = ZNWaitForReply(opened, 15.0);
            bridgeSession[@"openPassed"] = @(openReply && openOK && sessionToken.length);
            if (openReply && openOK && sessionToken.length) {
                dispatch_semaphore_t duplicateOpen = dispatch_semaphore_create(0);
                __block BOOL duplicateAccepted = NO;
                [bridgeProxy openDonorSessionForGuestBundleID:guestBundleID
                                              protocolVersion:ZNDonorGuestBridgeProtocolVersion
                                           requestedFeatures:@[@"shared-region-v1"]
                                                       reply:^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maxBytes, NSArray<NSString *> *features, NSString *errorMessage) {
                    (void)token; (void)version; (void)maxBytes; (void)features; (void)errorMessage;
                    duplicateAccepted = accepted; dispatch_semaphore_signal(duplicateOpen);
                }];
                BOOL duplicateReply = ZNWaitForReply(duplicateOpen, 10.0);
                bridgeSession[@"duplicateSessionRejected"] = @(duplicateReply && !duplicateAccepted);
                NSXPCConnection *bridgeIntruder = makeConnection();
                dispatch_semaphore_t intruderRequest = dispatch_semaphore_create(0);
                __block BOOL intruderAccepted = NO, intruderXPCError = NO;
                id<ZNDonorGuestBridgeV1> intruderBridge = [bridgeIntruder remoteObjectProxyWithErrorHandler:^(NSError *error) {
                    (void)error; intruderXPCError = YES; dispatch_semaphore_signal(intruderRequest);
                }];
                [intruderBridge requestDonorRegionForSession:sessionToken minimumBytes:16ull * 1024ull * 1024ull
                                             preferredBytes:16ull * 1024ull * 1024ull alignment:4096
                                                    purpose:@"cross-peer-negative-test"
                                                      reply:^(BOOL accepted, NSString *rid, NSString *path, uint64_t bytes, NSString *errorMessage) {
                    (void)rid; (void)path; (void)bytes; (void)errorMessage;
                    intruderAccepted = accepted; dispatch_semaphore_signal(intruderRequest);
                }];
                BOOL intruderRequestReply = ZNWaitForReply(intruderRequest, 10.0);
                BOOL wrongPeerRejected = intruderRequestReply && !intruderXPCError && !intruderAccepted;
                bridgeSession[@"wrongPeerRequestRejected"] = @(wrongPeerRejected);
                dispatch_semaphore_t intruderInvalidated = dispatch_semaphore_create(0);
                bridgeIntruder.invalidationHandler = ^{ dispatch_semaphore_signal(intruderInvalidated); };
                [bridgeIntruder invalidate];
                BOOL disconnectObserved = ZNWaitForReply(intruderInvalidated, 5.0);
                bridgeSession[@"bridgeIntruderDisconnectObserved"] = @(disconnectObserved);
            }
            __block NSString *regionID = nil, *relativePath = nil;
            __block uint64_t regionBytes = 0;
            __block BOOL regionOK = NO, mapOK = NO, ackOK = NO, unmapOK = NO, releaseOK = NO, closeOK = NO;
            __block NSString *regionRequestError = nil;
            void *regionMapping = MAP_FAILED; int regionFD = -1;
            if (openReply && openOK && sessionToken.length) {
                dispatch_semaphore_t requested = dispatch_semaphore_create(0);
                [bridgeProxy requestDonorRegionForSession:sessionToken minimumBytes:16ull * 1024ull * 1024ull
                                           preferredBytes:16ull * 1024ull * 1024ull alignment:4096
                                                  purpose:@"allocator-smoke-test"
                                                    reply:^(BOOL accepted, NSString *rid, NSString *path, uint64_t bytes, NSString *errorMessage) {
                    regionRequestError = errorMessage; regionOK = accepted; regionID = rid; relativePath = path; regionBytes = bytes;
                    dispatch_semaphore_signal(requested);
                }];
                BOOL requestReply = ZNWaitForReply(requested, 15.0);
                regionOK = requestReply && regionOK && regionID.length &&
                           regionBytes == 16ull * 1024ull * 1024ull &&
                           [relativePath hasPrefix:@"Library/StrataDonor/Regions/"] &&
                           ![relativePath containsString:@".."] && ![relativePath hasPrefix:@"/"];
                bridgeSession[@"regionCreated"] = @(regionOK);
                bridgeSession[@"regionRequestError"] = regionRequestError ?: (requestReply ? @"Provider/Host rejected region without an error message." : @"Timed out waiting for region reply.");
                bridgeSession[@"primarySessionSurvivedPeerDisconnect"] =
                    @([bridgeSession[@"bridgeIntruderDisconnectObserved"] boolValue] && regionOK);
                if (regionOK) {
                    NSURL *groupRoot = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
                    NSString *fullPath = [groupRoot URLByAppendingPathComponent:relativePath].path;
                    regionFD = open(fullPath.fileSystemRepresentation, O_RDWR | O_NOFOLLOW);
                    struct stat st = {0};
                    int regionOpenErrno = regionFD < 0 ? errno : 0;
                    int regionStatResult = regionFD >= 0 ? fstat(regionFD, &st) : -1;
                    int regionStatErrno = regionStatResult != 0 ? errno : 0;
                    BOOL fileOK = regionFD >= 0 && regionStatResult == 0 && S_ISREG(st.st_mode) && (uint64_t)st.st_size == regionBytes;
                    if (fileOK) {
                        regionMapping = mmap(NULL, (size_t)regionBytes, PROT_READ | PROT_WRITE, MAP_SHARED, regionFD, 0);
                        mapOK = regionMapping != MAP_FAILED;
                    }
                    if (!fileOK) bridgeSession[@"guestMapError"] = [NSString stringWithFormat:@"open errno=%d; fstat errno=%d; fileSize=%llu; expected=%llu", regionOpenErrno, regionStatErrno, (unsigned long long)st.st_size, (unsigned long long)regionBytes];
                    else if (!mapOK) bridgeSession[@"guestMapError"] = [NSString stringWithFormat:@"mmap errno=%d", errno];
                    bridgeSession[@"guestMapPassed"] = @(mapOK);
                    if (mapOK) {
                        memset(regionMapping, 0x5A, (size_t)regionBytes);
                        BOOL syncOK = msync(regionMapping, (size_t)regionBytes, MS_SYNC) == 0;
                        dispatch_semaphore_t acknowledged = dispatch_semaphore_create(0);
                        [bridgeProxy confirmDonorRegionMappedForSession:sessionToken regionID:regionID
                                                       guestMappedBytes:regionBytes
                                                                  reply:^(BOOL accepted, NSString *errorMessage) {
                            (void)errorMessage; ackOK = accepted; dispatch_semaphore_signal(acknowledged);
                        }];
                        BOOL ackReply = ZNWaitForReply(acknowledged, 15.0);
                        ackOK = ackReply && ackOK && syncOK;
                    }
                    bridgeSession[@"mapAcknowledged"] = @(ackOK);
                    if (regionMapping != MAP_FAILED) unmapOK = munmap(regionMapping, (size_t)regionBytes) == 0;
                    if (regionFD >= 0) { close(regionFD); regionFD = -1; }
                    bridgeSession[@"guestUnmapPassed"] = @(unmapOK);
                    if (unmapOK) {
                        dispatch_semaphore_t released = dispatch_semaphore_create(0);
                        [bridgeProxy releaseDonorRegionForSession:sessionToken regionID:regionID
                                             guestUnmapConfirmed:YES
                                                           reply:^(BOOL releasedOK, NSString *errorMessage) {
                            (void)errorMessage; releaseOK = releasedOK; dispatch_semaphore_signal(released);
                        }];
                        releaseOK = ZNWaitForReply(released, 15.0) && releaseOK;
                    }
                }
                bridgeSession[@"regionReleased"] = @(releaseOK);
                dispatch_semaphore_t closed = dispatch_semaphore_create(0);
                [bridgeProxy closeDonorSession:sessionToken reply:^(BOOL closedOK, NSString *errorMessage) {
                    (void)errorMessage; closeOK = closedOK; dispatch_semaphore_signal(closed);
                }];
                closeOK = ZNWaitForReply(closed, 15.0) && closeOK;
                bridgeSession[@"sessionClosed"] = @(closeOK);
            }
            if (regionFD >= 0) close(regionFD);
            if (regionMapping != MAP_FAILED) munmap(regionMapping, (size_t)regionBytes);
            bridgeSession[@"passed"] = @([bridgeSession[@"openPassed"] boolValue] &&
                [bridgeSession[@"duplicateSessionRejected"] boolValue] &&
                [bridgeSession[@"wrongPeerRequestRejected"] boolValue] &&
                [bridgeSession[@"bridgeIntruderDisconnectObserved"] boolValue] &&
                [bridgeSession[@"primarySessionSurvivedPeerDisconnect"] boolValue] &&
                [bridgeSession[@"regionCreated"] boolValue] && [bridgeSession[@"guestMapPassed"] boolValue] &&
                [bridgeSession[@"mapAcknowledged"] boolValue] && [bridgeSession[@"guestUnmapPassed"] boolValue] &&
                [bridgeSession[@"regionReleased"] boolValue] && [bridgeSession[@"sessionClosed"] boolValue]);
            [bridgeConnection invalidate];
        }

        NSArray<NSDictionary *> *virtualMappingStages = ZNRunVirtualMappingCapacityStages(appGroupID);
        BOOL virtualMappingTestsPassed = virtualMappingStages.count == 6;
        for (NSDictionary *stage in virtualMappingStages) {
            if (![stage[@"passed"] boolValue]) virtualMappingTestsPassed = NO;
        }

        BOOL lifecycleChecksPassed = repeatedCyclesPassed && [managerCapacity[@"passed"] boolValue] &&
            [disconnectCleanup[@"passed"] boolValue] && [bridgeSession[@"passed"] boolValue] &&
            [connectionIsolation[@"passed"] boolValue];
        uint64_t guestPid = (uint64_t)getpid();
        BOOL coLocated = hostPid != 0 && hostPid == guestPid;
        BOOL sameProcessProof = coLocated && stagesPassed;
        BOOL crossProcessVerified = hostPid != 0 && hostPid != guestPid && stagesPassed;

        double minLatency = 0, maxLatency = 0, averageLatency = 0;
        if (latencies.count) {
            double total = 0; minLatency = DBL_MAX;
            for (NSNumber *value in latencies) {
                double ms = value.doubleValue; minLatency = MIN(minLatency, ms);
                maxLatency = MAX(maxLatency, ms); total += ms;
            }
            averageLatency = total / (double)latencies.count;
        }
        NSDictionary *xpc = @{
            @"initialConnectionAvailable":@(initialConnected), @"requestsAttempted":@100,
            @"requestsPassed":@(latencies.count), @"timeouts":@(timeouts),
            @"responseOrDisconnectErrors":@(disconnects),
            @"unexpectedInterruptions":@(unexpectedInterruptions),
            @"reconnectPassed":@(reconnectPassed),
            @"latencyMilliseconds":@{@"min":@(latencies.count ? minLatency : 0),
                                     @"average":@(averageLatency), @"max":@(maxLatency)}
        };
        BOOL runtimePassed = initialConnected && allRequestsPassed && timeouts == 0 &&
            disconnects == 0 && unexpectedInterruptions == 0 && reconnectPassed &&
            stagesPassed && lifecycleChecksPassed && (sameProcessProof || crossProcessVerified);
        NSDictionary *report = @{
            @"schemaVersion":@5,
            @"testName":@"ZN Shared Memory Read Write Proof",
            @"startedAt":@(startedAt.timeIntervalSince1970),
            @"finishedAt":@(NSDate.date.timeIntervalSince1970),
            @"executionMode":coLocated ? @"inProcess" : @"separateProcess",
            @"hostPid":@(hostPid), @"guestPid":@(guestPid), @"helperPid":[NSNull null],
            @"coLocated":@(coLocated), @"sameProcessProof":@(sameProcessProof),
            @"crossProcessVerified":@(crossProcessVerified),
            @"xpc":xpc, @"stages":stages,
            @"virtualMappingCapacityTest":@{@"description":@"Sparse virtual mapping probe only; not extra physical RAM and not production Donor capacity.", @"requestedStagesMB":@[@128, @256, @384, @512, @768, @1024], @"allStagesPassed":@(virtualMappingTestsPassed), @"stages":virtualMappingStages},
            @"fullCapacity1024MiB":fullCapacity1024,
            @"lifecycle":@{@"repeatedCyclesAttempted":@5, @"repeatedCyclesPassed":@(repeatedCyclesPassed), @"managerCapacity":managerCapacity,
                           @"repeatedCycles":repeatedCycles, @"disconnectCleanup":disconnectCleanup,
                           @"connectionIsolation":connectionIsolation, @"bridgeSession":bridgeSession,
                           @"lifecycleChecksPassed":@(lifecycleChecksPassed)},
            @"allStagesPassed":@(stagesPassed), @"runtimeChecksPassed":@(runtimePassed),
            @"virtualMappingTestsPassed":@(virtualMappingTestsPassed),
            @"processSurvivedThroughReport":@YES,
            @"jetsamStatus":@"NOT_VERIFIABLE_IN_PROCESS",
            @"jetsamNote":@"Inspect device/system diagnostics for final jetsam confirmation."
        };

        NSURL *root = appGroupID.length ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID] : nil;
        if (root) {
            NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
            [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
            NSURL *url = [directory URLByAppendingPathComponent:@"ram-donor-test.json"];
            NSError *jsonError = nil;
            NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:&jsonError];
            if (json) [json writeToURL:url options:NSDataWritingAtomic error:nil];
            NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:appGroupID];
            [shared setBool:NO forKey:@"ZN_RAM_DONOR_TEST_ARMED"];
            [shared synchronize];
        }
    }
}
