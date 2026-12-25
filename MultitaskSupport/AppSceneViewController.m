//
//  AppSceneView.m
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "AppSceneViewController.h"
#import "StrataGuestAcknowledgement.h"
#import "../LiveContainer/StrataRuntimePath.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "PiPManager.h"
#import "Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "../LiveProcess/StrataRAMDonorTest.h"
#import "../SideStoreSupport/XPCServer.h"
#import "../Shared/ZNDonorRegionLifecycle.h"
#import "ZNDonorManager.h"
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <errno.h>
#import <objc/runtime.h>

static const void *ZNHostBridgeConnectionIdentityKey = &ZNHostBridgeConnectionIdentityKey;
static NSString *ZNHostBridgeConnectionKey(NSXPCConnection *connection) {
    if (!connection) return @"";
    @synchronized (connection) {
        NSString *identity = objc_getAssociatedObject(connection, ZNHostBridgeConnectionIdentityKey);
        if (!identity.length) {
            identity = NSUUID.UUID.UUIDString.lowercaseString;
            objc_setAssociatedObject(connection, ZNHostBridgeConnectionIdentityKey, identity, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        return identity;
    }
}
static NSString *ZNDonorCurrentProcessGenerationID(void) {
    static NSString *generationID;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ generationID = NSUUID.UUID.UUIDString.lowercaseString; });
    return generationID;
}
static const uint64_t ZNDonorMiB = 1024ull * 1024ull;
static const uint64_t ZNSharedStageMaximumBytes = 64ull * ZNDonorMiB;

static dispatch_source_t ZNDonorRuntimeStatusHeartbeatTimer;
static NSMutableDictionary *ZNDonorRuntimeStatusHeartbeatReport;
static NSURL *ZNDonorRuntimeStatusHeartbeatURL;

static void ZNWriteDonorRuntimeStatusHeartbeat(void) {
    @synchronized ([LCSharedUtils class]) {
        if (!ZNDonorRuntimeStatusHeartbeatReport || !ZNDonorRuntimeStatusHeartbeatURL) return;
        NSMutableDictionary *heartbeat = [ZNDonorRuntimeStatusHeartbeatReport mutableCopy];
        heartbeat[@"timestamp"] = @(NSDate.date.timeIntervalSince1970);
        NSData *data = [NSJSONSerialization dataWithJSONObject:heartbeat
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:nil];
        if (data) {
            [data writeToURL:ZNDonorRuntimeStatusHeartbeatURL
                     options:NSDataWritingAtomic
                       error:nil];
        }
    }
}

static void ZNWriteDonorRuntimeStatus(NSString *guestBundleID,
                                      NSString *status,
                                      BOOL hostListenerReady,
                                      BOOL guestSessionEstablished,
                                      BOOL regionMapped,
                                      uint64_t mappedBytes,
                                      NSString *errorMessage) {
    NSString *groupID = [LCSharedUtils appGroupID];
    NSURL *root = groupID.length
        ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID]
        : nil;
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:&directoryError]) return;
    // A Provider MAP_ACK proves only that the Guest reported a mapping of the
    // granted region. It does not independently prove that the mapping backs
    // the real heap or that the Guest allocator returns pointers from it.
    BOOL guestHeapBackingMapAcknowledged = [status isEqualToString:@"GUEST_HEAP_BACKING_MAPPED"];
    BOOL guestHeapBackingVerified = NO; // Requires matching Guest allocator-hook evidence.
    NSMutableDictionary *report = [@{
        @"schemaVersion": @2,
        @"testName": @"ZN RAM Donor Runtime Status",
        @"timestamp": @(NSDate.date.timeIntervalSince1970),
        @"hostPID": @(getpid()),
        @"guestBundleID": guestBundleID ?: @"",
        @"status": guestHeapBackingMapAcknowledged ? @"GUEST_HEAP_BACKING_MAP_ACKNOWLEDGED" : (status ?: @"UNKNOWN"),
        @"mapAcknowledgementStatus": status ?: @"UNKNOWN",
        @"hostListenerReady": @(hostListenerReady),
        @"guestSessionEstablished": @(guestSessionEstablished),
        @"regionMapped": @(regionMapped),
        @"mappedBytes": @(mappedBytes),
        @"guestHeapBackingMapAcknowledged": @(guestHeapBackingMapAcknowledged),
        @"guestHeapBackingClaimedBytes": @(guestHeapBackingMapAcknowledged ? mappedBytes : 0),
        @"guestHeapBackingAttached": @(guestHeapBackingVerified),
        @"guestHeapBackingBytes": @(guestHeapBackingVerified ? mappedBytes : 0),
        @"guestAllocatedBytes": @0,
        @"guestAllocationTelemetryAvailable": @NO,
        @"guestHeapBackingEvidence": guestHeapBackingVerified ? @"GUEST_ALLOCATOR_HOOKS" : (guestHeapBackingMapAcknowledged ? @"MAP_ACK_ONLY_UNVERIFIED" : @"NO_MAP_ACKNOWLEDGEMENT"),
        @"note": guestHeapBackingMapAcknowledged
            ? @"The Guest acknowledged MAP_SHARED mapping of the requested heap-backing region. Real heap ownership and allocator use are not independently verified."
            : @"Host/bridge lifecycle only. A mapped region is not proof of guest heap allocation use."
    } mutableCopy];
    if (errorMessage.length) report[@"lastError"] = errorMessage;
    NSURL *statusURL = [directory URLByAppendingPathComponent:@"donor-runtime-status.json"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToURL:statusURL options:NSDataWritingAtomic error:nil];

    // The HUD considers runtime status stale after 35 seconds. Keep a verified
    // mapped state fresh while the mapping is active, and stop refreshing as soon
    // as the Host reports an unmap, release, disconnect, or disabled state.
    @synchronized ([LCSharedUtils class]) {
        if (regionMapped) {
            ZNDonorRuntimeStatusHeartbeatReport = [report mutableCopy];
            ZNDonorRuntimeStatusHeartbeatURL = statusURL;
            if (!ZNDonorRuntimeStatusHeartbeatTimer) {
                ZNDonorRuntimeStatusHeartbeatTimer =
                    dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
                dispatch_source_set_timer(ZNDonorRuntimeStatusHeartbeatTimer,
                                          dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                                          5 * NSEC_PER_SEC,
                                          NSEC_PER_SEC);
                dispatch_source_set_event_handler(ZNDonorRuntimeStatusHeartbeatTimer, ^{
                    ZNWriteDonorRuntimeStatusHeartbeat();
                });
                dispatch_resume(ZNDonorRuntimeStatusHeartbeatTimer);
            }
        } else {
            ZNDonorRuntimeStatusHeartbeatReport = nil;
            ZNDonorRuntimeStatusHeartbeatURL = nil;
            if (ZNDonorRuntimeStatusHeartbeatTimer) {
                dispatch_source_cancel(ZNDonorRuntimeStatusHeartbeatTimer);
                ZNDonorRuntimeStatusHeartbeatTimer = nil;
            }
        }
    }
}

static NSString *ZNNormalizedDonorBundleID(NSString *bundleID) {
    NSString *normalized = [[bundleID stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if ([normalized hasSuffix:@".app"]) {
        normalized = [normalized substringToIndex:normalized.length - 4];
    }
    return normalized;
}

static BOOL ZNDonorPreferenceEnabledForBundleID(NSDictionary<NSString *, NSNumber *> *settings,
                                                NSString *bundleID) {
    if (!settings.count || !bundleID.length) return NO;
    NSNumber *exactValue = settings[bundleID];
    if (exactValue) return exactValue.boolValue;
    NSString *normalizedBundleID = ZNNormalizedDonorBundleID(bundleID);
    if (!normalizedBundleID.length) return NO;
    for (id key in settings) {
        if (![key isKindOfClass:NSString.class]) continue;
        if ([ZNNormalizedDonorBundleID((NSString *)key) isEqualToString:normalizedBundleID]) {
            return [settings[key] respondsToSelector:@selector(boolValue)] && [settings[key] boolValue];
        }
    }
    return NO;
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

@interface ZNRAMDonorHost : NSObject <NSXPCListenerDelegate, ZNDonorGuestBridgeV1>
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *sharedStages;
@property(nonatomic, copy) NSString *expectedGuestBundleID;
@property(nonatomic, copy) NSString *sceneOwnerID;
@property(nonatomic, copy) NSString *processGenerationID;
@property(atomic) int32_t expectedGuestPID;
- (instancetype)initWithExpectedGuestBundleID:(NSString *)bundleID;
- (void)cleanupAllSharedStages;
- (void)cleanupSharedStagesForConnectionKey:(NSString *)connectionKey;
- (void)cleanupRecord:(NSDictionary *)record;
- (void)cleanupDonorResourcesForConnectionKey:(NSString *)connectionKey;
@end

@implementation ZNRAMDonorHost
- (instancetype)init {
    self = [super init];
    if (self) {
        _sharedStages = [NSMutableDictionary dictionary];
        _sceneOwnerID = NSUUID.UUID.UUIDString.lowercaseString;
        _processGenerationID = ZNDonorCurrentProcessGenerationID();
        [[ZNDonorManager sharedManager] configureWithAppGroupID:[LCSharedUtils appGroupID]];
    }
    return self;
}
- (instancetype)initWithExpectedGuestBundleID:(NSString *)bundleID {
    self = [self init];
    if (self) _expectedGuestBundleID = [bundleID copy];
    return self;
}
- (void)setExpectedGuestPID:(int32_t)expectedGuestPID {
    _expectedGuestPID = expectedGuestPID;
    if (expectedGuestPID > 0 && self.expectedGuestBundleID.length) {
        [[ZNDonorManager sharedManager] registerSceneOwnerID:self.sceneOwnerID
                                               guestBundleID:self.expectedGuestBundleID
                                                    guestPID:expectedGuestPID
                                        processGenerationID:self.processGenerationID];
    }
}
- (NSString *)currentConnectionKey {
    return ZNHostBridgeConnectionKey([NSXPCConnection currentConnection]);
}
- (void)cleanupDonorResourcesForConnectionKey:(NSString *)connectionKey {
    if (!connectionKey.length) return;
    NSUInteger orphanedCount = [[ZNDonorManager sharedManager]
        markConnectionDisconnected:connectionKey sceneOwnerID:self.sceneOwnerID];
    // XPC invalidation is not proof that the Guest unmapped its MAP_SHARED region.
    // The Manager quarantines only this scene + connection's records.
    if (orphanedCount) ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"GUEST_DISCONNECTED_REGION_QUARANTINED", YES, NO, NO, 0, nil);
}
- (NSXPCConnection *)providerConnectionForCurrentGuest {
    NSString *owner = [self currentConnectionKey];
    if (!owner.length) return nil;
    return [[ZNDonorManager sharedManager] providerConnectionForSceneOwnerID:self.sceneOwnerID
                                                          connectionOwnerID:owner];
}
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)newConnection {
    (void)listener;
    // Bind this scene-scoped Guest Bridge to the PID obtained from the
    // Extension launch/JIT acknowledgement before accepting Guest RPCs.
    int32_t expectedPID = self.expectedGuestPID;
    if (expectedPID <= 0 || newConnection.processIdentifier != expectedPID) {
        [newConnection invalidate];
        return NO;
    }
    [[ZNDonorManager sharedManager] registerConnectionOwnerID:ZNHostBridgeConnectionKey(newConnection)
                                               sceneOwnerID:self.sceneOwnerID
                                                    guestPID:expectedPID];
    newConnection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorGuestBridgeV1)];
    newConnection.exportedObject = self;
    __weak typeof(self) weakSelf = self;
    // Match RPC ownership keys exactly so invalidation cleanup finds only
    // the resources owned by this authenticated Guest connection.
    NSString *connectionKey = ZNHostBridgeConnectionKey(newConnection);
    newConnection.invalidationHandler = ^{
        // A peer may release only its own diagnostic stages and donor regions.
        [weakSelf cleanupSharedStagesForConnectionKey:connectionKey];
        [weakSelf cleanupDonorResourcesForConnectionKey:connectionKey];
    };
    [newConnection resume];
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
    if (!owner.length || !self.expectedGuestBundleID.length ||
        ![guestBundleID isEqualToString:self.expectedGuestBundleID]) {
        reply(NO, nil, 0, 0, nil, @"Guest identity does not match the app selected by the Library scene.");
        return;
    }
    if (protocolVersion != ZNDonorGuestBridgeProtocolVersion) {
        reply(NO, nil, ZNDonorGuestBridgeProtocolVersion, 0, nil, @"Unsupported Guest Bridge protocol version.");
        return;
    }
    NSXPCListenerEndpoint *providerEndpoint = ZNGetDonorProviderEndpoint();
    if (!providerEndpoint) {
        ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"PROVIDER_UNAVAILABLE",
                                  YES, NO, NO, 0,
                                  @"Start the built-in SideStore session through Refresh All before launching a Donor-enabled guest.");
        reply(NO, nil, ZNDonorGuestBridgeProtocolVersion, 0, nil, @"SideStore RAM Donor Provider is unavailable. Start the built-in SideStore session first.");
        return;
    }
    NSXPCConnection *providerConnection = [[NSXPCConnection alloc] initWithListenerEndpoint:providerEndpoint];
    providerConnection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorProviderV1)];
    ZNDonorManager *manager = [ZNDonorManager sharedManager];
    NSString *sceneOwnerID = self.sceneOwnerID;
    __weak typeof(self) weakSelf = self;
    __weak NSXPCConnection *weakProviderConnection = providerConnection;
    providerConnection.invalidationHandler = ^{
        NSXPCConnection *invalidatedConnection = weakProviderConnection;
        if (!invalidatedConnection) return;
        BOOL providerWasActive = [manager providerConnectionForSceneOwnerID:sceneOwnerID
                                                          connectionOwnerID:owner] == invalidatedConnection;
        if (providerWasActive) {
            [manager markProviderConnectionInvalidatedForSceneOwnerID:sceneOwnerID
                                                   connectionOwnerID:owner];
            if (weakSelf) ZNWriteDonorRuntimeStatus(weakSelf.expectedGuestBundleID, @"PROVIDER_DISCONNECTED", YES, NO, NO, 0, @"SideStore Provider XPC connection ended; owned regions are quarantined.");
        }
    };
    // Reserve this exact scene + authenticated Guest connection before issuing
    // the upstream request; a second Guest cannot reuse its connection slot.
    if (![manager setProviderConnection:providerConnection sceneOwnerID:sceneOwnerID
                    connectionOwnerID:owner]) {
        reply(NO, nil, ZNDonorGuestBridgeProtocolVersion, 0, nil, @"This Guest connection already owns a Donor session.");
        return;
    }
    [providerConnection resume];
    __block BOOL didReply = NO;
    void (^finishReply)(BOOL, NSString *, NSUInteger, uint64_t, NSArray<NSString *> *, NSString *) =
    ^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maximumBytes, NSArray<NSString *> *features, NSString *errorMessage) {
        @synchronized (providerConnection) {
            if (didReply) return;
            didReply = YES;
        }
        if (!accepted || !token.length) {
            NSString *failure = errorMessage ?: @"SideStore Provider rejected the session.";
            ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"PROVIDER_SESSION_FAILED",
                                      YES, NO, NO, 0, failure);
            [manager removeProviderConnectionForSceneOwnerID:sceneOwnerID
                                           connectionOwnerID:owner
                                                 invalidate:YES];
            reply(NO, nil, version, 0, nil, failure);
            return;
        }
        ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"GUEST_SESSION_ESTABLISHED", YES, YES, NO, 0, nil);
        reply(YES, token, version, maximumBytes, features, nil);
    };
    id<ZNDonorProviderV1> provider = [providerConnection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        finishReply(NO, nil, ZNDonorGuestBridgeProtocolVersion, 0, nil,
                    error.localizedDescription ?: @"SideStore Provider connection failed.");
    }];
    [provider openDonorSessionForGuestBundleID:guestBundleID
                               protocolVersion:protocolVersion
                            requestedFeatures:requestedFeatures
                                        reply:^(BOOL accepted, NSString *token, NSUInteger version, uint64_t maximumBytes, NSArray<NSString *> *features, NSString *errorMessage) {
        finishReply(accepted, token, version, maximumBytes, features, errorMessage);
    }];
}
- (void)requestDonorRegionForSession:(NSString *)sessionToken
                         minimumBytes:(uint64_t)minimumBytes
                        preferredBytes:(uint64_t)preferredBytes
                            alignment:(uint64_t)alignment
                               purpose:(NSString *)purpose
                                 reply:(void (^)(BOOL, NSString *, NSString *, uint64_t, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSXPCConnection *connection = [self providerConnectionForCurrentGuest];
    if (!connection) { reply(NO, nil, nil, 0, @"SideStore Provider session is not connected."); return; }
    id<ZNDonorProviderV1> provider = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        reply(NO, nil, nil, 0, error.localizedDescription ?: @"SideStore Provider disconnected.");
    }];
    [provider requestDonorRegionForSession:sessionToken minimumBytes:minimumBytes
                            preferredBytes:preferredBytes alignment:alignment purpose:purpose
                                     reply:^(BOOL accepted, NSString *regionID, NSString *relativePath, uint64_t size, NSString *errorMessage) {
        if (!accepted) { reply(NO, nil, nil, 0, errorMessage); return; }
        NSUUID *regionUUID = [[NSUUID alloc] initWithUUIDString:regionID ?: @""];
        NSString *prefix = @"Library/StrataDonor/Regions/";
        NSString *filename = [relativePath hasPrefix:prefix] ? [relativePath substringFromIndex:prefix.length] : @"";
        if (!regionUUID || ![filename isEqualToString:[regionID stringByAppendingString:@".region"]]) {
            // The Provider is trusted, but reject malformed paths before exposing
            // them to the Guest. The Guest has not mapped this region yet.
            [provider releaseDonorRegionForSession:sessionToken regionID:regionID
                                 guestUnmapConfirmed:YES reply:^(BOOL released, NSString *cleanupError) {
                (void)released; (void)cleanupError;
            }];
            reply(NO, nil, nil, 0, @"Provider returned an invalid App Group region path.");
            return;
        }
        NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
        NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDonor/Regions" isDirectory:YES];
        NSString *absolutePath = [[directory URLByAppendingPathComponent:filename] path];
        if (!root || !absolutePath.length) {
            [provider releaseDonorRegionForSession:sessionToken regionID:regionID
                                 guestUnmapConfirmed:YES reply:^(BOOL released, NSString *cleanupError) {
                (void)released; (void)cleanupError;
            }];
            reply(NO, nil, nil, 0, @"Library cannot resolve the Provider App Group region path.");
            return;
        }
        BOOL stored = [[ZNDonorManager sharedManager]
            upsertRegionRecord:@{@"regionID":regionID, @"path":absolutePath,
                                 @"size":@(size), @"purpose":[purpose copy] ?: @""}
                 sceneOwnerID:self.sceneOwnerID
            connectionOwnerID:owner
                 sessionToken:sessionToken
                guestBundleID:self.expectedGuestBundleID
                     guestPID:self.expectedGuestPID
         processGenerationID:self.processGenerationID];
        if (!stored) {
            [provider releaseDonorRegionForSession:sessionToken regionID:regionID
                                 guestUnmapConfirmed:YES reply:^(BOOL released, NSString *cleanupError) {
                (void)released; (void)cleanupError;
            }];
            reply(NO, nil, nil, 0, @"Donor Manager rejected a region with mismatched scene or Guest ownership.");
            return;
        }
        ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"REGION_CREATED_WAITING_FOR_MAP_ACK", YES, YES, NO, 0, nil);
        reply(YES, regionID, relativePath, size, nil);
    }];
}
- (void)confirmDonorRegionMappedForSession:(NSString *)sessionToken
                                  regionID:(NSString *)regionID
                           guestMappedBytes:(uint64_t)guestMappedBytes
                                      reply:(void (^)(BOOL, NSString *))reply {
    // Capture the authenticated caller identity before the asynchronous Provider RPC.
    // NSXPCConnection.currentConnection is not guaranteed on the reply queue.
    NSString *owner = [self currentConnectionKey];
    if (!owner.length) { reply(NO, @"Guest connection identity is unavailable."); return; }
    NSXPCConnection *connection = [self providerConnectionForCurrentGuest];
    if (!connection) { reply(NO, @"SideStore Provider session is not connected."); return; }
    id<ZNDonorProviderV1> provider = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        reply(NO, error.localizedDescription ?: @"SideStore Provider disconnected.");
    }];
    [provider confirmDonorRegionMappedForSession:sessionToken regionID:regionID
                                  guestMappedBytes:guestMappedBytes
                                             reply:^(BOOL accepted, NSString *errorMessage) {
        NSDictionary *record = [[ZNDonorManager sharedManager]
            regionRecordForID:regionID sceneOwnerID:self.sceneOwnerID
            connectionOwnerID:owner];
        BOOL recordMatchesSession = [record[@"sessionToken"] isEqualToString:sessionToken];
        if (accepted && recordMatchesSession) {
            [[ZNDonorManager sharedManager] applyLifecycleEvent:ZNDonorRegionEventMapAcknowledged
                regionID:regionID sceneOwnerID:self.sceneOwnerID
                connectionOwnerID:owner exactProcessExitProof:NO];
            // NxNative requests its current Auto capacity on the first guest
            // SetHeapSize. The Provider may return less if pressure changes between
            // session open and region allocation; verify the acknowledged size
            // against the actual region record rather than a fixed 512/768 MiB value.
            BOOL heapBacking = guestMappedBytes > 0 &&
                guestMappedBytes % ZNDonorMiB == 0 &&
                guestMappedBytes == [record[@"size"] unsignedLongLongValue] &&
                [record[@"purpose"] isEqualToString:@"nxnative-guest-heap-backing-auto"];
            ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID,
                                      heapBacking ? @"GUEST_HEAP_BACKING_MAPPED" : @"GUEST_REGION_MAPPED",
                                      YES, YES, YES, guestMappedBytes, nil);
        } else {
            ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"MAP_ACK_REJECTED",
                                      YES, YES, NO, 0, errorMessage ?: @"Provider map acknowledgement rejected or Manager ownership mismatch.");
        }
        reply(accepted && recordMatchesSession, errorMessage);
    }];
}
- (void)releaseDonorRegionForSession:(NSString *)sessionToken
                            regionID:(NSString *)regionID
                   guestUnmapConfirmed:(BOOL)guestUnmapConfirmed
                                 reply:(void (^)(BOOL, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSDictionary *ownedRegion = [[ZNDonorManager sharedManager]
        regionRecordForID:regionID sceneOwnerID:self.sceneOwnerID connectionOwnerID:owner];
    if (!ownedRegion || ![ownedRegion[@"sessionToken"] isEqualToString:sessionToken]) {
        reply(NO, @"Region ownership does not match this Guest scene and session.");
        return;
    }
    NSXPCConnection *connection = [self providerConnectionForCurrentGuest];
    if (!connection) { reply(NO, @"SideStore Provider session is not connected."); return; }
    id<ZNDonorProviderV1> provider = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        reply(NO, error.localizedDescription ?: @"SideStore Provider disconnected.");
    }];
    [provider releaseDonorRegionForSession:sessionToken regionID:regionID
                         guestUnmapConfirmed:guestUnmapConfirmed
                                      reply:^(BOOL released, NSString *errorMessage) {
        if (released && guestUnmapConfirmed) {
            ZNDonorManager *manager = [ZNDonorManager sharedManager];
            [manager applyLifecycleEvent:ZNDonorRegionEventGuestUnmapAcknowledged
                regionID:regionID sceneOwnerID:self.sceneOwnerID
                connectionOwnerID:owner exactProcessExitProof:NO];
            [manager completeReleaseForRegionID:regionID
                sceneOwnerID:self.sceneOwnerID connectionOwnerID:owner];
        }
        if (released) ZNWriteDonorRuntimeStatus(self.expectedGuestBundleID, @"GUEST_REGION_RELEASED", YES, YES, NO, 0, nil);
        reply(released, errorMessage);
    }];
}
- (void)closeDonorSession:(NSString *)sessionToken
                    reply:(void (^)(BOOL, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSXPCConnection *connection = [self providerConnectionForCurrentGuest];
    if (!connection) { reply(NO, @"SideStore Provider session is not connected."); return; }
    id<ZNDonorProviderV1> provider = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        reply(NO, error.localizedDescription ?: @"SideStore Provider disconnected.");
    }];
    [provider closeDonorSession:sessionToken reply:^(BOOL closed, NSString *errorMessage) {
        if (closed) {
            [[ZNDonorManager sharedManager] removeProviderConnectionForSceneOwnerID:self.sceneOwnerID
                connectionOwnerID:owner invalidate:YES];
        }
        reply(closed, errorMessage);
    }];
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
- (void)cleanupExpiredSharedStage:(NSString *)stageToken expectedRecord:(NSDictionary *)expectedRecord {
    NSDictionary *record = nil;
    @synchronized (self) {
        NSDictionary *current = self.sharedStages[stageToken];
        // A delayed timeout from an earlier stage must never remove a newer
        // stage that happens to reuse the same caller-supplied UUID.
        if (current && current == expectedRecord) {
            record = current;
            [self.sharedStages removeObjectForKey:stageToken];
        }
    }
    if (record) [self cleanupRecord:record];
}
- (void)cleanupSharedStagesForConnectionKey:(NSString *)connectionKey {
    if (!connectionKey.length) return;
    NSMutableArray<NSDictionary *> *records = [NSMutableArray array];
    @synchronized (self) {
        for (NSString *token in [self.sharedStages.allKeys copy]) {
            NSDictionary *record = self.sharedStages[token];
            if ([record[@"owner"] isEqualToString:connectionKey]) {
                [records addObject:record];
                [self.sharedStages removeObjectForKey:token];
            }
        }
    }
    for (NSDictionary *record in records) [self cleanupRecord:record];
}
- (void)cleanupAllSharedStages {
    NSArray<NSDictionary *> *records = nil;
    @synchronized (self) {
        records = self.sharedStages.allValues;
        [self.sharedStages removeAllObjects];
    }
    for (NSDictionary *record in records) [self cleanupRecord:record];
    // The process-lifetime Manager interrupts only this immutable scene owner.
    // It retains region metadata and quarantines uncertain mappings.
    [[ZNDonorManager sharedManager] interruptSceneOwnerID:self.sceneOwnerID];
}
- (void)prepareSharedMemoryStage:(NSString *)stageToken sizeMB:(NSUInteger)sizeMB
                           reply:(void (^)(BOOL, uint64_t, uint64_t, uint64_t, NSString *))reply {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:stageToken ?: @""];
    if (!uuid || ![@[@16, @32, @64] containsObject:@(sizeMB)]) {
        reply(NO, getpid(), 0, 0, @"Invalid UUID stage token or unsupported stage size.");
        return;
    }
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics/SharedMemoryProof" isDirectory:YES];
    NSError *directoryError = nil;
    if (!root || ![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&directoryError]) {
        reply(NO, getpid(), 0, 0, directoryError.localizedDescription ?: @"Cannot create App Group proof directory.");
        return;
    }
    NSString *filename = [NSString stringWithFormat:@"shared-mem-%@.bin", uuid.UUIDString.lowercaseString];
    NSURL *fileURL = [directory URLByAppendingPathComponent:filename];
    NSString *filePath = fileURL.path;
    size_t size = (size_t)sizeMB * 1024u * 1024u;
    // Open the trusted proof directory first, then create only the UUID-named
    // child through openat. This avoids fragile URL pathComponents comparisons.
    int directoryFD = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (directoryFD < 0) {
        reply(NO, getpid(), 0, 0, [NSString stringWithFormat:@"Proof directory open failed: %d", errno]);
        return;
    }
    int fd = openat(directoryFD, filename.fileSystemRepresentation,
                    O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    int openError = errno;
    close(directoryFD);
    if (fd < 0) {
        reply(NO, getpid(), 0, 0, [NSString stringWithFormat:@"Backing file open failed: %d", openError]);
        return;
    }
    if (ftruncate(fd, (off_t)size) != 0) {
        int saved = errno; close(fd); unlink(filePath.fileSystemRepresentation);
        reply(NO, getpid(), 0, 0, [NSString stringWithFormat:@"ftruncate failed: %d", saved]);
        return;
    }
    void *mapping = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mapping == MAP_FAILED) {
        int saved = errno; close(fd); unlink(filePath.fileSystemRepresentation);
        reply(NO, getpid(), 0, 0, [NSString stringWithFormat:@"Host MAP_SHARED failed: %d", saved]);
        return;
    }
    uint8_t *bytes = mapping;
    for (size_t i = 0; i < size; i++) bytes[i] = ZNHostPatternByte(i);
    if (msync(mapping, size, MS_SYNC) != 0) {
        int saved = errno; munmap(mapping, size); close(fd); unlink(filePath.fileSystemRepresentation);
        reply(NO, getpid(), 0, 0, [NSString stringWithFormat:@"Host msync failed: %d", saved]);
        return;
    }
    NSString *owner = [self currentConnectionKey];
    if (!owner.length) {
        munmap(mapping, size); close(fd); unlink(filePath.fileSystemRepresentation);
        reply(NO, getpid(), 0, 0, @"Shared-memory stage requires an active Host connection.");
        return;
    }
    NSDictionary *record = @{@"owner":owner, @"path":filePath, @"size":@(size),
                             @"mapping":[NSValue valueWithPointer:mapping], @"fd":@(fd)};
    BOOL managerAccepted = NO;
    uint64_t activeBytes = 0;
    @synchronized (self) {
        for (NSDictionary *activeRecord in self.sharedStages.allValues) {
            activeBytes += [activeRecord[@"size"] unsignedLongLongValue];
        }
        // Keep the Host Donor Manager bounded even if a Guest issues concurrent
        // requests. A rejected mapping is fully unwound before the XPC reply.
        if (!self.sharedStages[stageToken] &&
            size <= ZNSharedStageMaximumBytes &&
            activeBytes <= ZNSharedStageMaximumBytes - size) {
            self.sharedStages[stageToken] = record;
            managerAccepted = YES;
        }
    }
    if (!managerAccepted) {
        [self cleanupRecord:record];
        reply(NO, getpid(), 0, 0,
              @"ZN Donor Manager device-aware capacity limit reached or duplicate stage token.");
        return;
    }
    // A lost XPC connection or Guest timeout must not leave an App Group file indefinitely.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weakSelf cleanupExpiredSharedStage:stageToken expectedRecord:record];
    });
    reply(YES, (uint64_t)getpid(), (uint64_t)(uintptr_t)mapping, (uint64_t)size, nil);
}
- (void)verifyGuestSharedMemoryStage:(NSString *)stageToken sizeMB:(NSUInteger)sizeMB
                guestToHostReadPassed:(BOOL)guestToHostReadPassed
                       byteMismatches:(uint64_t)byteMismatches
                                reply:(void (^)(BOOL, uint64_t, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    uint64_t mismatches = 0;
    BOOL verified = NO, found = NO;
    @synchronized (self) {
        NSDictionary *record = self.sharedStages[stageToken];
        size_t expectedSize = (size_t)sizeMB * 1024u * 1024u;
        found = record && owner.length && [record[@"owner"] isEqualToString:owner] &&
                [record[@"size"] unsignedLongLongValue] == expectedSize;
        if (found) {
            // Hold the manager lock while reading so finish/disconnect cannot unmap concurrently.
            uint8_t *bytes = [record[@"mapping"] pointerValue];
            for (size_t i = 0; i < expectedSize; i++) if (bytes[i] != ZNGuestPatternByte(i)) mismatches++;
            verified = guestToHostReadPassed && byteMismatches == 0 && mismatches == 0;
        }
    }
    if (!found) { reply(NO, 0, @"Unknown stage token, connection ownership mismatch, or size mismatch."); return; }
    reply(verified, mismatches, verified ? nil : @"Guest response verification failed.");
}
- (void)finishSharedMemoryStage:(NSString *)stageToken sizeMB:(NSUInteger)sizeMB
               guestMunmapPassed:(BOOL)guestMunmapPassed
                          reply:(void (^)(BOOL, BOOL, BOOL, uint64_t, NSString *))reply {
    NSString *owner = [self currentConnectionKey];
    NSDictionary *record = nil;
    __block BOOL sizeMatches = NO;
    @synchronized (self) {
        NSDictionary *candidate = self.sharedStages[stageToken];
        if (candidate && owner.length && [candidate[@"owner"] isEqualToString:owner]) {
            record = candidate;
            sizeMatches = [record[@"size"] unsignedLongLongValue] == (uint64_t)sizeMB * 1024u * 1024u;
            [self.sharedStages removeObjectForKey:stageToken];
        }
    }
    if (!record) { reply(NO, NO, NO, 0, @"Unknown stage token or connection ownership mismatch during cleanup."); return; }
    void *mapping = [record[@"mapping"] pointerValue];
    size_t size = [record[@"size"] unsignedLongLongValue];
    int fd = [record[@"fd"] intValue];
    NSString *path = record[@"path"];
    BOOL hostUnmapped = mapping && munmap(mapping, size) == 0;
    if (fd >= 0) close(fd);
    BOOL unlinked = unlink(path.fileSystemRepresentation) == 0 || errno == ENOENT;
    BOOL released = sizeMatches && guestMunmapPassed && hostUnmapped && unlinked;
    NSString *cleanupError = released ? nil :
        (sizeMatches ? @"One or more Guest/Host unmap or backing-file cleanup checks failed." :
                       @"Stage size mismatch; cleanup was attempted but release is not verified.");
    reply(hostUnmapped, unlinked, released, (uint64_t)(uintptr_t)mapping, cleanupError);
}
@end

@interface AppSceneViewController()
@property int resizeDebounceToken;
@property(nonatomic) NSString *strataJITToken;
@property(nonatomic) NSURL *strataJITRecordURL;
@property CFTimeInterval lastResizeRequestTime;
@property CGPoint normalizedOrigin;
@property bool isNativeWindow;
@property NSUUID* identifier;
@end

@interface AppSceneViewController()
@property(nonatomic) UIWindowScene *hostScene;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) NSExtension* extension;
@property(nonatomic) bool isAppTerminationCleanUpCalled;
@property(nonatomic, strong) NSXPCListener *znRAMDonorListener;
@property(nonatomic, strong) ZNRAMDonorHost *znRAMDonorHost;
@end

@implementation AppSceneViewController


- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    return [self initWithBundleId:bundleId dataUUID:dataUUID delegate:delegate jitToken:nil];
}
- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate jitToken:(NSString*)jitToken {
    self = [super initWithNibName:nil bundle:nil];
    self.delegate = delegate;
    self.dataUUID = dataUUID;
    self.bundleId = bundleId;
    self.scaleRatio = 1.0;
    self.isAppTerminationCleanUpCalled = false;
    self.isNativeWindow = [NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode" ] == 1;
    
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });
    
    // init extension
    NSError* error = nil;
    _extension = [NSExtension extensionWithIdentifier:LCUtils.liveProcessBundleIdentifier error:&error];
    if(error) {
        [delegate appSceneVC:self didInitializeWithError:error];
        return nil;
    }
    _extension.preferredLanguages = @[];
    
    NSExtensionItem *item = [NSExtensionItem new];
    NSMutableArray* bookmarks = [NSMutableArray array];
    NSMutableDictionary *userInfo = @{
        @"hostUrlScheme": NSUserDefaults.lcAppUrlScheme,
        @"selected": _bundleId,
        @"selectedContainer": _dataUUID,
        @"bookmarks": bookmarks,
        @"lcHomePath": NSHomeDirectory(),
        @"strataDiagnosticsGroup": [LCSharedUtils appGroupID] ?: @"",
        @"strataHostPID": @(getpid()),
    }.mutableCopy;
    
    NSString* launchAppUrlScheme = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    if(launchAppUrlScheme) {
        [userInfo setValue:launchAppUrlScheme forKey:@"launchAppUrlScheme"];
    }
    
    NSURL *docURL = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {
        NSData* bookmarkData = [docURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        [bookmarks addObject:bookmarkData];
    } else {
        bool isSharedApp = false;
        NSBundle* bundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&isSharedApp];
        // when mutlitask with private app, we can restrict its sandbox to only its own container
        if (!isSharedApp) {
            NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
            NSURL *tweaksURL = [docURL URLByAppendingPathComponent:@"Tweaks"];
            [bookmarks addObject:[bundle.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
            NSData* containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(containerBookmark) {
                [bookmarks addObject:containerBookmark];
            }
            [bookmarks addObject:[tweaksURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
        }
    }
    // The translation runtime is a separate app bundle and needs its own sandbox grant.
    bool guestShared = false;
    NSBundle *guest = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&guestShared];
    NSDictionary *guestInfo = [NSDictionary dictionaryWithContentsOfURL:[guest.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"]];
    if ([guestInfo[@"is32bit"] boolValue]) {
        NSString *runtimeName = guestInfo[@"selected32BitEmulator"];
        if (!runtimeName.length) runtimeName = [NSUserDefaults.lcSharedDefaults stringForKey:@"LCSelected32BitEmulator"];
        bool runtimeShared = false;
        NSBundle *runtime = StrataFind32BitRuntime(runtimeName, docURL, [LCSharedUtils appGroupPath]);
        if (!runtime.executablePath || ![NSFileManager.defaultManager isReadableFileAtPath:runtime.executablePath]) {
            [delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"StrataRuntime" code:1 userInfo:@{NSLocalizedDescriptionKey:@"The selected 32-bit runtime is unavailable. Return to Apps and install LiveExec32 before launching."}]];
            return nil;
        }
        NSError *bookmarkError;
        NSData *runtimeBookmark = [runtime.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:nil relativeToURL:nil error:&bookmarkError];
        if (!runtimeBookmark) {
            [delegate appSceneVC:self didInitializeWithError:bookmarkError ?: [NSError errorWithDomain:@"StrataRuntime" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Cannot grant the guest access to LiveExec32."}]];
            return nil;
        }
        [bookmarks addObject:runtimeBookmark];
        userInfo[@"strataRuntimeName"] = runtimeName;
    }
    self.strataJITToken = jitToken;
    if (jitToken) {
        userInfo[@"strataJITToken"] = jitToken;
        userInfo[@"strataJITGroup"] = [LCSharedUtils appGroupID];
        NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
        self.strataJITRecordURL = [root URLByAppendingPathComponent:[NSString stringWithFormat:@"Library/StrataJITGuest/%@.json", jitToken]];
    }

    // The Host retains the authenticated Donor listener for this guest scene.
    // Diagnostic runs and the explicit ZN Memory settings opt-in share the same bounded service.
    NSUserDefaults *sharedDefaults = NSUserDefaults.lcSharedDefaults;
    BOOL donorTestArmed = [sharedDefaults boolForKey:@"ZN_RAM_DONOR_TEST_ARMED"];
    id donorAppsValue = [sharedDefaults objectForKey:@"ZN_RAM_DONOR_APPS"];
    NSDictionary<NSString *, NSNumber *> *donorApps = nil;
    if ([donorAppsValue isKindOfClass:NSDictionary.class]) {
        donorApps = donorAppsValue;
    } else if ([donorAppsValue isKindOfClass:NSString.class]) {
        NSData *donorAppsData = [(NSString *)donorAppsValue dataUsingEncoding:NSUTF8StringEncoding];
        id decoded = donorAppsData ? [NSJSONSerialization JSONObjectWithData:donorAppsData options:0 error:nil] : nil;
        if ([decoded isKindOfClass:NSDictionary.class]) donorApps = decoded;
    }
    BOOL donorEnabled = ZNDonorPreferenceEnabledForBundleID(donorApps, _bundleId);
    if (donorTestArmed || donorEnabled) {
        self.znRAMDonorHost = [[ZNRAMDonorHost alloc] initWithExpectedGuestBundleID:bundleId];
        self.znRAMDonorListener = [NSXPCListener anonymousListener];
        self.znRAMDonorListener.delegate = self.znRAMDonorHost;
        [self.znRAMDonorListener resume];
        BOOL listenerReady = self.znRAMDonorListener.endpoint != nil;
        if (donorTestArmed) userInfo[@"znRAMDonorTest"] = @YES;
        if (donorEnabled) userInfo[@"znRAMDonorEnabled"] = @YES;
        if (listenerReady) userInfo[@"znRAMDonorEndpoint"] = self.znRAMDonorListener.endpoint;
        userInfo[@"strataDiagnosticsGroup"] = [LCSharedUtils appGroupID];
        ZNWriteDonorRuntimeStatus(bundleId, listenerReady ? @"HOST_LISTENER_READY" : @"HOST_LISTENER_FAILED",
                                  listenerReady, NO, NO, 0,
                                  listenerReady ? nil : @"Anonymous Donor listener endpoint was unavailable.");
    } else {
        ZNWriteDonorRuntimeStatus(bundleId, @"DISABLED", NO, NO, NO, 0, nil);
    }
    // SideStore is the sole RAM Donor Provider. Create a one-shot rendezvous
    // endpoint in the Library process and pass its endpoint + challenge to the
    // built-in SideStore LiveProcess. The endpoint is never persisted to disk.
    if ([_bundleId isEqualToString:@"builtinSideStore"]) {
        NSString *providerSessionID = [NSUUID UUID].UUIDString;
        NSString *providerNonce = [NSUUID UUID].UUIDString;
        NSXPCListener *providerRendezvousListener =
            ZNStartDonorRendezvousListener(providerSessionID, providerNonce);
        userInfo[@"znDonorProviderEnabled"] = @YES;
        userInfo[@"znDonorProviderSessionID"] = providerSessionID;
        userInfo[@"znDonorProviderNonce"] = providerNonce;
        if (providerRendezvousListener.endpoint) {
            userInfo[@"znDonorRendezvousEndpoint"] = providerRendezvousListener.endpoint;
        }
    }

    item.userInfo = userInfo;
    
    __weak typeof(self) weakSelf = self;
    [_extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        [weakSelf recordStrataJITExit:error.localizedDescription ?: @"Guest extension cancelled."];
        [weakSelf appTerminationCleanUp];
        [weakSelf.delegate appSceneVC:weakSelf didInitializeWithError:error];
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf recordStrataJITExit:@"Guest extension interrupted before or after JIT startup."];
        [weakSelf appTerminationCleanUp];
        if (weakSelf.strataJITToken) {
            [weakSelf.delegate appSceneVC:weakSelf didInitializeWithError:[NSError errorWithDomain:@"StrataJITGuest" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Guest extension interrupted during JIT startup."}]];
        }
    }];
    [_extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        if(identifier) {
            [MultitaskManager registerMultitaskContainerWithContainer:self.dataUUID];
            self.identifier = identifier;
            self.pid = [self.extension pidForRequestIdentifier:self.identifier];
            self.znRAMDonorHost.expectedGuestPID = self.pid;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.strataJITToken) {
                    [self awaitStrataJITGuestUntil:NSProcessInfo.processInfo.systemUptime + 15.0];
                } else {
                    [delegate appSceneVC:self didInitializeWithError:nil];
                    [self setUpAppPresenter];
                }
            });
        } else {
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Child process has unexpectedly crashed"}];
            [delegate appSceneVC:self didInitializeWithError:error];
        }
    }];
    
    return self;
}

- (void)recordStrataJITExit:(NSString *)message {
    if (!self.strataJITRecordURL) return;
    NSData *data = [NSData dataWithContentsOfURL:self.strataJITRecordURL];
    NSMutableDictionary *record = data ? [[NSJSONSerialization JSONObjectWithData:data options:0 error:nil] mutableCopy] : nil;
    if (!record) record = [@{@"token":self.strataJITToken, @"pid":@(self.pid), @"revision":@12} mutableCopy];
    record[@"stage"] = @"failed";
    record[@"message"] = message;
    record[@"timestamp"] = @([NSDate.date timeIntervalSince1970]);
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
    [encoded writeToURL:self.strataJITRecordURL options:NSDataWritingAtomic error:nil];
    if (self.pid > 0) [encoded writeToURL:[[self.strataJITRecordURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:[NSString stringWithFormat:@"%d.json", self.pid]] options:NSDataWritingAtomic error:nil];
}

// Correlate a fresh launch token with the PID written by the guest itself.
- (void)awaitStrataJITGuestUntil:(NSTimeInterval)deadline {
    if (_isAppTerminationCleanUpCalled) return;
    NSData *data = [NSData dataWithContentsOfURL:self.strataJITRecordURL];
    NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    int ownPID = [record[@"pid"] intValue];
    if ([record[@"token"] isEqual:self.strataJITToken] && ownPID > 0) {
        int requestPID = [self.extension pidForRequestIdentifier:self.identifier];
        if (!StrataGuestAcknowledgementMatches(record, self.strataJITToken, requestPID) || _isAppTerminationCleanUpCalled) {
            [self.extension _kill:SIGTERM];
            NSString *message = [record[@"stage"] isEqual:@"failed"] ? record[@"message"] : [NSString stringWithFormat:@"Guest PID acknowledgement mismatch (guest %d, extension %d).", ownPID, requestPID];
            [self.delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"StrataJITGuest" code:2 userInfo:@{NSLocalizedDescriptionKey:message}]];
            return;
        }
        self.pid = ownPID;
        self.znRAMDonorHost.expectedGuestPID = ownPID;
        [self.delegate appSceneVC:self didInitializeWithError:nil];
        [self awaitStrataJITAttachmentUntil:NSProcessInfo.processInfo.systemUptime + 360.0];
        return;
    }
    if (_isAppTerminationCleanUpCalled || NSProcessInfo.processInfo.systemUptime >= deadline) {
        [self.extension _kill:SIGTERM];
        [self.delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"StrataJITGuest" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Guest did not acknowledge the JIT startup gate. Keep all extensions when installing revision 12."}]];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self awaitStrataJITGuestUntil:deadline]; });
}

// Scene setup can synchronously contact the guest. Keep it off the gate's critical path.
- (void)awaitStrataJITAttachmentUntil:(NSTimeInterval)deadline {
    if (_isAppTerminationCleanUpCalled) return;
    NSData *data = [NSData dataWithContentsOfURL:self.strataJITRecordURL];
    NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([record[@"token"] isEqual:self.strataJITToken] && [record[@"stage"] isEqual:@"attached"]) {
        [self setUpAppPresenter];
        return;
    }
    if ([record[@"stage"] isEqual:@"failed"] || NSProcessInfo.processInfo.systemUptime >= deadline) {
        [self.extension _kill:SIGTERM];
        [self appTerminationCleanUp];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self awaitStrataJITAttachmentUntil:deadline]; });
}

- (void)setUpAppPresenter {
    RBSProcessPredicate* predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    // At this point, the process is spawned and we're ready to create a scene to render in our app
    RBSProcessHandle* processHandle = [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:nil];
    [manager registerProcessForAuditToken:processHandle.auditToken];
    UIApplicationSceneSpecification *specification = [UIApplicationSceneSpecification specification];
    
    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.cornerRadiusConfiguration = [[PrivClass(BSCornerRadiusConfiguration) alloc] initWithTopLeft:self.view.layer.cornerRadius bottomLeft:self.view.layer.cornerRadius bottomRight:self.view.layer.cornerRadius topRight:self.view.layer.cornerRadius];
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        //settings.interruptionPolicy = 2; // reconnect
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = !self.isNativeWindow;
        //settings.previewMaximumSize =
        //settings.deviceOrientationEventsEnabled = YES;
        if(!self.usesHostingControllerAPI) {
            settings.safeAreaInsetsPortrait = self.view.safeAreaInsets;
        }
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        UIInterfaceOrientation initialOrientation = self.view.window.windowScene.interfaceOrientation;
        clientSettings.interfaceOrientation = initialOrientation == UIInterfaceOrientationUnknown
            ? UIInterfaceOrientationLandscapeRight
            : initialOrientation;
        clientSettings.statusBarStyle = 0;
    };

    if (@available(iOS 18.0, *)) {
        // Use new API for iOS 18+. While some of these APIs are available since 17.0, we're only interested in fixing event deferring issue
        _UISceneHostingControllerAdvancedConfiguration *config = [[_UISceneHostingControllerAdvancedConfiguration alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {} else {
            // on 27 manually adding this is not need, also setAdditionalExtensions: doesn't exist for some reason
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[_UISceneHostingController alloc] initWithAdvancedConfiguration:config];
        /// !! do NOT use self.hostingController.sceneView here as it breaks keyboard focus on iOS 26 below. I have no idea why this happens even though both return the same object. Maybe sceneView didn't initialize its ViewController properly?
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.clipsToBounds = NO;
        // _scenePresenter was a property in 26, but made only ivar in 27
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        
        /// Fix keyboard focus by setting up event deferring extension. Previously we worked around it by changing identifier, but that broke other things
        _UISceneEventDeferringHostComponent *deferringComponent = self.hostingController._eventDeferringComponent;
        NSAssert(deferringComponent, @"Unexpectedly nil _UISceneEventDeferringHostComponent");
        if (@available(iOS 27.0, *)) { // _UIKeyboardArbiterUsesDeferringGraph()
            /// UIKitCore`__85-[_UIRemoteViewControllerSceneHostingImpl _viewServiceHostSessionDidConnectToClient:]_block_invoke
            /// iOS 27 requires setting up _UISceneEventDeferringHostComponent for keyboard focus to work
            
            /// Replicate these methods since they are made private
            /// -[_UISceneEventDeferringHostComponent setFirstResponderTrackingSelectionPath:]:
            [deferringComponent setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
            // if (!deferringComponent->_flags.clientIsInChain) return;
            /// -[_UISceneEventDeferringHostComponent becomeFirstResponderIfNecessary]:
            // if (deferringComponent->_flags.maintainHostFirstResponderWhenClientWantsKeyboard)
            
            deferringComponent.grantBehavior = 2;
            deferringComponent.selectionRequestBehavior = 2;
        }
        /// UIKitCore`-[_UISceneHostingController createSceneWithConfiguration:]
        /// Lower iOS uses _UISceneHostingEventDeferringExtension, no further setup needed
        
        // Now it's time to get the initial settings from decorated VC
        [self.delegate appSceneVCWillActivateScene:self];
        [self addChildViewController:self.hostingController.sceneViewController];
        
        // For new API, let FBSSceneObserver send host scene events instead of NSExtensionContext
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-%@", @"LiveProcess", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;
        
        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];
        
        self.contentView = [[UIView alloc] init];
        [self.contentView addSubview:self.presenter.presentationView];
    }
    [self.view addSubview:_contentView];
    
    // If we have a staging URL scheme, pass it now
    NSString *launchUrl = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if(launchUrl) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [self openURLScheme:launchUrl];
    }
    
    __weak typeof(self) weakSelf = self;
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf appTerminationCleanUp];
    }];
    self.contentView.layer.anchorPoint = CGPointMake(0, 0);
    self.contentView.layer.position = CGPointMake(0, 0);
    
    [self.view.window.windowScene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
}

- (void)terminate {
    if(self.isAppRunning) {
        [self.extension _kill:SIGTERM];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.extension _kill:SIGKILL];
        });
    }
}

- (void)_performActionsForUIScene:(UIScene *)scene withUpdatedFBSScene:(id)fbsScene settingsDiff:(FBSSceneSettingsDiff *)diff fromSettings:(UIApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    if(!self.isAppRunning) {
        [self appTerminationCleanUp];
    }
    if(!diff) return;
    
    UIMutableApplicationSceneSettings *baseSettings = [diff settingsByApplyingToMutableCopyOfSettings:settings];
    UIApplicationSceneTransitionContext *newContext = [context copy];
    newContext.actions = nil;
    [self.delegate appSceneVC:self didUpdateFromSettings:baseSettings transitionContext:newContext lifecycleActionType:actionType];
}

- (void)viewWillLayoutSubviews {
    /// For native window we let iPadOS handle it however it wants, which is usually live resize (autoresizingMask set in appSceneVCWillActivateScene)
    if(_contentView.autoresizingMask != (UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight)) {
        [self updateFrameWithSettingsBlock:nil];
    }
}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    __block int currentDebounceToken = ++_resizeDebounceToken;
    dispatch_block_t queueBlock = ^{
        if(currentDebounceToken != self.resizeDebounceToken) {
            return;
        }
        [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            settings.interfaceOrientation = self.view.window.windowScene.interfaceOrientation;
            CGRect frame = self.view.frame;
            if(!self.usesHostingControllerAPI) {
                frame.size.width /= self.scaleRatio;
                frame.size.height /= self.scaleRatio;
            }
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                CGSize size = frame.size;
                frame.size.width = size.height;
                frame.size.height = size.width;
            }
            settings.frame = frame;
            if(block) {
                block(settings);
            }
        }];
    };
    if(_shouldSkipDebounceOnce) {
        _shouldSkipDebounceOnce = NO;
        queueBlock();
    } else {
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), queueBlock);
    }
}
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))updateSettingsBlock {
    if(_shouldIgnoreSceneUpdates) {
        // Ignore all updates when in PiP mode
        return;
    }
    
    if(!_hostingController && self.contentView) {
        // Legacy path
        [self.presenter.scene updateSettingsWithBlock:updateSettingsBlock];
        return;
    }
    
    /// iOS 18.0 path, most are automatically handled by setting values to _UISceneHostingViewController
    /// This is also reachable on legacy path when contentView is nil during early setup
    UIMutableApplicationSceneSettings *tempSettings = [self.presenter.scene.settings mutableCopy];
    if(!tempSettings) {
        tempSettings = [UIMutableApplicationSceneSettings new];
    }
    updateSettingsBlock(tempSettings);
    CGRect frame = tempSettings.frame;
    if(UIInterfaceOrientationIsLandscape(tempSettings.interfaceOrientation)) {
        frame = CGRectMake(frame.origin.x, frame.origin.y, frame.size.height, frame.size.width);
    }
    
    if (self.contentView) {
        BOOL isiOS26 = NO;
        if(@available(iOS 19.0, *)) { if(@available(iOS 27.0, *)) {} else isiOS26 = YES; }
        // Discard position
        frame.origin = CGPointZero;
        self.contentView.frame = frame;
    } else {
        // This method can be called while contentView is nil to set up initial frame
        self.view.frame = frame;
    }
}

- (BOOL)isAppRunning {
    return _pid > 0 && getpgid(_pid) > 0;
}

- (void)appTerminationCleanUp {
    if(_isAppTerminationCleanUpCalled) {
        return;
    }
    _isAppTerminationCleanUpCalled = true;
    // Tear down the diagnostic listener and outstanding proof mappings on
    // explicit Guest scene termination or interruption.
    [self.znRAMDonorHost cleanupAllSharedStages];
    [self.znRAMDonorListener invalidate];
    self.znRAMDonorListener = nil;
    // The rendezvous listener is process-owned in XPCServer.m, not scene-owned.
    // Keep it alive if SideStore is backgrounded while a guest scene is running.
    self.znRAMDonorHost = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.sceneID) {
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        if(self.usesHostingControllerAPI) {
            if(@available(iOS 17.0, *)) {
                [self.hostingController invalidate];
                [self.hostingController.sceneViewController removeFromParentViewController];
                self.hostingController = nil;
            }
        } else if(self.presenter){
            [self.presenter deactivate];
            [self.presenter invalidate];
        }
        self.presenter = nil;
        
        [self.delegate appSceneVCAppDidExit:self];
        [MultitaskManager unregisterMultitaskContainerWithContainer:self.dataUUID];
    });
}

- (void)setBackgroundNotificationEnabled:(bool)enabled {
    if(self.usesHostingControllerAPI) {
        /// Issue with new API: FBSSceneObserver takes priority over to send UIApplicationWillResignActiveNotification regressed #942,
        /// so here we make it foreground (UIApplicationDidBecomeActiveNotification) again.
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.foreground = YES;
            settings.deactivationReasons = 0;
        }];
        return;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if(enabled) {
        // Re-add UIApplicationDidEnterBackgroundNotification
        [center addObserver:self.extension selector:@selector(_hostDidEnterBackgroundNote:) name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center addObserver:self.extension selector:@selector(_hostWillResignActiveNote:) name:UIApplicationWillResignActiveNotification object:UIApp];
    } else {
        // Remove UIApplicationDidEnterBackgroundNotification so apps like YouTube can continue playing video
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
    }
}

- (void)viewDidMoveToWindow:(UIWindow *)newWindow shouldAppearOrDisappear:(BOOL)appear {
    [super viewDidMoveToWindow:newWindow shouldAppearOrDisappear:appear];
    if(!newWindow) {
        if(self.sceneID) {
            [self.view.window.windowScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
        }
        self.delegate = nil;
    }
}

- (void)openURLScheme:(NSString *)urlString {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        // pull from UserDefaults.standard.setValue(launchURLStr, forKey: "launchAppUrlScheme")
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        NSURL *url = [NSURL URLWithString:urlString];
        context.payload = @{UIApplicationLaunchOptionsURLKey: urlString};
        context.actions = [NSSet setWithObject:[[UIOpenURLAction alloc] initWithURL:url]];
        return context;
    }];
}

- (void)handleStatusBarTapAction:(UIAction *)action {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        context.actions = [NSSet setWithObject:action];
        return context;
    }];
}

- (BOOL)usesHostingControllerAPI {
    return _hostingController != nil;
}

@end
 
