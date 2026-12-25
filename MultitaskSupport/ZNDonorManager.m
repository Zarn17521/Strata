#import "ZNDonorManager.h"
#import "ZNDonorRegionLifecycle.h"

@interface ZNDonorManager ()
- (instancetype)initPrivate;
@property(nonatomic, strong) dispatch_queue_t stateQueue;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSXPCConnection *> *providerConnections;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *regions;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *scenes;
@property(nonatomic, copy) NSString *appGroupID;
@property(nonatomic, strong) NSURL *metadataURL;
@end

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
    });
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
