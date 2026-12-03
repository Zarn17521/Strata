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
                                                     NSUInteger megabytes, uint64_t *hostPidOut) {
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
        if (!verifyReply) stage[@"error"] = verifyError ?: @"Host verification timed out.";
    } else {
        stage[@"error"] = @"Guest could not safely open, validate, or MAP_SHARED the Host backing file.";
    }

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

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID) {
    @autoreleasepool {
        NSDate *startedAt = NSDate.date;
        __block NSUInteger timeouts = 0, disconnects = 0, unexpectedInterruptions = 0;
        NSMutableArray<NSNumber *> *latencies = [NSMutableArray arrayWithCapacity:100];
        BOOL initialConnected = endpoint != nil, allRequestsPassed = NO, reconnectPassed = NO;
        NSXPCConnection *(^makeConnection)(void) = ^NSXPCConnection *{
            NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
            connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNRAMDonorTestHost)];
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
        uint64_t hostPid = 0;
        if (endpoint) {
            NSXPCConnection *stageConnection = makeConnection();
            for (NSNumber *size in @[@16, @32, @64]) {
                uint64_t stageHostPid = 0;
                NSDictionary *stage = ZNRunSharedMemoryStage(stageConnection, appGroupID,
                                                              size.unsignedIntegerValue, &stageHostPid);
                if (!hostPid && stageHostPid) hostPid = stageHostPid;
                [stages addObject:stage];
            }
            [stageConnection invalidate];
        }
        BOOL stagesPassed = stages.count == 3;
        for (NSDictionary *stage in stages) {
            NSArray *required = @[@"hostMmapPassed", @"guestMmapPassed", @"hostToGuestReadPassed",
                                  @"guestToHostReadPassed", @"sharedMemoryWritePassed",
                                  @"hostMunmapPassed", @"guestMunmapPassed", @"releasePassed"];
            for (NSString *key in required) if (![stage[key] boolValue]) stagesPassed = NO;
            if ([stage[@"byteMismatches"] unsignedLongLongValue] != 0 ||
                [stage[@"hostByteMismatches"] unsignedLongLongValue] != 0) stagesPassed = NO;
        }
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
            stagesPassed && (sameProcessProof || crossProcessVerified);
        NSDictionary *report = @{
            @"schemaVersion":@2,
            @"testName":@"ZN Shared Memory Read Write Proof",
            @"startedAt":@(startedAt.timeIntervalSince1970),
            @"finishedAt":@(NSDate.date.timeIntervalSince1970),
            @"executionMode":coLocated ? @"inProcess" : @"separateProcess",
            @"hostPid":@(hostPid), @"guestPid":@(guestPid), @"helperPid":[NSNull null],
            @"coLocated":@(coLocated), @"sameProcessProof":@(sameProcessProof),
            @"crossProcessVerified":@(crossProcessVerified),
            @"xpc":xpc, @"stages":stages,
            @"allStagesPassed":@(stagesPassed), @"runtimeChecksPassed":@(runtimePassed),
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
