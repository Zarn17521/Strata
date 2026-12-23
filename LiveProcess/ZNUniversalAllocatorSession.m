#import "ZNUniversalAllocatorSession.h"
#import "ZNRuntimeAdapterABI.h"
#import "StrataRAMDonorTest.h"
#import <os/lock.h>
#import <UIKit/UIKit.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <errno.h>

static const uint64_t ZNMiB = 1024ull * 1024ull;
static ZNAllocator *gAllocator;
static ZNArena *gCurrentArena;
static NSXPCConnection *gBridgeConnection;
static NSString *gSessionToken;
static NSString *gGroupID;
static NSString *gGuestBundleID;
static NSDictionary *gProviderContext;
static NSMutableArray<NSDictionary *> *gMappedRegions;
static dispatch_source_t gTelemetryTimer;
static id gMemoryWarningObserver;
static dispatch_queue_t gRegionLifecycleQueue;
static BOOL gStopping;
static os_unfair_lock gSessionLock = OS_UNFAIR_LOCK_INIT;

static BOOL ZNWait(dispatch_semaphore_t semaphore, NSTimeInterval seconds) {
    return dispatch_semaphore_wait(semaphore,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC))) == 0;
}

static BOOL ZNValidateRelativeRegionPath(NSString *path, NSString *regionID) {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:regionID ?: @""];
    NSString *expected = [NSString stringWithFormat:@"Library/StrataDonor/Regions/%@.region", regionID ?: @""];
    return uuid != nil && [path isEqualToString:expected] &&
           ![path containsString:@".."] && ![path hasPrefix:@"/"];
}

static void ZNReleaseProviderRegion(NSXPCConnection *connection, NSString *token,
                                    NSString *regionID) {
    if (!connection || !token.length || !regionID.length) return;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL released = NO;
    id<ZNDonorGuestBridgeV1> bridge = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        NSLog(@"[ZN Universal Allocator] release XPC error: %@", error.localizedDescription);
        dispatch_semaphore_signal(done);
    }];
    [bridge releaseDonorRegionForSession:token regionID:regionID guestUnmapConfirmed:YES
                                   reply:^(BOOL ok, NSString *message) {
        released = ok;
        if (!ok) NSLog(@"[ZN Universal Allocator] Provider release rejected: %@", message);
        dispatch_semaphore_signal(done);
    }];
    if (!ZNWait(done, 12.0)) NSLog(@"[ZN Universal Allocator] Provider release timed out for %@", regionID);
    (void)released;
}

/* Lazy provider callback. It is invoked by zn_malloc outside the allocator lock. */
static int ZNUniversalAllocatorProvideRegion(void *opaque, size_t minimumBytes,
                                             size_t preferredBytes, ZNAllocator *allocator) {
    NSDictionary *context = (__bridge NSDictionary *)opaque;
    NSXPCConnection *connection = context[@"connection"];
    NSString *token = context[@"sessionToken"];
    NSString *groupID = context[@"groupID"];
    if (!connection || !token.length || !groupID.length || !allocator)
        return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;

    uint64_t minimum = MAX((uint64_t)minimumBytes, 4ull * ZNMiB);
    uint64_t preferred = MAX((uint64_t)preferredBytes, minimum);
    preferred = MIN(preferred, 64ull * ZNMiB);
    dispatch_semaphore_t requested = dispatch_semaphore_create(0);
    __block BOOL accepted = NO;
    __block NSString *regionID = nil;
    __block NSString *relativePath = nil;
    __block uint64_t regionBytes = 0;
    __block NSString *requestError = nil;
    id<ZNDonorGuestBridgeV1> bridge = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        requestError = error.localizedDescription ?: @"Guest Bridge request failed.";
        dispatch_semaphore_signal(requested);
    }];
    [bridge requestDonorRegionForSession:token minimumBytes:minimum preferredBytes:preferred
                                alignment:4096 purpose:@"universal-allocator-pool"
                                   reply:^(BOOL ok, NSString *rid, NSString *path, uint64_t bytes, NSString *message) {
        accepted = ok; regionID = [rid copy]; relativePath = [path copy];
        regionBytes = bytes; requestError = [message copy];
        dispatch_semaphore_signal(requested);
    }];
    if (!ZNWait(requested, 20.0) || !accepted || !regionID.length ||
        !ZNValidateRelativeRegionPath(relativePath, regionID) || regionBytes < minimum ||
        regionBytes > SIZE_MAX) {
        NSLog(@"[ZN Universal Allocator] Region request failed: %@", requestError ?: @"invalid Provider response");
        return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;
    }

    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID];
    if (!root) {
        ZNReleaseProviderRegion(connection, token, regionID);
        return ZN_ALLOCATOR_ERROR_REGION_INVALID;
    }
    NSString *filePath = [root URLByAppendingPathComponent:relativePath].path;
    int fd = open(filePath.fileSystemRepresentation, O_RDWR | O_NOFOLLOW);
    struct stat fileInfo = {0};
    BOOL validFile = fd >= 0 && fstat(fd, &fileInfo) == 0 &&
                     S_ISREG(fileInfo.st_mode) && fileInfo.st_size >= 0 &&
                     (uint64_t)fileInfo.st_size == regionBytes;
    void *mapping = validFile
        ? mmap(NULL, (size_t)regionBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        : MAP_FAILED;
    if (fd >= 0) close(fd);
    if (!validFile || mapping == MAP_FAILED) {
        ZNReleaseProviderRegion(connection, token, regionID);
        return ZN_ALLOCATOR_ERROR_REGION_INVALID;
    }

    int attachResult = zn_allocator_attach_region(allocator, regionID.UTF8String,
                                                   mapping, (size_t)regionBytes);
    if (attachResult != ZN_ALLOCATOR_OK) {
        munmap(mapping, (size_t)regionBytes);
        ZNReleaseProviderRegion(connection, token, regionID);
        return attachResult;
    }

    dispatch_semaphore_t confirmed = dispatch_semaphore_create(0);
    __block BOOL mapConfirmed = NO;
    __block NSString *confirmError = nil;
    [bridge confirmDonorRegionMappedForSession:token regionID:regionID
                               guestMappedBytes:regionBytes
                                          reply:^(BOOL ok, NSString *message) {
        mapConfirmed = ok; confirmError = [message copy]; dispatch_semaphore_signal(confirmed);
    }];
    if (!ZNWait(confirmed, 15.0) || !mapConfirmed) {
        (void)zn_allocator_detach_region(allocator, regionID.UTF8String);
        munmap(mapping, (size_t)regionBytes);
        ZNReleaseProviderRegion(connection, token, regionID);
        NSLog(@"[ZN Universal Allocator] Map acknowledgement failed: %@", confirmError);
        return ZN_ALLOCATOR_ERROR_REGION_INVALID;
    }

    os_unfair_lock_lock(&gSessionLock);
    if (!gMappedRegions) gMappedRegions = [NSMutableArray array];
    [gMappedRegions addObject:@{@"regionID":regionID, @"base":[NSValue valueWithPointer:mapping],
                                @"bytes":@(regionBytes)}];
    os_unfair_lock_unlock(&gSessionLock);
    NSLog(@"[ZN Universal Allocator] Attached shared pool region %@ (%llu bytes)",
          regionID, (unsigned long long)regionBytes);
    ZNUniversalAllocatorPublishTelemetry();
    return ZN_ALLOCATOR_OK;
}

BOOL ZNUniversalAllocatorStartForGuest(NSDictionary *appInfo) {
    if (![appInfo[@"znRAMDonorEnabled"] boolValue]) return NO;
    NSXPCListenerEndpoint *endpoint = appInfo[@"znRAMDonorEndpoint"];
    NSString *groupID = appInfo[@"strataDiagnosticsGroup"];
    NSString *bundleID = appInfo[@"selected"];
    if (![endpoint isKindOfClass:NSXPCListenerEndpoint.class] || !groupID.length ||
        !bundleID.length || [bundleID isEqualToString:@"builtinSideStore"]) return NO;

    NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorGuestBridgeV1)];
    [connection resume];

    dispatch_semaphore_t opened = dispatch_semaphore_create(0);
    __block BOOL openOK = NO;
    __block NSString *token = nil;
    __block uint64_t maximumBytes = 0;
    __block NSString *openError = nil;
    id<ZNDonorGuestBridgeV1> bridge = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        openError = error.localizedDescription ?: @"Guest Bridge session open failed.";
        dispatch_semaphore_signal(opened);
    }];
    [bridge openDonorSessionForGuestBundleID:bundleID
                             protocolVersion:ZNDonorGuestBridgeProtocolVersion
                          requestedFeatures:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]
                                      reply:^(BOOL accepted, NSString *session, NSUInteger version,
                                              uint64_t maxBytes, NSArray<NSString *> *features, NSString *message) {
        (void)features;
        openOK = accepted && version == ZNDonorGuestBridgeProtocolVersion;
        token = [session copy]; maximumBytes = maxBytes; openError = [message copy];
        dispatch_semaphore_signal(opened);
    }];
    if (!ZNWait(opened, 15.0) || !openOK || !token.length || !maximumBytes) {
        NSLog(@"[ZN Universal Allocator] Session unavailable: %@", openError ?: @"invalid session response");
        [connection invalidate];
        return NO;
    }

    ZNAllocatorConfig config = {
        .abi_version = ZN_ALLOCATOR_ABI_VERSION,
        .struct_size = sizeof(ZNAllocatorConfig),
        .max_region_bytes = maximumBytes,
        .preferred_region_bytes = 64ull * ZNMiB
    };
    ZNAllocator *allocator = NULL;
    int result = zn_allocator_create(&config, &allocator);
    if (result != ZN_ALLOCATOR_OK) {
        [connection invalidate];
        return NO;
    }
    ZNArena *arena = NULL;
    NSString *instanceID = NSUUID.UUID.UUIDString.lowercaseString;
    result = zn_allocator_create_arena(allocator, bundleID.UTF8String, instanceID.UTF8String,
                                       maximumBytes, &arena);
    if (result == ZN_ALLOCATOR_OK)
        result = zn_allocator_register_runtime_adapter(allocator, zn_runtime_adapter_native_v1());
    NSDictionary *providerContext = @{@"connection":connection, @"sessionToken":token, @"groupID":groupID};
    gProviderContext = providerContext;
    if (result == ZN_ALLOCATOR_OK)
        result = zn_allocator_set_region_provider(allocator, ZNUniversalAllocatorProvideRegion,
                                                   (__bridge void *)gProviderContext);
    if (result != ZN_ALLOCATOR_OK) {
        zn_allocator_destroy(allocator);
        gProviderContext = nil;
        dispatch_semaphore_t closeFailedSession = dispatch_semaphore_create(0);
        id<ZNDonorGuestBridgeV1> failedBridge = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            dispatch_semaphore_signal(closeFailedSession);
        }];
        [failedBridge closeDonorSession:token reply:^(BOOL ok, NSString *message) {
            (void)ok; (void)message; dispatch_semaphore_signal(closeFailedSession);
        }];
        (void)ZNWait(closeFailedSession, 5.0);
        [connection invalidate];
        return NO;
    }

    os_unfair_lock_lock(&gSessionLock);
    gStopping = NO;
    if (!gRegionLifecycleQueue) gRegionLifecycleQueue = dispatch_queue_create("com.zn.universal-allocator.regions", DISPATCH_QUEUE_SERIAL);
    gAllocator = allocator; gCurrentArena = arena; gBridgeConnection = connection;
    gSessionToken = token; gGroupID = [groupID copy]; gGuestBundleID = [bundleID copy];
    gMappedRegions = [NSMutableArray array];
    os_unfair_lock_unlock(&gSessionLock);

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                              5 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ ZNUniversalAllocatorPublishTelemetry(); });
    dispatch_resume(timer);
    gTelemetryTimer = timer;
    gMemoryWarningObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *notification) {
        ZNUniversalAllocatorHandleMemoryPressure();
    }];
    NSLog(@"[ZN Universal Allocator] Arena ready for %@; Donor mapping is lazy.", bundleID);
    ZNUniversalAllocatorPublishTelemetry();
    return YES;
}

ZNAllocator *ZNUniversalAllocatorGetGlobal(void) { return gAllocator; }
ZNArena *ZNUniversalAllocatorGetCurrentArena(void) { return gCurrentArena; }

void *ZNUniversalAllocatorAllocate(size_t size) {
    void *pointer = gCurrentArena ? zn_malloc(gCurrentArena, size) : NULL;
    ZNUniversalAllocatorPublishTelemetry();
    return pointer;
}
int ZNUniversalAllocatorDeallocate(void *pointer) {
    int result = gCurrentArena ? zn_free(gCurrentArena, pointer) : ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;
    ZNUniversalAllocatorPublishTelemetry();
    return result;
}

void ZNUniversalAllocatorPublishTelemetry(void) {
    ZNAllocator *allocator = gAllocator; ZNArena *arena = gCurrentArena;
    NSString *groupID = gGroupID; NSString *bundleID = gGuestBundleID;
    if (!allocator || !arena || !groupID.length) return;
    ZNAllocatorStats global = {0}; ZNArenaStats app = {0};
    if (zn_allocator_get_stats(allocator, &global) != ZN_ALLOCATOR_OK ||
        zn_arena_get_stats(arena, &app) != ZN_ALLOCATOR_OK) return;
    size_t arenaCount = zn_allocator_get_arena_count(allocator);
    ZNArenaStats *arenaSnapshots = arenaCount ? calloc(arenaCount, sizeof(ZNArenaStats)) : NULL;
    size_t copiedArenaCount = 0;
    NSMutableArray<NSDictionary *> *perApp = [NSMutableArray array];
    if (arenaSnapshots && zn_allocator_copy_arena_stats(allocator, arenaSnapshots,
                                                         arenaCount, &copiedArenaCount) == ZN_ALLOCATOR_OK) {
        for (size_t index = 0; index < copiedArenaCount; index++) {
            ZNArenaStats item = arenaSnapshots[index];
            [perApp addObject:@{
                @"bundleID":[NSString stringWithUTF8String:item.app_bundle_id] ?: @"",
                @"instanceID":[NSString stringWithUTF8String:item.instance_id] ?: @"",
                @"arenaID":@(item.arena_id), @"quotaBytes":@(item.quota_bytes),
                @"allocatedBytes":@(item.allocated_bytes), @"peakAllocatedBytes":@(item.peak_allocated_bytes),
                @"allocationCount":@(item.allocation_count), @"freeCount":@(item.free_count),
                @"failedAllocationCount":@(item.failed_allocation_count),
                @"fragmentationPermille":@(item.fragmentation_permille)
            }];
        }
    }
    free(arenaSnapshots);
    NSDictionary *report = @{
        @"schemaVersion":@1, @"allocatorABI":@(ZN_ALLOCATOR_ABI_VERSION),
        @"timestamp":@(NSDate.date.timeIntervalSince1970), @"pid":@(getpid()),
        @"guestBundleID":bundleID ?: @"", @"arenaID":@(app.arena_id),
        @"status":@"READY", @"regionBytes":@(global.region_bytes),
        @"allocatedBytes":@(global.allocated_bytes), @"freeBytes":@(global.free_bytes),
        @"largestFreeBlockBytes":@(global.largest_free_block_bytes),
        @"peakAppAllocatedBytes":@(app.peak_allocated_bytes),
        @"appAllocatedBytes":@(app.allocated_bytes), @"appQuotaBytes":@(app.quota_bytes),
        @"allocationCount":@(global.allocation_count), @"freeCount":@(global.free_count),
        @"failedAllocationCount":@(global.failed_allocation_count),
        @"arenaCount":@(global.arena_count), @"regionCount":@(global.region_count),
        @"reclaimableRegionBytes":@(global.reclaimable_region_bytes),
        @"fragmentationPermille":@(global.fragmentation_permille), @"apps":perApp,
        @"measurementContract":@"Counts only allocations routed through the registered Universal Allocator ABI; not total process memory or physical residency."
    };
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID];
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES
                                            attributes:nil error:nil];
    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    if (json) [json writeToURL:[directory URLByAppendingPathComponent:@"universal-allocator.json"]
                       options:NSDataWritingAtomic error:nil];
}

void ZNUniversalAllocatorHandleMemoryPressure(void) {
    if (!gRegionLifecycleQueue) return;
    dispatch_async(gRegionLifecycleQueue, ^{
        os_unfair_lock_lock(&gSessionLock);
        BOOL stopping = gStopping;
        ZNAllocator *allocator = gAllocator;
        NSXPCConnection *connection = gBridgeConnection;
        NSString *token = gSessionToken;
        NSArray<NSDictionary *> *snapshot = [gMappedRegions copy] ?: @[];
        os_unfair_lock_unlock(&gSessionLock);
        if (stopping || !allocator || !connection || !token.length) return;
        for (NSDictionary *record in snapshot) {
            NSString *regionID = record[@"regionID"];
            if (zn_allocator_detach_region(allocator, regionID.UTF8String) != ZN_ALLOCATOR_OK)
                continue; /* Any live allocation keeps the entire region mapped. */
            void *base = [record[@"base"] pointerValue];
            size_t bytes = [record[@"bytes"] unsignedLongLongValue];
            if (base && bytes) munmap(base, bytes);
            ZNReleaseProviderRegion(connection, token, regionID);
            os_unfair_lock_lock(&gSessionLock);
            [gMappedRegions removeObject:record];
            os_unfair_lock_unlock(&gSessionLock);
        }
        ZNUniversalAllocatorPublishTelemetry();
    });
}

void ZNUniversalAllocatorStop(void) {
    os_unfair_lock_lock(&gSessionLock);
    gStopping = YES;
    os_unfair_lock_unlock(&gSessionLock);
    if (gMemoryWarningObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:gMemoryWarningObserver];
        gMemoryWarningObserver = nil;
    }
    if (gTelemetryTimer) {
        dispatch_semaphore_t timerStopped = dispatch_semaphore_create(0);
        dispatch_source_set_cancel_handler(gTelemetryTimer, ^{ dispatch_semaphore_signal(timerStopped); });
        dispatch_source_cancel(gTelemetryTimer);
        (void)ZNWait(timerStopped, 3.0);
        gTelemetryTimer = nil;
    }
    if (gRegionLifecycleQueue) dispatch_sync(gRegionLifecycleQueue, ^{});
    ZNUniversalAllocatorPublishTelemetry();
    NSXPCConnection *connection = gBridgeConnection;
    NSString *token = gSessionToken;
    NSArray<NSDictionary *> *regions = nil;
    os_unfair_lock_lock(&gSessionLock);
    regions = [gMappedRegions copy] ?: @[];
    os_unfair_lock_unlock(&gSessionLock);

    /* LiveContainerMain has returned: the Guest is exiting, so no adapter may
     * retain or dereference these allocations after this point. */
    for (NSDictionary *record in regions) {
        void *base = [record[@"base"] pointerValue];
        size_t bytes = [record[@"bytes"] unsignedLongLongValue];
        NSString *regionID = record[@"regionID"];
        if (base && bytes) munmap(base, bytes);
        ZNReleaseProviderRegion(connection, token, regionID);
    }
    if (connection && token.length) {
        dispatch_semaphore_t closed = dispatch_semaphore_create(0);
        id<ZNDonorGuestBridgeV1> bridge = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            dispatch_semaphore_signal(closed);
        }];
        [bridge closeDonorSession:token reply:^(BOOL ok, NSString *message) {
            if (!ok) NSLog(@"[ZN Universal Allocator] Session close rejected: %@", message);
            dispatch_semaphore_signal(closed);
        }];
        (void)ZNWait(closed, 10.0);
        [connection invalidate];
    }
    zn_allocator_destroy(gAllocator);
    os_unfair_lock_lock(&gSessionLock);
    gAllocator = NULL; gCurrentArena = NULL; gBridgeConnection = nil;
    gSessionToken = nil; gGroupID = nil; gGuestBundleID = nil;
    gProviderContext = nil; gMappedRegions = nil;
    os_unfair_lock_unlock(&gSessionLock);
}
