//
//  XPCServer.h
//  LiveContainer
//

#import <Foundation/Foundation.h>
#include <stdint.h>
#import <UserNotifications/UserNotifications.h>

__attribute__((swift_attr("@Sendable")))
@protocol RefreshServer
- (void)updateProgress:(double)value;
- (void)finish:(NSString*)error;
- (void)onConnection:(NSXPCConnection*)connection;
- (void)finishedLaunching;
- (void)addNotificationRequest:(UNNotificationRequest*)request;
- (void)removePendingNotificationRequestsWithIdentifiers:(NSArray<NSString*>*)identifiers;
@end

@protocol RefreshClient
- (void)refreshAllAppsWithIdentifier:(NSString*)identifier mangledTypeName:(NSString *)mangledTypeName;
@end

// Independent from RefreshServer/RefreshClient. This one-shot channel transfers
// the SideStore Provider endpoint to the Library host after challenge validation.
@protocol ZNDonorProviderRendezvous
- (void)registerProviderEndpoint:(NSXPCListenerEndpoint *)endpoint
                 protocolVersion:(NSUInteger)protocolVersion
                       sessionID:(NSString *)sessionID
                           nonce:(NSString *)nonce
                           reply:(void (^)(BOOL accepted, NSString * _Nullable errorMessage, int32_t libraryPID))reply;
@end

@interface LiveProcessSideStoreHandler : NSObject
@property (class, readonly, strong) LiveProcessSideStoreHandler* shared;
@property NSXPCConnection* connection;
@property NSObject<RefreshServer>* server;
@end

NSXPCListener* startAnonymousListener(NSObject<RefreshServer>* reporter);
NSData* bookmarkForURL(NSURL* url);

// Donor provider rendezvous lifecycle. The endpoint is never persisted to disk.
NSXPCListener * _Nullable ZNStartDonorRendezvousListener(NSString *sessionID, NSString *nonce);
void ZNSetDonorRendezvousExpectedPID(int32_t processID);
NSXPCListenerEndpoint * _Nullable ZNGetDonorProviderEndpoint(void);
void ZNClearDonorProviderEndpoint(void);

void installSideStoreHooks(void);
void installSideStoreNotificationHooks(void);

@interface SideStoreClient : NSObject<RefreshClient>
@property (class, readonly) SideStoreClient* shared;
- (void) relaunchLC;
@end
