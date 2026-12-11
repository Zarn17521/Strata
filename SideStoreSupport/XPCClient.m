//
//  XPCClient.m
//  AltStore
//
//  Created by s s on 2025/7/20.
//  Copyright © 2025 SideStore. All rights reserved.
//
#include "XPCServer.h"
#include "../LiveContainer/utils.h"
#include "../LiveContainer/LCSharedUtils.h"
@import UIKit;

@interface SideStoreClient(Swift)
- (void)performRefreshForRealWithIdentifier:(NSString*)identifier
                            mangledTypeName:(NSString*)mangledTypeName
                                     server:(id <RefreshServer> _Nonnull)server;

@end

static LiveProcessSideStoreHandler* handler = nil;
void installSideStoreHooks(void);

static dispatch_once_t sideStoreSupportActivationOnce;

void ZNActivateSideStoreSupport(void) {
    if (!NSUserDefaults.isSideStore) {
        NSLog(@"[SideStoreSupport] activation deferred: current process is not SideStore");
        return;
    }

    dispatch_once(&sideStoreSupportActivationOnce, ^{
        installSideStoreHooks();
        NSLog(@"[SideStoreSupport] SideStore hooks installed (liveProcess=%d)", NSUserDefaults.isLiveProcess);

        if (!NSUserDefaults.isLiveProcess) return;

        handler = [PrivClass(LiveProcessSideStoreHandler) shared];
        installSideStoreNotificationHooks();
        handler.connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RefreshClient)];
        handler.connection.exportedObject = SideStoreClient.shared;

        [[NSNotificationCenter defaultCenter] addObserver:SideStoreClient.class
                                                 selector:@selector(appDidFinishLaunching:)
                                                     name:UIApplicationDidFinishLaunchingNotification
                                                   object:nil];
        NSLog(@"[SideStoreSupport] LiveProcess refresh bridge activated");
    });
}


@implementation SideStoreClient

+ (SideStoreClient*)shared {
    static SideStoreClient* sharedClient = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedClient = [SideStoreClient new];
    });

    return sharedClient;
}


+ (void)load {
    ZNActivateSideStoreSupport();
}

// Implement the callback method
+ (void)appDidFinishLaunching:(NSNotification *)notification {
    NSDictionary *launchOptions = notification.userInfo;
    [handler.server finishedLaunching];
}

- (void) relaunchLC {
    [LCSharedUtils launchToGuestAppWithClassicMode:0];
}

- (void)refreshAllAppsWithIdentifier:(NSString*)identifier mangledTypeName:(NSString *)mangledTypeName {
    if(!handler) {
        return;
    }
    [self performRefreshForRealWithIdentifier:identifier mangledTypeName:mangledTypeName server:handler.server];
}

@end
