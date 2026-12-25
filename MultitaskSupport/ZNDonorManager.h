#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Process-lifetime owner for Guest-scoped Donor connections and region metadata.
/// All mutable state is serialized internally. Scene Hosts remain thin frontends.
@interface ZNDonorManager : NSObject

+ (instancetype)sharedManager;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (void)configureWithAppGroupID:(NSString *)appGroupID;
- (void)registerSceneOwnerID:(NSString *)sceneOwnerID
              guestBundleID:(NSString *)guestBundleID
                   guestPID:(int32_t)guestPID
       processGenerationID:(NSString *)processGenerationID;
- (void)registerConnectionOwnerID:(NSString *)connectionOwnerID
                    sceneOwnerID:(NSString *)sceneOwnerID
                         guestPID:(int32_t)guestPID;

- (BOOL)setProviderConnection:(NSXPCConnection *)connection
                sceneOwnerID:(NSString *)sceneOwnerID
         connectionOwnerID:(NSString *)connectionOwnerID;
- (nullable NSXPCConnection *)providerConnectionForSceneOwnerID:(NSString *)sceneOwnerID
                                             connectionOwnerID:(NSString *)connectionOwnerID;
- (void)removeProviderConnectionForSceneOwnerID:(NSString *)sceneOwnerID
                             connectionOwnerID:(NSString *)connectionOwnerID
                                   invalidate:(BOOL)invalidate;
- (NSUInteger)markProviderConnectionInvalidatedForSceneOwnerID:(NSString *)sceneOwnerID
                                             connectionOwnerID:(NSString *)connectionOwnerID;

- (BOOL)upsertRegionRecord:(NSDictionary<NSString *, id> *)record
             sceneOwnerID:(NSString *)sceneOwnerID
        connectionOwnerID:(NSString *)connectionOwnerID
             sessionToken:(NSString *)sessionToken
            guestBundleID:(NSString *)guestBundleID
                 guestPID:(int32_t)guestPID
     processGenerationID:(NSString *)processGenerationID;
- (nullable NSDictionary<NSString *, id> *)regionRecordForID:(NSString *)regionID
                                                sceneOwnerID:(NSString *)sceneOwnerID
                                           connectionOwnerID:(NSString *)connectionOwnerID;
- (BOOL)applyLifecycleEvent:(NSInteger)event
                  regionID:(NSString *)regionID
              sceneOwnerID:(NSString *)sceneOwnerID
         connectionOwnerID:(NSString *)connectionOwnerID
      exactProcessExitProof:(BOOL)exactProcessExitProof;
- (BOOL)completeReleaseForRegionID:(NSString *)regionID
                     sceneOwnerID:(NSString *)sceneOwnerID
                connectionOwnerID:(NSString *)connectionOwnerID;

- (NSUInteger)markConnectionDisconnected:(NSString *)connectionOwnerID
                           sceneOwnerID:(NSString *)sceneOwnerID;
- (NSUInteger)interruptSceneOwnerID:(NSString *)sceneOwnerID;
- (NSArray<NSDictionary<NSString *, id> *> *)regionSnapshotForSceneOwnerID:(NSString *)sceneOwnerID;

@end

NS_ASSUME_NONNULL_END
