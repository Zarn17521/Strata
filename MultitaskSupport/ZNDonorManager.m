#import "ZNDonorManager.h"
#import "LCSharedUtils.h"
#import "../Shared/ZNDonorRegionLifecycle.h"
#import "../Shared/ZNDonorProcessExit.h"
#import <os/proc.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdint.h>

@interface ZNDonorManager ()
- (instancetype)initPrivate;
@property(nonatomic, strong) dispatch_queue_t stateQueue;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSXPCConnection *> *providerConnections;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *regions;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *scenes;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *localSessions;
@property(nonatomic, copy) NSString *appGroupID;
@property(nonatomic, strong) NSURL *metadataURL;
@property(nonatomic, strong) dispatch_source_t statusTimer;
@end

// Publish Provider status as soon as the Library loads, not only after the first
// Donor-enabled game launch.
__attribute__((constructor)) static void ZNDonorManagerStartWithLibrary(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[ZNDonorManager sharedManager] configureWithAppGroupID:[LCSharedUtils appGroupID]];
    });
}

@implementation ZNDonorManager

+ (instancetype)sharedManager {
    static ZNDonorManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ manager = [[ZNDonorManager alloc] initPrivate]; });
    return manager;
}

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _stateQueue = dispatch_queue_create("com.zn.ramdonor.manager.state", DISPATCH_QUEUE_SERIAL);
        _providerConnections = [NSMutableDictionary dictionary];
        _regions = [NSMutableDictionary dictionary];
        _scenes = [NSMutableDictionary dictionary];
        _localSessions = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSString *)connectionKeyForScene:(NSString *)sceneOwnerID connection:(NSString *)connectionOwnerID {
    return [NSString stringWithFormat:@"%@:%@", sceneOwnerID ?: @"", connectionOwnerID ?: @""];
}

- (void)configureWithAppGroupID:(NSString *)appGroupID {
    if (!appGroupID.length) return;
    dispatch_sync(self.stateQueue, ^{
        if ([self.appGroupID isEqualToString:appGroupID] && self.metadataURL) return;
        self.appGroupID = [appGroupID copy];
        NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:appGroupID];
        if (!root) return;
        NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDonor/Manager" isDirectory:YES];
        NSError *error = nil;
        if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                    withIntermediateDirectories:YES
                                                     attributes:@{NSFilePosixPermissions:@0700}
                                                          error:&error]) return;
        self.metadataURL = [directory URLByAppendingPathComponent:@"region-ownership.json"];
        [self loadPersistedRegionsLocked];
        [self startStatusHeartbeatLocked];
    });
}

// The Provider and Manager both live in Zn's Library, so this process publishes
// the status and usage files that the Home, overlay and in-game HUDs read.
- (void)startStatusHeartbeatLocked {
    if (self.statusTimer) return;
    self.statusTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.stateQueue);
    if (!self.statusTimer) return;
    dispatch_source_set_timer(self.statusTimer, DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC, NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.statusTimer, ^{ [weakSelf publishStatusLocked]; });
    dispatch_resume(self.statusTimer);
}

// Modified pages in the Library's own view of each shared region, including
// pages modified through the Guest's mapping. An estimate, not allocator use.
- (BOOL)dirtyBytesLocked:(uint64_t *)dirtyBytes {
    size_t page = (size_t)getpagesize();
    uint64_t total = 0;
    BOOL measured = NO;
    for (NSDictionary *region in self.regions.allValues) {
        void *mapping = [region[@"mapping"] pointerValue];
        size_t size = [region[@"size"] unsignedLongLongValue];
        if (!mapping || !size) continue;
        size_t count = (size + page - 1) / page;
        NSMutableData *vector = [NSMutableData dataWithLength:count];
        char *states = vector.mutableBytes;
        if (!states || mincore(mapping, size, states) != 0) return NO;
        for (size_t i = 0; i < count; i++) {
            if (states[i] & (MINCORE_MODIFIED | MINCORE_MODIFIED_OTHER)) total += page;
        }
        measured = YES;
    }
    *dirtyBytes = total;
    return measured;
}

- (void)publishStatusLocked {
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.appGroupID];
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                withIntermediateDirectories:YES attributes:nil error:nil]) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    uint64_t dirtyBytes = 0;
    BOOL measured = [self dirtyBytesLocked:&dirtyBytes];
    // Readers expect these status and listener keys. The Provider is in-process,
    // so it is ready whenever this heartbeat is running.
    NSDictionary *reports = @{
        @"donor-provider-status.json": @{@"schemaVersion":@1,
            @"testName":@"ZN RAM Donor Library Provider", @"timestamp":@(now),
            @"pid":@(getpid()), @"libraryPID":@(getpid()),
            @"status":@"REGISTERED_WITH_LIBRARY", @"providerListenerReady":@YES,
            @"providerLimitBytes":@([self effectiveLocalCapacityLocked])},
        @"donor-guest-memory.json": @{@"schemaVersion":@1, @"sampledAt":@(now),
            @"telemetryValid":@(measured), @"dirtyBytes":@(dirtyBytes),
            @"source":@"library-mincore"}
    };
    for (NSString *filename in reports) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:reports[filename] options:0 error:nil];
        [data writeToURL:[directory URLByAppendingPathComponent:filename]
                 options:NSDataWritingAtomic error:nil];
    }
}

- (void)loadPersistedRegionsLocked {
    if (!self.metadataURL || self.regions.count) return;
    NSData *data = [NSData dataWithContentsOfURL:self.metadataURL];
    id decoded = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![decoded isKindOfClass:NSArray.class]) return;
    for (id item in (NSArray *)decoded) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *regionID = item[@"regionID"];
        if (![regionID isKindOfClass:NSString.class] || !regionID.length) continue;
        NSMutableDictionary *record = [item mutableCopy];
        // A process restart invalidates in-memory connection and mapping proofs.
        // Preserve backing metadata but fail closed until exact recovery evidence exists.
        ZNDonorRegionState oldState = [record[@"lifecycleState"] integerValue];
        record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
            oldState, ZNDonorRegionEventProviderRestarted, 0));
        record[@"recoveredAfterManagerRestart"] = @YES;
        self.regions[regionID] = record;
    }
    [self reclaimExitedGuestRegionsLocked];
    [self persistRegionsLocked];
}

// Games are normally killed without releasing their regions. Without this,
// those quarantined regions consume the quota forever (also across restarts).
- (void)reclaimExitedGuestRegionsLocked {
    BOOL changed = NO;
    for (NSString *regionID in [self.regions.allKeys copy]) {
        NSDictionary *record = self.regions[regionID];
        if (!ZNDonorGuestProcessHasExited([record[@"guestPID"] intValue])) continue;
        ZNDonorRegionState next = ZNDonorRegionLifecycleApply(
            (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
            ZNDonorRegionEventGuestProcessExitConfirmed, 1);
        if (!ZNDonorRegionMayRelease(next)) continue;
        NSMutableDictionary *cleanup = [record mutableCopy];
        // Recovered metadata lives in the App Group, so never unlink its stored
        // path. Rebuild it from a validated region ID instead.
        if (!record[@"fd"]) {
            [cleanup removeObjectForKey:@"path"];
            NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.appGroupID];
            if (root && [[NSUUID alloc] initWithUUIDString:regionID]) {
                cleanup[@"path"] = [root URLByAppendingPathComponent:
                    [NSString stringWithFormat:@"Library/StrataDonor/Regions/%@.region", regionID]].path;
            }
        }
        [self cleanupLocalRegionRecord:cleanup];
        [self.regions removeObjectForKey:regionID];
        changed = YES;
    }
    if (!changed) return;
    for (NSString *token in [self.localSessions.allKeys copy]) {
        NSDictionary *session = self.localSessions[token];
        if (ZNDonorGuestProcessHasExited([session[@"guestPID"] intValue]))
            [self.localSessions removeObjectForKey:token];
    }
    [self persistRegionsLocked];
}

- (void)persistRegionsLocked {
    if (!self.metadataURL) return;
    NSMutableArray *snapshot = [NSMutableArray arrayWithCapacity:self.regions.count];
    for (NSDictionary *record in self.regions.allValues) {
        NSMutableDictionary *safe = [record mutableCopy];
        [safe removeObjectForKey:@"mapping"];
        [safe removeObjectForKey:@"fd"];
        if ([NSJSONSerialization isValidJSONObject:safe]) [snapshot addObject:safe];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
    if (data) [data writeToURL:self.metadataURL options:NSDataWritingAtomic error:nil];
}


static const uint64_t ZNManagerMiB = 1024ull * 1024ull;
static const uint64_t ZNManagerSystemReserve = 768ull * ZNManagerMiB;
static const uint64_t ZNManagerMaximumCapacityMiB = 1024ull;

- (uint64_t)effectiveLocalCapacityLocked {
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:self.appGroupID];
    NSInteger configured = [shared integerForKey:@"ZN_RAM_DONOR_MAX_MIB"];
    if (configured <= 0) configured = (NSInteger)ZNManagerMaximumCapacityMiB;
    configured = MAX(128, MIN(configured, (NSInteger)ZNManagerMaximumCapacityMiB));
    uint64_t physicalCeiling = (NSProcessInfo.processInfo.physicalMemory / 6ull / ZNManagerMiB) * ZNManagerMiB;
    uint64_t ceiling = MIN((uint64_t)configured * ZNManagerMiB, physicalCeiling);
    id autoValue = [shared objectForKey:@"ZN_RAM_DONOR_AUTO"];
    BOOL autoEnabled = autoValue ? [autoValue boolValue] : YES;
    if (!autoEnabled) return ceiling;
    uint64_t available = os_proc_available_memory();
    if (available <= ZNManagerSystemReserve) return 0;
    uint64_t budget = ((available - ZNManagerSystemReserve) / 2ull / ZNManagerMiB) * ZNManagerMiB;
    return MIN(ceiling, budget);
}

- (void)cleanupLocalRegionRecord:(NSDictionary *)record {
    void *mapping = [record[@"mapping"] pointerValue];
    size_t size = [record[@"size"] unsignedLongLongValue];
    NSNumber *fdNumber = record[@"fd"];
    NSString *path = record[@"path"];
    if (mapping && mapping != MAP_FAILED && size) munmap(mapping, size);
    // Recovered metadata deliberately has no fd or mapping. Never interpret a
    // missing fd as descriptor 0 (stdin) during post-restart cleanup.
    if (fdNumber) {
        int fd = fdNumber.intValue;
        if (fd >= 0) close(fd);
    }
    if (path.length) unlink(path.fileSystemRepresentation);
}

- (NSDictionary<NSString *, id> *)openLocalSessionForGuestBundleID:(NSString *)guestBundleID
                                                     protocolVersion:(NSUInteger)protocolVersion
                                                  requestedFeatures:(NSArray<NSString *> *)requestedFeatures
                                                       sceneOwnerID:(NSString *)sceneOwnerID
                                                  connectionOwnerID:(NSString *)connectionOwnerID
                                                           guestPID:(int32_t)guestPID
                                               processGenerationID:(NSString *)processGenerationID {
    if (!guestBundleID.length || guestBundleID.length > 256 || protocolVersion != 1 ||
        !sceneOwnerID.length || !connectionOwnerID.length || guestPID <= 0 || !processGenerationID.length) return nil;
    __block NSDictionary *result = nil;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *scene = self.scenes[sceneOwnerID];
        NSDictionary *owner = scene[@"connectionOwners"][connectionOwnerID];
        if (![scene[@"guestBundleID"] isEqualToString:guestBundleID] ||
            [scene[@"guestPID"] intValue] != guestPID ||
            ![scene[@"processGenerationID"] isEqualToString:processGenerationID] ||
            ![owner[@"connected"] boolValue] || [owner[@"guestPID"] intValue] != guestPID) return;
        for (NSString *token in self.localSessions) {
            NSDictionary *existing = self.localSessions[token];
            if (![existing[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
                ![existing[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) continue;
            if ([existing[@"guestBundleID"] isEqualToString:guestBundleID]) {
                result = @{@"sessionToken":token, @"protocolVersion":@1,
                           @"maximumBytes":@([self effectiveLocalCapacityLocked]),
                           @"features":existing[@"features"] ?: @[]};
            }
            return;
        }
        NSSet *supported = [NSSet setWithArray:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]];
        NSMutableArray *features = [NSMutableArray array];
        for (id feature in requestedFeatures ?: @[]) {
            if ([feature isKindOfClass:NSString.class] && [supported containsObject:feature]) [features addObject:feature];
        }
        NSString *token = NSUUID.UUID.UUIDString.lowercaseString;
        self.localSessions[token] = [@{@"sceneOwnerID":sceneOwnerID, @"connectionOwnerID":connectionOwnerID,
            @"guestBundleID":guestBundleID, @"guestPID":@(guestPID),
            @"processGenerationID":processGenerationID, @"features":[features copy],
            @"created":@(NSDate.date.timeIntervalSince1970)} mutableCopy];
        result = @{@"sessionToken":token, @"protocolVersion":@1,
                   @"maximumBytes":@([self effectiveLocalCapacityLocked]), @"features":[features copy]};
    });
    return result;
}

- (NSDictionary<NSString *, id> *)allocateLocalRegionForSession:(NSString *)sessionToken
                                                   minimumBytes:(uint64_t)minimumBytes
                                                  preferredBytes:(uint64_t)preferredBytes
                                                      alignment:(uint64_t)alignment
                                                         purpose:(NSString *)purpose
                                                    sceneOwnerID:(NSString *)sceneOwnerID
                                               connectionOwnerID:(NSString *)connectionOwnerID {
    if (!sessionToken.length || !sceneOwnerID.length || !connectionOwnerID.length) return nil;
    __block NSDictionary *result = nil;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *session = self.localSessions[sessionToken];
        if (![session[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![session[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;
        const uint64_t page = 4096;
        [self reclaimExitedGuestRegionsLocked];
        uint64_t limit = [self effectiveLocalCapacityLocked];
        if (!minimumBytes || preferredBytes < minimumBytes || minimumBytes > limit ||
            alignment < page || alignment > ZNManagerMiB || (alignment & (alignment - 1)) != 0 ||
            !purpose.length || purpose.length > 96) return;

        NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.appGroupID];
        NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDonor/Regions" isDirectory:YES];
        NSError *directoryError = nil;
        if (!root || ![NSFileManager.defaultManager createDirectoryAtURL:directory
                                              withIntermediateDirectories:YES
                                                               attributes:@{NSFilePosixPermissions:@0700}
                                                                    error:&directoryError]) return;
        NSString *regionID = NSUUID.UUID.UUIDString.lowercaseString;
        NSString *filename = [regionID stringByAppendingString:@".region"];
        int dirFD = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (dirFD < 0) return;
        int fd = openat(dirFD, filename.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
        int saved = errno;
        close(dirFD);
        if (fd < 0) return;
        // Size the region from one live reading. Comparing two readings rejected
        // the whole request whenever headroom dipped in between.
        limit = [self effectiveLocalCapacityLocked];
        uint64_t activeBytes = 0;
        BOOL overflow = NO;
        for (NSDictionary *region in self.regions.allValues) {
            uint64_t bytes = [region[@"size"] unsignedLongLongValue];
            if (bytes > UINT64_MAX - activeBytes) { overflow = YES; break; }
            activeBytes += bytes;
        }
        uint64_t available = (!overflow && activeBytes < limit) ? limit - activeBytes : 0;
        uint64_t size = (MIN(preferredBytes, available) / alignment) * alignment;
        if (size < minimumBytes || size > SIZE_MAX) {
            close(fd); unlink([[directory URLByAppendingPathComponent:filename].path fileSystemRepresentation]); return;
        }
        if (ftruncate(fd, (off_t)size) != 0) {
            saved = errno; close(fd); unlink([[directory URLByAppendingPathComponent:filename].path fileSystemRepresentation]); return;
        }
        void *mapping = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (mapping == MAP_FAILED) {
            saved = errno; close(fd); unlink([[directory URLByAppendingPathComponent:filename].path fileSystemRepresentation]); return;
        }
        NSString *path = [[directory URLByAppendingPathComponent:filename] path];
        NSMutableDictionary *record = [@{@"regionID":regionID, @"sessionToken":sessionToken,
            @"sceneOwnerID":sceneOwnerID, @"connectionOwnerID":connectionOwnerID,
            @"guestBundleID":session[@"guestBundleID"], @"guestPID":session[@"guestPID"],
            @"processGenerationID":session[@"processGenerationID"], @"path":path,
            @"size":@(size), @"purpose":[purpose copy],
            @"lifecycleState":@(ZNDonorRegionStateActive),
            @"mapping":[NSValue valueWithPointer:mapping], @"fd":@(fd)} mutableCopy];
        self.regions[regionID] = record;
        [self persistRegionsLocked];
        result = @{@"regionID":regionID,
                   @"relativePath":[NSString stringWithFormat:@"Library/StrataDonor/Regions/%@", filename],
                   @"size":@(size)};
    });
    return result;
}

- (BOOL)confirmLocalRegionMappedForSession:(NSString *)sessionToken
                                  regionID:(NSString *)regionID
                           guestMappedBytes:(uint64_t)guestMappedBytes
                              sceneOwnerID:(NSString *)sceneOwnerID
                         connectionOwnerID:(NSString *)connectionOwnerID {
    __block BOOL accepted = NO;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
        if (![record[@"sessionToken"] isEqualToString:sessionToken] ||
            ![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![record[@"connectionOwnerID"] isEqualToString:connectionOwnerID] ||
            [record[@"size"] unsignedLongLongValue] != guestMappedBytes) return;
        ZNDonorRegionState state = (ZNDonorRegionState)[record[@"lifecycleState"] integerValue];
        if (state != ZNDonorRegionStateActive) return;
        record[@"mapped"] = @YES;
        record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(state, ZNDonorRegionEventMapAcknowledged, 0));
        self.regions[regionID] = record;
        [self persistRegionsLocked];
        accepted = YES;
    });
    return accepted;
}

- (BOOL)releaseLocalRegionForSession:(NSString *)sessionToken
                            regionID:(NSString *)regionID
                   guestUnmapConfirmed:(BOOL)guestUnmapConfirmed
                         sceneOwnerID:(NSString *)sceneOwnerID
                    connectionOwnerID:(NSString *)connectionOwnerID {
    if (!guestUnmapConfirmed) return NO;
    __block BOOL released = NO;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *candidate = [self.regions[regionID] mutableCopy];
        if (![candidate[@"sessionToken"] isEqualToString:sessionToken] ||
            ![candidate[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![candidate[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;
        ZNDonorRegionState next = ZNDonorRegionLifecycleApply(
            (ZNDonorRegionState)[candidate[@"lifecycleState"] integerValue],
            ZNDonorRegionEventGuestUnmapAcknowledged, 0);
        if (!ZNDonorRegionMayRelease(next)) return;
        candidate[@"lifecycleState"] = @(next);
        self.regions[regionID] = candidate;
        // Persist SafeToRelease before touching the backing object. If the app
        // exits during cleanup, restart recovery still knows this region existed.
        [self persistRegionsLocked];
        [self cleanupLocalRegionRecord:candidate];
        candidate[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
            next, ZNDonorRegionEventReleaseCompleted, 0));
        [self.regions removeObjectForKey:regionID];
        [self persistRegionsLocked];
        released = YES;
    });
    return released;
}
- (BOOL)closeLocalSession:(NSString *)sessionToken
             sceneOwnerID:(NSString *)sceneOwnerID
        connectionOwnerID:(NSString *)connectionOwnerID {
    __block BOOL closed = NO;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *session = self.localSessions[sessionToken];
        if (![session[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![session[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;
        for (NSDictionary *region in self.regions.allValues) {
            if ([region[@"sessionToken"] isEqualToString:sessionToken]) return;
        }
        [self.localSessions removeObjectForKey:sessionToken];
        closed = YES;
    });
    return closed;
}

- (void)registerSceneOwnerID:(NSString *)sceneOwnerID
              guestBundleID:(NSString *)guestBundleID
                   guestPID:(int32_t)guestPID
       processGenerationID:(NSString *)processGenerationID {
    if (!sceneOwnerID.length || !guestBundleID.length || guestPID <= 0 || !processGenerationID.length) return;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *scene = [self.scenes[sceneOwnerID] mutableCopy] ?: [NSMutableDictionary dictionary];
        scene[@"guestBundleID"] = [guestBundleID copy];
        scene[@"guestPID"] = @(guestPID);
        scene[@"processGenerationID"] = [processGenerationID copy];
        if (!scene[@"connectionOwners"]) scene[@"connectionOwners"] = [NSMutableDictionary dictionary];
        self.scenes[sceneOwnerID] = scene;
    });
}

- (void)registerConnectionOwnerID:(NSString *)connectionOwnerID
                    sceneOwnerID:(NSString *)sceneOwnerID
                         guestPID:(int32_t)guestPID {
    if (!connectionOwnerID.length || !sceneOwnerID.length || guestPID <= 0) return;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *scene = [self.scenes[sceneOwnerID] mutableCopy];
        if (!scene) return;
        NSMutableDictionary *owners = [scene[@"connectionOwners"] mutableCopy] ?: [NSMutableDictionary dictionary];
        owners[connectionOwnerID] = @{@"guestPID":@(guestPID), @"connected":@YES};
        scene[@"guestPID"] = @(guestPID);
        scene[@"connectionOwners"] = owners;
        self.scenes[sceneOwnerID] = scene;
    });
}

- (BOOL)setProviderConnection:(NSXPCConnection *)connection
                sceneOwnerID:(NSString *)sceneOwnerID
         connectionOwnerID:(NSString *)connectionOwnerID {
    if (!connection || !sceneOwnerID.length || !connectionOwnerID.length) return NO;
    __block BOOL stored = NO;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *scene = self.scenes[sceneOwnerID];
        NSDictionary *owner = scene[@"connectionOwners"][connectionOwnerID];
        if (!owner || ![owner[@"connected"] boolValue] ||
            [owner[@"guestPID"] intValue] != [scene[@"guestPID"] intValue]) return;
        NSString *key = [self connectionKeyForScene:sceneOwnerID connection:connectionOwnerID];
        if (self.providerConnections[key]) return;
        self.providerConnections[key] = connection;
        stored = YES;
    });
    return stored;
}

- (NSXPCConnection *)providerConnectionForSceneOwnerID:(NSString *)sceneOwnerID
                                     connectionOwnerID:(NSString *)connectionOwnerID {
    __block NSXPCConnection *connection = nil;
    dispatch_sync(self.stateQueue, ^{
        connection = self.providerConnections[[self connectionKeyForScene:sceneOwnerID connection:connectionOwnerID]];
    });
    return connection;
}

- (void)removeProviderConnectionForSceneOwnerID:(NSString *)sceneOwnerID
                             connectionOwnerID:(NSString *)connectionOwnerID
                                   invalidate:(BOOL)invalidate {
    __block NSXPCConnection *connection = nil;
    dispatch_sync(self.stateQueue, ^{
        NSString *key = [self connectionKeyForScene:sceneOwnerID connection:connectionOwnerID];
        connection = self.providerConnections[key];
        [self.providerConnections removeObjectForKey:key];
    });
    if (invalidate) [connection invalidate];
}

- (NSUInteger)markProviderConnectionInvalidatedForSceneOwnerID:(NSString *)sceneOwnerID
                                             connectionOwnerID:(NSString *)connectionOwnerID {
    if (!sceneOwnerID.length || !connectionOwnerID.length) return 0;
    __block NSUInteger changed = 0;
    dispatch_sync(self.stateQueue, ^{
        for (NSString *regionID in [self.regions.allKeys copy]) {
            NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
            if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
                ![record[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) continue;
            record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
                (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
                ZNDonorRegionEventDisconnected, 0));
            record[@"providerConnectionInvalidated"] = @YES;
            self.regions[regionID] = record;
            changed++;
        }
        NSString *key = [self connectionKeyForScene:sceneOwnerID connection:connectionOwnerID];
        [self.providerConnections removeObjectForKey:key];
        [self persistRegionsLocked];
    });
    return changed;
}

- (BOOL)upsertRegionRecord:(NSDictionary<NSString *,id> *)record
             sceneOwnerID:(NSString *)sceneOwnerID
        connectionOwnerID:(NSString *)connectionOwnerID
             sessionToken:(NSString *)sessionToken
            guestBundleID:(NSString *)guestBundleID
                 guestPID:(int32_t)guestPID
     processGenerationID:(NSString *)processGenerationID {
    NSString *regionID = record[@"regionID"];
    if (![regionID isKindOfClass:NSString.class] || !regionID.length ||
        !sceneOwnerID.length || !connectionOwnerID.length || !sessionToken.length ||
        !guestBundleID.length || guestPID <= 0 || !processGenerationID.length) return NO;
    __block BOOL stored = NO;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *scene = self.scenes[sceneOwnerID];
        NSDictionary *connectionOwner = scene[@"connectionOwners"][connectionOwnerID];
        if (!scene || ![scene[@"guestBundleID"] isEqualToString:guestBundleID] ||
            [scene[@"guestPID"] intValue] != guestPID ||
            ![scene[@"processGenerationID"] isEqualToString:processGenerationID] ||
            ![connectionOwner[@"connected"] boolValue] ||
            [connectionOwner[@"guestPID"] intValue] != guestPID ||
            self.regions[regionID]) return;
        NSMutableDictionary *owned = [record mutableCopy];
        owned[@"regionID"] = regionID;
        owned[@"sceneOwnerID"] = sceneOwnerID;
        owned[@"connectionOwnerID"] = connectionOwnerID;
        owned[@"sessionToken"] = sessionToken;
        owned[@"guestBundleID"] = guestBundleID;
        owned[@"guestPID"] = @(guestPID);
        owned[@"processGenerationID"] = processGenerationID;
        owned[@"lifecycleState"] = @(ZNDonorRegionStateActive);
        self.regions[regionID] = owned;
        [self persistRegionsLocked];
        stored = YES;
    });
    return stored;
}

- (NSDictionary<NSString *,id> *)regionRecordForID:(NSString *)regionID
                                      sceneOwnerID:(NSString *)sceneOwnerID
                                 connectionOwnerID:(NSString *)connectionOwnerID {
    __block NSDictionary *result = nil;
    dispatch_sync(self.stateQueue, ^{
        NSDictionary *record = self.regions[regionID];
        if ([record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] &&
            [record[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) result = [record copy];
    });
    return result;
}

- (BOOL)applyLifecycleEvent:(NSInteger)event
                  regionID:(NSString *)regionID
              sceneOwnerID:(NSString *)sceneOwnerID
         connectionOwnerID:(NSString *)connectionOwnerID
      exactProcessExitProof:(BOOL)exactProcessExitProof {
    __block BOOL changed = NO;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
        if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![record[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;
        ZNDonorRegionState next = ZNDonorRegionLifecycleApply(
            (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
            (ZNDonorRegionEvent)event, exactProcessExitProof ? 1 : 0);
        record[@"lifecycleState"] = @(next);
        self.regions[regionID] = record;
        [self persistRegionsLocked];
        changed = YES;
    });
    return changed;
}

- (BOOL)completeReleaseForRegionID:(NSString *)regionID
                     sceneOwnerID:(NSString *)sceneOwnerID
                connectionOwnerID:(NSString *)connectionOwnerID {
    __block BOOL removed = NO;
    dispatch_sync(self.stateQueue, ^{
        NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
        if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
            ![record[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;
        ZNDonorRegionState state = (ZNDonorRegionState)[record[@"lifecycleState"] integerValue];
        if (!ZNDonorRegionMayRelease(state)) return;
        record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
            state, ZNDonorRegionEventReleaseCompleted, 0));
        [self.regions removeObjectForKey:regionID];
        [self persistRegionsLocked];
        removed = YES;
    });
    return removed;
}

- (NSUInteger)markConnectionDisconnected:(NSString *)connectionOwnerID
                           sceneOwnerID:(NSString *)sceneOwnerID {
    if (!connectionOwnerID.length || !sceneOwnerID.length) return 0;
    __block NSUInteger changed = 0;
    __block NSXPCConnection *connection = nil;
    dispatch_sync(self.stateQueue, ^{
        for (NSString *regionID in [self.regions.allKeys copy]) {
            NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
            if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
                ![record[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) continue;
            record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
                (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
                ZNDonorRegionEventDisconnected, 0));
            self.regions[regionID] = record;
            changed++;
        }
        NSString *key = [self connectionKeyForScene:sceneOwnerID connection:connectionOwnerID];
        connection = self.providerConnections[key];
        [self.providerConnections removeObjectForKey:key];
        for (NSString *token in [self.localSessions.allKeys copy]) {
            NSDictionary *session = self.localSessions[token];
            if (![session[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||
                ![session[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) continue;
            BOOL hasOwnedRegion = NO;
            for (NSDictionary *region in self.regions.allValues) {
                if ([region[@"sessionToken"] isEqualToString:token]) { hasOwnedRegion = YES; break; }
            }
            if (hasOwnedRegion) {
                NSMutableDictionary *orphanSession = [session mutableCopy];
                orphanSession[@"disconnected"] = @YES;
                self.localSessions[token] = orphanSession;
            } else {
                [self.localSessions removeObjectForKey:token];
            }
        }
        NSMutableDictionary *scene = [self.scenes[sceneOwnerID] mutableCopy];
        NSMutableDictionary *owners = [scene[@"connectionOwners"] mutableCopy];
        [owners removeObjectForKey:connectionOwnerID];
        scene[@"connectionOwners"] = owners ?: @{};
        if (scene) self.scenes[sceneOwnerID] = scene;
        [self persistRegionsLocked];
    });
    [connection invalidate];
    return changed;
}

- (NSUInteger)interruptSceneOwnerID:(NSString *)sceneOwnerID {
    if (!sceneOwnerID.length) return 0;
    __block NSUInteger changed = 0;
    __block NSArray<NSXPCConnection *> *connections = nil;
    dispatch_sync(self.stateQueue, ^{
        NSMutableArray *toInvalidate = [NSMutableArray array];
        for (NSString *regionID in [self.regions.allKeys copy]) {
            NSMutableDictionary *record = [self.regions[regionID] mutableCopy];
            if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID]) continue;
            record[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
                (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
                ZNDonorRegionEventHostInterrupted, 0));
            self.regions[regionID] = record;
            changed++;
        }
        NSString *prefix = [sceneOwnerID stringByAppendingString:@":"];
        for (NSString *key in [self.providerConnections.allKeys copy]) {
            if (![key hasPrefix:prefix]) continue;
            [toInvalidate addObject:self.providerConnections[key]];
            [self.providerConnections removeObjectForKey:key];
        }
        [self.scenes removeObjectForKey:sceneOwnerID];
        for (NSString *token in [self.localSessions.allKeys copy]) {
            NSDictionary *session = self.localSessions[token];
            if (![session[@"sceneOwnerID"] isEqualToString:sceneOwnerID]) continue;
            BOOL hasOwnedRegion = NO;
            for (NSDictionary *region in self.regions.allValues) {
                if ([region[@"sessionToken"] isEqualToString:token]) { hasOwnedRegion = YES; break; }
            }
            if (hasOwnedRegion) {
                NSMutableDictionary *orphanSession = [session mutableCopy];
                orphanSession[@"sceneInterrupted"] = @YES;
                self.localSessions[token] = orphanSession;
            } else {
                [self.localSessions removeObjectForKey:token];
            }
        }
        connections = [toInvalidate copy];
        [self persistRegionsLocked];
    });
    for (NSXPCConnection *connection in connections) [connection invalidate];
    return changed;
}

- (NSArray<NSDictionary<NSString *,id> *> *)regionSnapshotForSceneOwnerID:(NSString *)sceneOwnerID {
    __block NSArray *result = nil;
    dispatch_sync(self.stateQueue, ^{
        NSMutableArray *records = [NSMutableArray array];
        for (NSDictionary *record in self.regions.allValues) {
            if ([record[@"sceneOwnerID"] isEqualToString:sceneOwnerID]) [records addObject:[record copy]];
        }
        result = [records copy];
    });
    return result ?: @[];
}

@end
