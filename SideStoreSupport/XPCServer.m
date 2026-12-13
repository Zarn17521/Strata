//
//  XPCServer.m
//  LiveContainer
//

#import <Foundation/Foundation.h>
#import "XPCServer.h"
#include <unistd.h>

@interface ServerDelegate : NSObject <NSXPCListenerDelegate>
@property NSObject<RefreshServer>* reporter;
@end

@implementation ServerDelegate
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)newConnection {
    newConnection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RefreshServer)];
    newConnection.exportedObject = self.reporter;
    [self.reporter onConnection:newConnection];
    [newConnection resume];
    return YES;
}
@end

static ServerDelegate *staticDelegate = nil;
static NSXPCListener *znDonorRendezvousListener = nil;
static NSXPCListenerEndpoint *znDonorProviderEndpoint = nil;
static NSString *znDonorRendezvousSessionID = nil;
static NSString *znDonorRendezvousNonce = nil;
static int32_t znDonorRendezvousExpectedPID = 0;
static NSTimeInterval znDonorRendezvousDeadline = 0;

@interface ZNDonorRendezvousServer : NSObject <NSXPCListenerDelegate>
@end

@implementation ZNDonorRendezvousServer
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)newConnection {
    (void)listener;
    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(ZNDonorProviderRendezvous)];
    [interface setClasses:[NSSet setWithObject:NSXPCListenerEndpoint.class]
              forSelector:@selector(registerProviderEndpoint:protocolVersion:sessionID:nonce:reply:)
            argumentIndex:0
                  ofReply:NO];
    newConnection.exportedInterface = interface;
    newConnection.exportedObject = self;
    [newConnection resume];
    return YES;
}

- (void)registerProviderEndpoint:(NSXPCListenerEndpoint *)endpoint
                 protocolVersion:(NSUInteger)protocolVersion
                       sessionID:(NSString *)sessionID
                           nonce:(NSString *)nonce
                           reply:(void (^)(BOOL, NSString *, int32_t))reply {
    BOOL accepted = NO;
    NSString *errorMessage = nil;
    @synchronized ([ZNDonorRendezvousServer class]) {
        NSXPCConnection *connection = [NSXPCConnection currentConnection];
        BOOL peerMatches = connection && connection.processIdentifier > 0 &&
            (znDonorRendezvousExpectedPID <= 0 ||
             connection.processIdentifier == znDonorRendezvousExpectedPID);
        BOOL challengeMatches = endpoint && protocolVersion == 1 &&
            [sessionID isEqualToString:znDonorRendezvousSessionID] &&
            [nonce isEqualToString:znDonorRendezvousNonce] &&
            znDonorProviderEndpoint == nil &&
            NSDate.date.timeIntervalSince1970 <= znDonorRendezvousDeadline &&
            peerMatches;
        if (challengeMatches) {
            znDonorProviderEndpoint = endpoint;
            // Pin subsequent registrations to the SideStore LiveProcess that
            // proved possession of this one-shot session nonce.
            znDonorRendezvousExpectedPID = (int32_t)connection.processIdentifier;
            accepted = YES;
        } else {
            errorMessage = @"Donor rendezvous rejected: invalid endpoint, peer, version, nonce, session, or expired challenge.";
        }
    }
    // Return the Library host PID only after the rendezvous listener has
    // authenticated and accepted the SideStore LiveProcess peer.
    reply(accepted, errorMessage, accepted ? (int32_t)getpid() : 0);
}
@end

static ZNDonorRendezvousServer *znDonorRendezvousServer = nil;

NSXPCListener *ZNStartDonorRendezvousListener(NSString *sessionID, NSString *nonce) {
    if (!sessionID.length || !nonce.length) return nil;
    ZNClearDonorProviderEndpoint();
    @synchronized ([ZNDonorRendezvousServer class]) {
        znDonorRendezvousSessionID = [sessionID copy];
        znDonorRendezvousNonce = [nonce copy];
        znDonorRendezvousExpectedPID = 0;
        znDonorRendezvousDeadline = NSDate.date.timeIntervalSince1970 + 180.0;
        znDonorRendezvousServer = [ZNDonorRendezvousServer new];
        znDonorRendezvousListener = [NSXPCListener anonymousListener];
        znDonorRendezvousListener.delegate = znDonorRendezvousServer;
        [znDonorRendezvousListener resume];
        return znDonorRendezvousListener;
    }
}

void ZNSetDonorRendezvousExpectedPID(int32_t processID) {
    @synchronized ([ZNDonorRendezvousServer class]) {
        znDonorRendezvousExpectedPID = processID;
    }
}

NSXPCListenerEndpoint *ZNGetDonorProviderEndpoint(void) {
    @synchronized ([ZNDonorRendezvousServer class]) {
        return znDonorProviderEndpoint;
    }
}

void ZNClearDonorProviderEndpoint(void) {
    @synchronized ([ZNDonorRendezvousServer class]) {
        [znDonorRendezvousListener invalidate];
        znDonorRendezvousListener = nil;
        znDonorRendezvousServer = nil;
        znDonorProviderEndpoint = nil;
        znDonorRendezvousSessionID = nil;
        znDonorRendezvousNonce = nil;
        znDonorRendezvousExpectedPID = 0;
        znDonorRendezvousDeadline = 0;
    }
}

NSXPCListener* startAnonymousListener(NSObject<RefreshServer>* reporter) {
    ServerDelegate *delegate = [ServerDelegate new];
    staticDelegate = delegate;
    delegate.reporter = reporter;
    NSXPCListener *listener = [NSXPCListener anonymousListener];
    listener.delegate = delegate;
    [listener resume];
    return listener;
}

NSData* bookmarkForURL(NSURL* url) {
    return [url bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
}
