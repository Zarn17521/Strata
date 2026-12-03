#import "StrataRAMDonorTest.h"
#import <mach/mach.h>
#import <os/proc.h>
#import <sys/mman.h>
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

static NSDictionary *ZNRunAllocationStage(NSUInteger megabytes) {
    const size_t size = (size_t)megabytes * 1024 * 1024;
    NSDictionary *before = ZNMemorySample();
    uint64_t availableBefore = [before[@"availableBytes"] unsignedLongLongValue];
    NSMutableDictionary *stage = [@{
        @"requestedMB": @(megabytes),
        @"before": before,
        @"allocationSucceeded": @NO,
        @"releaseSucceeded": @NO,
        @"status": @"not_started"
    } mutableCopy];

    // Keep at least 512 MiB of reported headroom before attempting each bounded stage.
    if (availableBefore < 512ULL * 1024 * 1024) {
        stage[@"status"] = @"skipped_low_headroom";
        stage[@"skipReason"] = @"Available memory below 512 MiB safety threshold.";
        stage[@"afterRelease"] = ZNMemorySample();
        return stage;
    }

    void *region = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (region == MAP_FAILED) {
        stage[@"status"] = @"allocation_failed";
        stage[@"allocationError"] = @"mmap returned MAP_FAILED";
        stage[@"afterRelease"] = ZNMemorySample();
        return stage;
    }

    // Touch one byte per page so the test measures committed physical pages, not lazy virtual space.
    const size_t pageSize = (size_t)getpagesize();
    for (size_t offset = 0; offset < size; offset += pageSize) {
        ((volatile uint8_t *)region)[offset] = (uint8_t)(offset / pageSize);
    }
    stage[@"allocationSucceeded"] = @YES;
    stage[@"afterAllocation"] = ZNMemorySample();

    BOOL released = munmap(region, size) == 0;
    stage[@"releaseSucceeded"] = @(released);
    usleep(250000);
    stage[@"afterRelease"] = ZNMemorySample();
    stage[@"status"] = released ? @"pass" : @"release_failed";
    if (!released) stage[@"releaseError"] = @"munmap returned an error";
    return stage;
}

void ZNRunRAMDonorRuntimeTest(NSXPCListenerEndpoint *endpoint, NSString *appGroupID) {
    @autoreleasepool {
        NSDate *startedAt = NSDate.date;
        __block NSUInteger timeouts = 0;
        __block NSUInteger disconnects = 0;
        __block NSUInteger unexpectedInterruptions = 0;
        NSMutableArray<NSNumber *> *latencies = [NSMutableArray arrayWithCapacity:100];
        BOOL initialConnected = endpoint != nil;
        BOOL allRequestsPassed = NO;
        BOOL reconnectPassed = NO;

        NSXPCConnection *(^makeConnection)(void) = ^NSXPCConnection *{
            NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
            connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNRAMDonorTestHost)];
            connection.interruptionHandler = ^{
                @synchronized (latencies) { unexpectedInterruptions++; }
            };
            [connection resume];
            return connection;
        };

        if (endpoint) {
            NSXPCConnection *connection = makeConnection();
            NSUInteger passed = 0;
            for (uint64_t sequence = 1; sequence <= 100; sequence++) {
                double latency = 0;
                if (ZNPing(connection, sequence, 2.0, &latency, &timeouts, &disconnects)) {
                    passed++;
                    [latencies addObject:@(latency)];
                }
            }
            allRequestsPassed = passed == 100;
            [connection invalidate];

            // Verify a fresh connection can be established after an intentional close.
            NSXPCConnection *reconnected = makeConnection();
            double reconnectLatency = 0;
            reconnectPassed = ZNPing(reconnected, 101, 2.0, &reconnectLatency, &timeouts, &disconnects);
            [reconnected invalidate];
        }

        double minLatency = 0, maxLatency = 0, averageLatency = 0;
        if (latencies.count) {
            double total = 0;
            minLatency = DBL_MAX;
            for (NSNumber *value in latencies) {
                double ms = value.doubleValue;
                minLatency = MIN(minLatency, ms);
                maxLatency = MAX(maxLatency, ms);
                total += ms;
            }
            averageLatency = total / (double)latencies.count;
        }

        NSMutableArray *stages = [NSMutableArray arrayWithCapacity:3];
        for (NSNumber *size in @[@16, @32, @64]) {
            [stages addObject:ZNRunAllocationStage(size.unsignedIntegerValue)];
        }
        BOOL allocationsPassed = YES;
        for (NSDictionary *stage in stages) {
            if (![stage[@"status"] isEqual:@"pass"]) allocationsPassed = NO;
        }

        NSDictionary *xpc = @{
            @"initialConnectionAvailable": @(initialConnected),
            @"requestsAttempted": @100,
            @"requestsPassed": @(latencies.count),
            @"timeouts": @(timeouts),
            @"responseOrDisconnectErrors": @(disconnects),
            @"unexpectedInterruptions": @(unexpectedInterruptions),
            @"reconnectPassed": @(reconnectPassed),
            @"latencyMilliseconds": @{
                @"min": @(latencies.count ? minLatency : 0),
                @"average": @(averageLatency),
                @"max": @(maxLatency)
            }
        };
        NSDictionary *report = @{
            @"schemaVersion": @1,
            @"testName": @"ZN RAM Donor XPC + bounded allocation runtime test",
            @"startedAt": @(startedAt.timeIntervalSince1970),
            @"finishedAt": @(NSDate.date.timeIntervalSince1970),
            @"processSurvivedThroughReport": @YES,
            @"xpc": xpc,
            @"allocationStages": stages,
            @"allocationStagesPassed": @(allocationsPassed),
            @"runtimeChecksPassed": @(initialConnected && allRequestsPassed && timeouts == 0 && disconnects == 0 && unexpectedInterruptions == 0 && reconnectPassed && allocationsPassed),
            @"jetsamStatus": @"NOT_VERIFIABLE_IN_PROCESS",
            @"jetsamNote": @"The helper survived through report creation. iOS does not expose a definitive in-process confirmation that no later jetsam event occurred; inspect device/system diagnostics for that final check."
        };

        NSURL *root = appGroupID.length ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID] : nil;
        if (root) {
            NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
            [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
            NSURL *url = [directory URLByAppendingPathComponent:@"ram-donor-test.json"];
            NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
            if (json) [json writeToURL:url options:NSDataWritingAtomic error:nil];
            NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:appGroupID];
            [shared setBool:NO forKey:@"ZN_RAM_DONOR_TEST_ARMED"];
            [shared synchronize];
        }
    }
}
