#import "StrataProcessMemory.h"
#import <os/proc.h>
#import <mach/mach.h>
#import <Security/Security.h>
#import <unistd.h>
#import <sys/sysctl.h>
#import <TargetConditionals.h>

#if !TARGET_OS_OSX
extern void *SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(void *task, CFStringRef key, CFErrorRef *error);
#endif

// Capture the real process identity before the guest runtime replaces bundle/home metadata.
// Samples contain no pairing data, account identifiers, paths, or game contents.
void StrataStartProcessMemoryDiagnostics(NSString *group, NSString *guestName, NSString *executionMode, NSNumber *hostPID, NSNumber *helperPID) {
    NSURL *root = group.length ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group] : nil;
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil]) return;
    void *task = SecTaskCreateFromSelf(NULL);
    CFTypeRef value = task ? SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.kernel.increased-memory-limit"), NULL) : NULL;
    BOOL increased = value && CFEqual(value, kCFBooleanTrue);
    if (value) CFRelease(value);
    if (task) CFRelease(task);
    const pid_t pid = getpid();
    NSString *name = guestName.lastPathComponent ?: @"Guest";
    NSURL *latest = [directory URLByAppendingPathComponent:@"guest-memory.json"];
    NSURL *byPID = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"%d-memory.json", pid]];
    NSTimeInterval startedAt = NSDate.date.timeIntervalSince1970;
    const NSTimeInterval startedUptime = NSProcessInfo.processInfo.systemUptime;
    const NSUInteger recentSampleLimit = 12;
    NSMutableArray<NSDictionary *> *recentSamples = [NSMutableArray arrayWithCapacity:recentSampleLimit];
    __block uint64_t peakFootprint = 0;
    __block uint64_t minimumAvailable = UINT64_MAX;
    __block dispatch_source_t diagnosticsTimer = nil;
#if TARGET_OS_OSX
    __block uint64_t intervalSeconds = 10;
#else
    NSTimeInterval startupDeadline = NSProcessInfo.processInfo.systemUptime + 15;
    __block uint64_t intervalSeconds = 1;
#endif
    void (^sample)(void) = ^{
        @autoreleasepool {
            task_vm_info_data_t vm = {0};
            mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
            BOOL hasFootprint = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS;
#if TARGET_OS_OSX
            uint64_t available = 0; // iOS headroom API is unavailable on native macOS.
#else
            uint64_t available = os_proc_available_memory();
#endif
            struct kinfo_proc process = {0}; size_t processSize = sizeof(process); int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
            BOOL attached = sysctl(mib, 4, &process, &processSize, NULL, 0) == 0 && (process.kp_proc.p_flag & P_TRACED);
            NSNumber *validHostPID = ([hostPID isKindOfClass:NSNumber.class] && hostPID.intValue > 0) ? hostPID : nil;
            NSNumber *validHelperPID = ([helperPID isKindOfClass:NSNumber.class] && helperPID.intValue > 0) ? helperPID : nil;
            // Co-location is Host-vs-Guest identity; Helper==Guest alone does not mean
            // the Guest shares the Host process (guestExtension runs in its own PID).
            BOOL guestSharesHostProcess = validHostPID && validHostPID.intValue == pid;
            NSMutableDictionary *record = [@{@"schema":@1, @"pid":@(pid), @"guest":name, @"executionMode":executionMode ?: @"unknown",
                @"hostPid": validHostPID ?: NSNull.null,
                @"helperPid": validHelperPID ?: NSNull.null,
                @"guestPid": @(pid),
                @"coLocated": @(guestSharesHostProcess),
                @"guestFootprintSeparatelyAvailable": @(!guestSharesHostProcess && hasFootprint),
                @"startedAt":@(startedAt), @"sampledAt":@(NSDate.date.timeIntervalSince1970),
                @"increasedMemoryEntitlement":@(increased), @"debuggerAttached":@(attached), @"availableBytes":@(available),
                @"availableReported":@(available > 0), @"footprintReported":@(!guestSharesHostProcess && hasFootprint),
                @"processFootprintReported":@(hasFootprint)} mutableCopy];
            if (hasFootprint) {
                peakFootprint = MAX(peakFootprint, vm.phys_footprint);
                record[@"footprintBytes"] = guestSharesHostProcess ? NSNull.null : @(vm.phys_footprint);
                record[@"processFootprintBytes"] = @(vm.phys_footprint);
                record[@"peakFootprintBytes"] = guestSharesHostProcess ? NSNull.null : @(peakFootprint);
                record[@"peakProcessFootprintBytes"] = @(peakFootprint);
            } else {
                record[@"footprintBytes"] = NSNull.null;
                record[@"processFootprintBytes"] = NSNull.null;
                record[@"peakFootprintBytes"] = NSNull.null;
                record[@"peakProcessFootprintBytes"] = NSNull.null;
            }
#if !TARGET_OS_OSX
            if (available > 0) {
                minimumAvailable = MIN(minimumAvailable, available);
                record[@"minimumAvailableBytes"] = @(minimumAvailable);
            }
            NSInteger pressure = available == 0 ? -1 :
                (available < 256ULL * 1024 * 1024 ? 2 : (available < 768ULL * 1024 * 1024 ? 1 : 0));
            BOOL starting = NSProcessInfo.processInfo.systemUptime < startupDeadline;
            uint64_t nextInterval = starting ? 1 : (pressure == 2 ? 2 : (pressure == 1 ? 5 : 10));
            // This is an estimated tier derived from available-memory thresholds,
            // not an OS-native dispatch memory-pressure notification.
            record[@"memoryPressureLevel"] = @(pressure);
            record[@"memoryPressureKind"] = @"estimated";
            record[@"memoryPressureSource"] = @"os_proc_available_memory_threshold";
            record[@"memoryPressureNote"] = @"Estimated from availableBytes: <256 MiB = critical (2), <768 MiB = warning (1), >=768 MiB = normal (0). Not an OS-native memory-pressure notification.";
            record[@"memoryPressureThresholds"] = @{
                @"criticalBelowBytes": @(256ULL * 1024 * 1024),
                @"warningBelowBytes": @(768ULL * 1024 * 1024)
            };
            record[@"sampleIntervalSeconds"] = @(nextInterval);
            if (diagnosticsTimer && intervalSeconds != nextInterval) {
                intervalSeconds = nextInterval;
                dispatch_source_set_timer(diagnosticsTimer, dispatch_time(DISPATCH_TIME_NOW, nextInterval * NSEC_PER_SEC), nextInterval * NSEC_PER_SEC, NSEC_PER_SEC / 2);
            }
#endif
            NSNumber *elapsed = @(NSProcessInfo.processInfo.systemUptime - startedUptime);
            record[@"sessionSeconds"] = elapsed;
            NSMutableDictionary *point = [@{@"sessionSeconds": elapsed} mutableCopy];
            point[@"footprintBytes"] = guestSharesHostProcess || !hasFootprint ? NSNull.null : @(vm.phys_footprint);
            if (hasFootprint) point[@"processFootprintBytes"] = @(vm.phys_footprint);
            if (available > 0) point[@"availableBytes"] = @(available);
            if (recentSamples.count == recentSampleLimit) [recentSamples removeObjectAtIndex:0];
            [recentSamples addObject:point];
            record[@"recentSamples"] = recentSamples;
            record[@"thermalState"] = @(NSProcessInfo.processInfo.thermalState);
            NSData *json = [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingPrettyPrinted error:nil];
            [json writeToURL:byPID options:NSDataWritingAtomic error:nil];
            [json writeToURL:latest options:NSDataWritingAtomic error:nil];
        }
    };
    sample();
    static dispatch_source_t timer;
    if (timer) dispatch_source_cancel(timer);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    uint64_t interval = intervalSeconds * NSEC_PER_SEC;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, interval), interval, interval / 5);
    diagnosticsTimer = timer;
    dispatch_source_set_event_handler(timer, sample);
    // An older timer's asynchronous cancel handler must not clear the new timer reference.
    dispatch_resume(timer);
}

// Process CPU sampling for the optional HUD. Statistics are read from the current
// process only; this helper never inspects a guest PID.
static double StrataCurrentProcessCPUPercent(void) {
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t threadCount = 0;
    if (task_threads(mach_task_self(), &threads, &threadCount) != KERN_SUCCESS || !threads) return -1.0;
    double total = 0.0;
    for (mach_msg_type_number_t i = 0; i < threadCount; i++) {
        thread_basic_info_data_t info = {0};
        mach_msg_type_number_t infoCount = THREAD_BASIC_INFO_COUNT;
        if (thread_info(threads[i], THREAD_BASIC_INFO, (thread_info_t)&info, &infoCount) == KERN_SUCCESS &&
            !(info.flags & TH_FLAGS_IDLE)) {
            total += ((double)info.cpu_usage / (double)TH_USAGE_SCALE) * 100.0;
        }
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, threadCount * sizeof(thread_t));
    return total;
}

// Live memory overlay: every Strata process (Strata, apps in their own process, helper/donor processes)
// writes its footprint and limit once a second while the overlay is enabled.
void StrataStartMemoryOverlaySampler(NSString *group, NSString *role, NSString *name) {
    static dispatch_source_t timer;
    static NSString *currentRole, *currentName;
    static NSUserDefaults *settings;
    static NSURL *file;
    @synchronized ([NSProcessInfo class]) { currentRole = [role copy]; currentName = [name copy]; }
    if (timer || !group) return;
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics/Live" isDirectory:YES];
    file = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"proc-%d.json", getpid()]];
    settings = [[NSUserDefaults alloc] initWithSuiteName:group];
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    // Poll slowly while disabled; sample every second only while the HUD is visible.
    const uint64_t idleInterval = 5 * NSEC_PER_SEC;
    const uint64_t activeInterval = NSEC_PER_SEC;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, idleInterval), idleInterval, NSEC_PER_SEC / 2);
    __block BOOL sampleFileMayExist = YES;
    __block BOOL directoryReady = NO;
    __block BOOL overlayWasEnabled = NO;
    dispatch_source_set_event_handler(timer, ^{
        @autoreleasepool {
        if (![settings boolForKey:@"StrataMemoryOverlay"]) {
            // Remove a stale sample once and reduce wake-ups until the HUD is enabled again.
            if (sampleFileMayExist) {
                [NSFileManager.defaultManager removeItemAtURL:file error:nil];
                sampleFileMayExist = NO;
            }
            directoryReady = NO;
            if (overlayWasEnabled) {
                overlayWasEnabled = NO;
                dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, idleInterval), idleInterval, NSEC_PER_SEC / 2);
            }
            return;
        }
        if (!overlayWasEnabled) {
            overlayWasEnabled = YES;
            dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, activeInterval), activeInterval, NSEC_PER_SEC / 5);
        }
        task_vm_info_data_t vm = {0};
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) != KERN_SUCCESS) return;
        NSString *r, *n;
        @synchronized ([NSProcessInfo class]) { r = currentRole ?: @"process"; n = currentName ?: @""; }
        double cpuPercent = ([r isEqualToString:@"Strata"] || [r isEqualToString:@"Strata + app"])
            ? StrataCurrentProcessCPUPercent() : -1.0;
        NSDictionary *sample = @{@"pid": @(getpid()), @"role": r, @"name": n, @"footprint": @(vm.phys_footprint),
                                 @"available": @(os_proc_available_memory()), @"cpuPercent": cpuPercent >= 0 ? @(cpuPercent) : NSNull.null,
                                 @"time": @(NSDate.date.timeIntervalSince1970)};
        if (!directoryReady)
            directoryReady = [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
        if (directoryReady) {
            NSData *data=[NSJSONSerialization dataWithJSONObject:sample options:0 error:nil];
            if ([data writeToURL:file atomically:YES]) sampleFileMayExist = YES;
            else directoryReady = NO;
        }
        }
    });
    dispatch_resume(timer);
}
