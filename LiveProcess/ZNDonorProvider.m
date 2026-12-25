#import "ZNDonorProvider.h"
#import "StrataRAMDonorTest.h"
#import "../SideStoreSupport/XPCServer.h"
#import "../LiveContainer/LCSharedUtils.h"
#import "../Shared/ZNDonorRegionLifecycle.h"
#import <os/proc.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdint.h>

static const void *ZNProviderConnectionIdentityKey = &ZNProviderConnectionIdentityKey;
static NSString *ZNProviderConnectionKey(NSXPCConnection *connection) {
    if (!connection) return @"";
    @synchronized (connection) {
        NSString *identity = objc_getAssociatedObject(connection, ZNProviderConnectionIdentityKey);
        if (!identity.length) {
            identity = NSUUID.UUID.UUIDString.lowercaseString;
            objc_setAssociatedObject(connection, ZNProviderConnectionIdentityKey, identity, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        return identity;
    }
}
static const uint64_t ZNProviderMiB = 1024ull * 1024ull;
static const uint64_t ZNProviderSystemReserve = 768ull * ZNProviderMiB;
static const NSInteger ZNProviderMaximumCapacityMiB = 1024;

static uint64_t ZNProviderConfiguredCapacity(NSUserDefaults *shared) {
    NSInteger configured = [shared integerForKey:@"ZN_RAM_DONOR_MAX_MIB"];
    if (configured <= 0) configured = ZNProviderMaximumCapacityMiB;
    configured = MAX(128, MIN(configured, ZNProviderMaximumCapacityMiB));
    uint64_t physicalCeiling = (NSProcessInfo.processInfo.physicalMemory / 6ull / ZNProviderMiB) * ZNProviderMiB;
    return MIN((uint64_t)configured * ZNProviderMiB, physicalCeiling);
}

static uint64_t ZNProviderEffectiveCapacity(NSString *groupID) {
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:groupID];
    uint64_t ceiling = ZNProviderConfiguredCapacity(shared);
    id autoValue = [shared objectForKey:@"ZN_RAM_DONOR_AUTO"];
    BOOL autoEnabled = autoValue ? [autoValue boolValue] : YES;
    if (!autoEnabled) return ceiling;
    // This is the SideStore LiveProcess process view of available memory, not
    // an aggregate host+guest measurement. Keep the reserve conservative and
    // treat the result only as a region quota, never a physical-RAM guarantee.
    uint64_t available = os_proc_available_memory();
    if (available <= ZNProviderSystemReserve) return 0;
    uint64_t budget = ((available - ZNProviderSystemReserve) / 2ull / ZNProviderMiB) * ZNProviderMiB;
    return MIN(ceiling, budget);
}

@interface ZNDonorProviderService : NSObject <NSXPCListenerDelegate, ZNDonorProviderV1>
@property(nonatomic, copy) NSString *groupID;
@property(atomic) int32_t expectedClientPID;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *sessions;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *regions;
- (instancetype)initWithGroupID:(NSString *)groupID expectedClientPID:(int32_t)pid;
- (void)cleanupResourcesForConnectionKey:(NSString *)key;
@end

@implementation ZNDonorProviderService

- (instancetype)initWithGroupID:(NSString *)groupID expectedClientPID:(int32_t)pid {
    self = [super init];
    if (self) {
        _groupID = [groupID copy];
        _expectedClientPID = pid;
        _sessions = [NSMutableDictionary dictionary];
        _regions = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSString *)currentConnectionKey {
    return ZNProviderConnectionKey([NSXPCConnection currentConnection]);
}

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    (void)listener;
    // The Library host is the only permitted Provider client. Guest runtimes
    // connect to the Library broker, never directly to this Provider endpoint.
    if (self.expectedClientPID <= 0 || connection.processIdentifier != self.expectedClientPID) {
        [connection invalidate];
        return NO;
    }
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorProviderV1)];
    connection.exportedObject = self;
    // Use the same stable identity for RPC ownership checks and the
    // invalidation handler. A pointer-derived key cannot match the UUID
    // returned by currentConnectionKey and would silently skip cleanup.
    NSString *key = ZNProviderConnectionKey(connection);
    __weak typeof(self) weakSelf = self;
    connection.invalidationHandler = ^{ [weakSelf cleanupResourcesForConnectionKey:key]; };
    [connection resume];
    return YES;
}

- (void)ping:(uint64_t)sequence reply:(void (^)(uint64_t, double))reply {
    reply(sequence, NSProcessInfo.processInfo.systemUptime);
}

- (void)openDonorSessionForGuestBundleID:(NSString *)guestBundleID
                         protocolVersion:(NSUInteger)protocolVersion
                      requestedFeatures:(NSArray<NSString *> *)requestedFeatures
                                  reply:(void (^)(BOOL, NSString *, NSUInteger, uint64_t, NSArray<NSString *> *, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    if (!owner.length || !guestBundleID.length || guestBundleID.length > 256) {
        reply(NO, nil, ZNDonorProviderProtocolVersion, 0, nil, @"Invalid Library broker or guest identity.");
        return;
    }
    if (protocolVersion != ZNDonorProviderProtocolVersion) {
        reply(NO, nil, ZNDonorProviderProtocolVersion, 0, nil, @"Unsupported Provider protocol version.");
        return;
    }
    NSSet *supported = [NSSet setWithArray:@[@"shared-region-v1", @"explicit-map-ack", @"explicit-release-ack"]];
    NSMutableArray *enabled = [NSMutableArray array];
    for (id feature in requestedFeatures ?: @[]) {
        if ([feature isKindOfClass:NSString.class] && [supported containsObject:feature]) [enabled addObject:feature];
    }
    NSString *token = nil;
    NSString *ownershipError = nil;
    @synchronized (self) {
        for (NSString *existingToken in self.sessions) {
            NSDictionary *session = self.sessions[existingToken];
            if (![session[@"owner"] isEqualToString:owner]) continue;
            if ([session[@"guest"] isEqualToString:guestBundleID]) {
                // Repeated opens for the same authenticated connection and Guest
                // reuse the existing token instead of creating a second session.
                token = existingToken;
            } else {
                ownershipError = @"This Library connection already owns a Provider session for a different Guest.";
            }
            break;
        }
        if (!token.length && !ownershipError.length) {
            token = NSUUID.UUID.UUIDString.lowercaseString;
            self.sessions[token] = @{@"owner":owner, @"guest":guestBundleID, @"created":NSDate.date};
        }
    }
    if (ownershipError.length) {
        reply(NO, nil, ZNDonorProviderProtocolVersion, 0, nil, ownershipError);
        return;
    }
    reply(YES, token, ZNDonorProviderProtocolVersion, ZNProviderEffectiveCapacity(self.groupID), enabled, nil);
}

- (void)requestDonorRegionForSession:(NSString *)sessionToken
                         minimumBytes:(uint64_t)minimumBytes
                        preferredBytes:(uint64_t)preferredBytes
                            alignment:(uint64_t)alignment
                               purpose:(NSString *)purpose
                                 reply:(void (^)(BOOL, NSString *, NSString *, uint64_t, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSDictionary *session = nil;
    @synchronized (self) { session = self.sessions[sessionToken]; }
    if (!session || !owner.length || ![session[@"owner"] isEqualToString:owner]) {
        reply(NO, nil, nil, 0, @"Unknown Provider session or connection ownership mismatch.");
        return;
    }
    const uint64_t page = 4096;
    uint64_t limit = ZNProviderEffectiveCapacity(self.groupID);
    if (!minimumBytes || preferredBytes < minimumBytes || minimumBytes > limit ||
        alignment < page || alignment > ZNProviderMiB ||
        (alignment & (alignment - 1)) != 0 || !purpose.length || purpose.length > 96) {
        NSString *reason = @"Provider region request is invalid.";
        if (minimumBytes > limit) {
            NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:self.groupID];
            id autoValue = [shared objectForKey:@"ZN_RAM_DONOR_AUTO"];
            BOOL autoEnabled = autoValue ? [autoValue boolValue] : YES;
            uint64_t configuredPhysicalCeiling = ZNProviderConfiguredCapacity(shared);
            uint64_t processAvailable = os_proc_available_memory();
            uint64_t autoBudget = processAvailable > ZNProviderSystemReserve
                ? ((processAvailable - ZNProviderSystemReserve) / 2ull / ZNProviderMiB) * ZNProviderMiB
                : 0;
            reason = [NSString stringWithFormat:
                @"Requested minimum %llu bytes exceeds effective Provider capacity %llu bytes (configured/physical ceiling=%llu, Auto=%@, process-available=%llu, reserve=%llu, Auto budget=%llu).",
                minimumBytes, limit, configuredPhysicalCeiling,
                autoEnabled ? @"ON" : @"OFF", processAvailable,
                ZNProviderSystemReserve, autoBudget];
            NSLog(@"[ZN Donor Provider] Capacity request blocked: minimum=%llu preferred=%llu effective=%llu configuredPhysicalCeiling=%llu auto=%@ processAvailable=%llu reserve=%llu autoBudget=%llu.",
                  minimumBytes, preferredBytes, limit, configuredPhysicalCeiling,
                  autoEnabled ? @"ON" : @"OFF", processAvailable,
                  ZNProviderSystemReserve, autoBudget);
        } else {
            reason = [NSString stringWithFormat:
                @"Provider region request is invalid (minimum=%llu preferred=%llu alignment=%llu purposeLength=%lu).",
                minimumBytes, preferredBytes, alignment, (unsigned long)purpose.length];
        }
        reply(NO, nil, nil, 0, reason);
        return;
    }
    // A caller using UINT64_MAX asks for as much capacity as is currently
    // available, not the entire configured limit regardless of existing regions.
    // Subtract active (including quarantined) regions before choosing this region's
    // size. Never reclaim a quarantined mapping merely to satisfy a new request.
    uint64_t activeBytes = 0;
    NSMutableArray<NSDictionary *> *activeRegionDetails = [NSMutableArray array];
    @synchronized (self) {
        for (NSString *activeRegionID in self.regions) {
            NSDictionary *region = self.regions[activeRegionID];
            uint64_t regionSize = [region[@"size"] unsignedLongLongValue];
            activeBytes += regionSize;
            [activeRegionDetails addObject:@{
                @"regionID": activeRegionID,
                @"sizeBytes": @(regionSize),
                @"purpose": region[@"purpose"] ?: @"",
                @"lifecycleState": region[@"lifecycleState"] ?: @(-1),
                @"session": region[@"session"] ?: @""
            }];
        }
    }
    uint64_t availableQuota = activeBytes < limit ? limit - activeBytes : 0;
    uint64_t size = (MIN(preferredBytes, availableQuota) / alignment) * alignment;
    if (size < minimumBytes || size > availableQuota || size > SIZE_MAX) {
        NSLog(@"[ZN Donor Provider] Region quota unavailable: limit=%llu active=%llu available=%llu minimum=%llu preferred=%llu regions=%@",
              limit, activeBytes, availableQuota, minimumBytes, preferredBytes, activeRegionDetails);
        NSString *message = [NSString stringWithFormat:
            @"Provider region quota insufficient: limit=%llu active=%llu available=%llu minimum=%llu.",
            limit, activeBytes, availableQuota, minimumBytes];
        reply(NO, nil, nil, 0, message);
        return;
    }
    NSLog(@"[ZN Donor Provider] Region request capacity: limit=%llu active=%llu available=%llu granting=%llu regions=%@",
          limit, activeBytes, availableQuota, size, activeRegionDetails);

    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.groupID];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDonor/Regions" isDirectory:YES];
    NSError *directoryError = nil;
    if (!root || ![NSFileManager.defaultManager createDirectoryAtURL:directory
                                         withIntermediateDirectories:YES
                                                          attributes:@{NSFilePosixPermissions:@0700}
                                                               error:&directoryError]) {
        reply(NO, nil, nil, 0, directoryError.localizedDescription ?: @"Cannot create Provider region directory.");
        return;
    }
    NSString *regionID = NSUUID.UUID.UUIDString.lowercaseString;
    NSString *filename = [regionID stringByAppendingString:@".region"];
    int dirFD = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (dirFD < 0) { reply(NO, nil, nil, 0, @"Cannot open trusted Provider region directory."); return; }
    int fd = openat(dirFD, filename.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    int saved = errno;
    close(dirFD);
    if (fd < 0) { reply(NO, nil, nil, 0, [NSString stringWithFormat:@"Provider region create failed: %d", saved]); return; }
    if (ftruncate(fd, (off_t)size) != 0) {
        saved = errno; close(fd); unlink([[directory URLByAppendingPathComponent:filename].path fileSystemRepresentation]);
        reply(NO, nil, nil, 0, [NSString stringWithFormat:@"Provider region sizing failed: %d", saved]); return;
    }
    void *mapping = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mapping == MAP_FAILED) {
        saved = errno; close(fd); unlink([[directory URLByAppendingPathComponent:filename].path fileSystemRepresentation]);
        reply(NO, nil, nil, 0, [NSString stringWithFormat:@"Provider MAP_SHARED failed: %d", saved]); return;
    }
    NSString *path = [directory URLByAppendingPathComponent:filename].path;
    NSDictionary *record = @{@"session":sessionToken, @"owner":owner, @"path":path,
                              @"size":@(size), @"purpose":[purpose copy],
                              @"lifecycleState":@(ZNDonorRegionStateActive),
                              @"mapping":[NSValue valueWithPointer:mapping], @"fd":@(fd)};
    BOOL stored = NO;
    NSString *storeFailure = @"Provider capacity changed during region allocation.";
    @synchronized (self) {
        // Re-read Auto headroom while holding the same lock used to reserve the
        // region. The earlier estimate is only for sizing; it is not a reservation.
        // This closes the race where memory pressure changes during file creation
        // or two concurrent requests both observe the same free quota.
        limit = ZNProviderEffectiveCapacity(self.groupID);
        uint64_t activeBytes = 0;
        BOOL accountingOverflow = NO;
        for (NSDictionary *region in self.regions.allValues) {
            uint64_t regionSize = [region[@"size"] unsignedLongLongValue];
            if (regionSize > UINT64_MAX - activeBytes) {
                accountingOverflow = YES;
                break;
            }
            activeBytes += regionSize;
        }
        BOOL sessionStillOwned = self.sessions[sessionToken] &&
            [self.sessions[sessionToken][@"owner"] isEqualToString:owner];
        BOOL sizeStillValid = size > 0 && size <= SIZE_MAX &&
            size % alignment == 0 && size <= limit;
        BOOL quotaAvailable = !accountingOverflow && sizeStillValid &&
            !(activeBytes > limit - size);
        if (sessionStillOwned && quotaAvailable && !self.regions[regionID]) {
            self.regions[regionID] = record;
            stored = YES;
        } else if (!sessionStillOwned) {
            storeFailure = @"Provider session ended or changed ownership during region allocation.";
        } else if (accountingOverflow || !quotaAvailable) {
            storeFailure = [NSString stringWithFormat:
                @"Live Provider Auto quota rejected region: limit=%llu active=%llu requested=%llu alignment=%llu.",
                limit, activeBytes, size, alignment];
        }
    }
    if (!stored) {
        [self cleanupRecord:record];
        reply(NO, nil, nil, 0, storeFailure);
        return;
    }
    NSString *relativePath = [NSString stringWithFormat:@"Library/StrataDonor/Regions/%@", filename];
    reply(YES, regionID, relativePath, size, nil);
}

- (void)confirmDonorRegionMappedForSession:(NSString *)sessionToken
                                  regionID:(NSString *)regionID
                           guestMappedBytes:(uint64_t)guestMappedBytes
                                      reply:(void (^)(BOOL, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    BOOL accepted = NO;
    @synchronized (self) {
        NSDictionary *session = self.sessions[sessionToken];
        NSDictionary *record = self.regions[regionID];
        if (session && record && owner.length &&
            [session[@"owner"] isEqualToString:owner] &&
            [record[@"owner"] isEqualToString:owner] &&
            [record[@"session"] isEqualToString:sessionToken] &&
            [record[@"size"] unsignedLongLongValue] == guestMappedBytes) {
            NSMutableDictionary *updated = [record mutableCopy];
            updated[@"mapped"] = @YES;
            updated[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
                (ZNDonorRegionState)[record[@"lifecycleState"] integerValue],
                ZNDonorRegionEventMapAcknowledged, 0));
            self.regions[regionID] = updated;
            accepted = YES;
        }
    }
    reply(accepted, accepted ? nil : @"Provider map acknowledgement rejected.");
}

- (void)releaseDonorRegionForSession:(NSString *)sessionToken
                            regionID:(NSString *)regionID
                   guestUnmapConfirmed:(BOOL)guestUnmapConfirmed
                                 reply:(void (^)(BOOL, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSDictionary *record = nil;
    @synchronized (self) {
        NSDictionary *candidate = self.regions[regionID];
        if (candidate && guestUnmapConfirmed &&
            [candidate[@"session"] isEqualToString:sessionToken] &&
            [candidate[@"owner"] isEqualToString:owner]) {
            NSMutableDictionary *safeRecord = [candidate mutableCopy];
            ZNDonorRegionState state = ZNDonorRegionLifecycleApply(
                (ZNDonorRegionState)[candidate[@"lifecycleState"] integerValue],
                ZNDonorRegionEventGuestUnmapAcknowledged, 0);
            if (ZNDonorRegionMayRelease(state)) {
                safeRecord[@"lifecycleState"] = @(state);
                record = safeRecord;
                [self.regions removeObjectForKey:regionID];
            }
        }
    }
    if (!record) {
        reply(NO, @"Unknown Provider region, wrong session, or Guest unmap was not confirmed.");
        return;
    }
    [self cleanupRecord:record];
    reply(YES, nil);
}

- (void)closeDonorSession:(NSString *)sessionToken reply:(void (^)(BOOL, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    BOOL closed = NO;
    @synchronized (self) {
        NSDictionary *session = self.sessions[sessionToken];
        if (session && [session[@"owner"] isEqualToString:owner]) {
            BOOL hasRegions = NO;
            for (NSDictionary *region in self.regions.allValues) {
                if ([region[@"session"] isEqualToString:sessionToken]) { hasRegions = YES; break; }
            }
            if (!hasRegions) {
                [self.sessions removeObjectForKey:sessionToken];
                closed = YES;
            }
        }
    }
    reply(closed, closed ? nil : @"Release every Provider region before closing its session.");
}

- (void)cleanupRecord:(NSDictionary *)record {
    void *mapping = [record[@"mapping"] pointerValue];
    size_t size = [record[@"size"] unsignedLongLongValue];
    int fd = [record[@"fd"] intValue];
    NSString *path = record[@"path"];
    if (mapping && mapping != MAP_FAILED) munmap(mapping, size);
    if (fd >= 0) close(fd);
    if (path.length) unlink(path.fileSystemRepresentation);
}

- (void)cleanupResourcesForConnectionKey:(NSString *)key {
    if (!key.length) return;
    // XPC invalidation is not evidence that the Guest unmapped its mmap.
    // Retain every backing fd/mapping/file and quarantine its ownership record.
    // A later explicit Guest unmap acknowledgement or independently verified
    // exact-process exit is required before any release path may reclaim it.
    @synchronized (self) {
        for (NSString *token in [self.sessions.allKeys copy]) {
            if (![self.sessions[token][@"owner"] isEqualToString:key]) continue;
            BOOL hasRegions = NO;
            for (NSString *regionID in self.regions.allKeys) {
                NSDictionary *region = self.regions[regionID];
                if (![region[@"session"] isEqualToString:token]) continue;
                hasRegions = YES;
                NSMutableDictionary *orphan = [region mutableCopy];
                orphan[@"lifecycleState"] = @(ZNDonorRegionLifecycleApply(
                    (ZNDonorRegionState)[region[@"lifecycleState"] integerValue],
                    ZNDonorRegionEventDisconnected, 0));
                self.regions[regionID] = orphan;
            }
            if (!hasRegions) [self.sessions removeObjectForKey:token];
        }
    }
}
@end

static NSXPCListener *znProviderListener = nil;
static ZNDonorProviderService *znProviderService = nil;
static NSXPCConnection *znProviderRendezvousConnection = nil;
static dispatch_source_t znProviderHeartbeatTimer = nil;

static void ZNWriteDonorProviderDiagnostic(NSString *status, NSString *message,
                                           NSString *sessionID, int32_t libraryPID) {
    NSString *groupID = [LCSharedUtils appGroupID];
    NSURL *root = groupID.length ? [NSFileManager.defaultManager
        containerURLForSecurityApplicationGroupIdentifier:groupID] : nil;
    if (!root) return;
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:groupID];
    id diagnosticsEnabled = [shared objectForKey:@"ZN_RAM_DONOR_DIAGNOSTICS_ENABLED"];
    if (diagnosticsEnabled && ![diagnosticsEnabled boolValue]) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics"
                                             isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory
                           withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableDictionary *report = [@{
        @"schemaVersion": @1,
        @"testName": @"ZN RAM Donor SideStore Provider",
        @"timestamp": @(NSDate.date.timeIntervalSince1970),
        @"pid": @(getpid()),
        @"status": status ?: @"UNKNOWN",
        @"libraryPID": @(libraryPID),
        @"providerListenerReady": @(znProviderListener.endpoint != nil),
        @"providerLimitBytes": @(ZNProviderEffectiveCapacity(groupID)),
        @"sessionIDPresent": @(sessionID.length > 0)
    } mutableCopy];
    if (message.length) report[@"message"] = message;
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToURL:[directory URLByAppendingPathComponent:@"donor-provider-status.json"]
                       options:NSDataWritingAtomic error:nil];
    NSLog(@"[ZN Donor Provider] %@", report);
}

void ZNStartDonorProviderFromAppInfo(NSDictionary *appInfo) {
    if (![appInfo[@"selected"] isEqualToString:@"builtinSideStore"]) return;
    if (![appInfo[@"znDonorProviderEnabled"] boolValue]) {
        ZNWriteDonorProviderDiagnostic(@"PROVIDER_DISABLED",
                                       @"Built-in SideStore launch did not opt in to the RAM Donor Provider.",
                                       nil, 0);
        return;
    }

    NSXPCListenerEndpoint *rendezvousEndpoint = appInfo[@"znDonorRendezvousEndpoint"];
    NSString *sessionID = appInfo[@"znDonorProviderSessionID"];
    NSString *nonce = appInfo[@"znDonorProviderNonce"];
    NSString *groupID = [LCSharedUtils appGroupID];
    if (!rendezvousEndpoint || !sessionID.length || !nonce.length || !groupID.length) {
        ZNWriteDonorProviderDiagnostic(@"BOOTSTRAP_MISSING", @"Rendezvous endpoint, session ID, nonce, or App Group is missing.", sessionID, 0);
        return;
    }

    znProviderService = [[ZNDonorProviderService alloc] initWithGroupID:groupID expectedClientPID:0];
    znProviderListener = [NSXPCListener anonymousListener];
    znProviderListener.delegate = znProviderService;
    [znProviderListener resume];
    if (!znProviderListener.endpoint) {
        ZNWriteDonorProviderDiagnostic(@"PROVIDER_LISTENER_FAILED",
                                       @"SideStore could not publish its anonymous Provider endpoint.",
                                       sessionID, 0);
        [znProviderListener invalidate];
        znProviderListener = nil;
        znProviderService = nil;
        return;
    }

    znProviderRendezvousConnection = [[NSXPCConnection alloc] initWithListenerEndpoint:rendezvousEndpoint];
    NSXPCInterface *rendezvousInterface =
        [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorProviderRendezvous)];
    [rendezvousInterface setClasses:[NSSet setWithObject:NSXPCListenerEndpoint.class]
                         forSelector:@selector(registerProviderEndpoint:protocolVersion:sessionID:nonce:reply:)
                       argumentIndex:0
                             ofReply:NO];
    znProviderRendezvousConnection.remoteObjectInterface = rendezvousInterface;
    [znProviderRendezvousConnection resume];
    ZNWriteDonorProviderDiagnostic(@"RENDEZVOUS_CONNECTING", nil, sessionID, 0);

    id<ZNDonorProviderRendezvous> rendezvous =
        [znProviderRendezvousConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            ZNWriteDonorProviderDiagnostic(@"RENDEZVOUS_XPC_ERROR",
                                           error.localizedDescription ?: @"Rendezvous XPC connection failed.",
                                           sessionID, 0);
        }];
    [rendezvous registerProviderEndpoint:znProviderListener.endpoint
                         protocolVersion:ZNDonorProviderProtocolVersion
                               sessionID:sessionID
                                   nonce:nonce
                                   reply:^(BOOL accepted, NSString *errorMessage, int32_t libraryPID) {
        if (!accepted || libraryPID <= 0) {
            ZNWriteDonorProviderDiagnostic(@"RENDEZVOUS_REJECTED",
                                           errorMessage ?: @"Library rejected Provider registration or returned an invalid host PID.",
                                           sessionID, libraryPID);
            [znProviderListener invalidate];
            znProviderListener = nil;
            znProviderService = nil;
        } else {
            // The Library returns its PID over the authenticated, nonce-validated
            // rendezvous connection. Avoid reading processIdentifier before the
            // outgoing XPC connection is ready.
            znProviderService.expectedClientPID = libraryPID;
            ZNWriteDonorProviderDiagnostic(@"REGISTERED_WITH_LIBRARY", nil, sessionID, libraryPID);
            if (znProviderHeartbeatTimer) {
                dispatch_source_cancel(znProviderHeartbeatTimer);
                znProviderHeartbeatTimer = nil;
            }
            znProviderHeartbeatTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                                dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
            dispatch_source_set_timer(znProviderHeartbeatTimer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                                      5 * NSEC_PER_SEC, NSEC_PER_SEC);
            dispatch_source_set_event_handler(znProviderHeartbeatTimer, ^{
                ZNWriteDonorProviderDiagnostic(@"REGISTERED_WITH_LIBRARY", nil, sessionID, libraryPID);
            });
            dispatch_resume(znProviderHeartbeatTimer);
        }
        [znProviderRendezvousConnection invalidate];
        znProviderRendezvousConnection = nil;
    }];
}
