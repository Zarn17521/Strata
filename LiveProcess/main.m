//
//  main.m
//  LiveProcess
//
//  Created by Duy Tran on 3/5/25.
//

#import <dlfcn.h>
#import "StrataJITGuestGate.h"
#import "StrataGuestMemory.h"
#import "StrataRAMDonorTest.h"
#import "ZNDonorBootstrap.h"
#import "ZNDonorProvider.h"
#import "ZNUniversalAllocatorSession.h"
#import "../LiveContainer/LCSharedUtils.h"
#import "../LiveContainer/StrataRuntimePath.h"
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import "../LiveContainer/utils.h"
#import "../LiveContainer/Tweaks/Tweaks.h"
#import "../SideStoreSupport/XPCServer.h"

// SecTask is documented by Apple, but its standalone header is not present in
// every iOS SDK. Resolve the Security.framework entry points at runtime so the
// diagnostic can compile against those SDKs without importing a missing header.
typedef struct __SecTask *ZNSecTaskRef;
typedef ZNSecTaskRef (*ZNSecTaskCreateFromSelfFn)(CFAllocatorRef allocator);
typedef CFTypeRef (*ZNSecTaskCopyValueForEntitlementFn)(ZNSecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

@interface LiveProcessHandler : NSObject<NSExtensionRequestHandling>
@end
@implementation LiveProcessHandler
static NSExtensionContext *extensionContext;
static NSDictionary *retrievedAppInfo;
+ (NSExtensionContext *)extensionContext {
    return extensionContext;
}

+ (NSDictionary *)retrievedAppInfo {
    return retrievedAppInfo;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    extensionContext = context;
    retrievedAppInfo = [context.inputItems.firstObject userInfo];
    // Return control to LiveContainerMain
    CFRunLoopStop(CFRunLoopGetMain());
}
@end

// Separate lifecycle telemetry makes it possible to distinguish a missing
// guest bootstrap from an upstream SideStore Provider registration failure.
static void ZNWriteDonorBootstrapDiagnostic(NSString *status, NSDictionary *info,
                                             BOOL bootstrapReady) {
    NSString *groupID = [LCSharedUtils appGroupID];
    NSURL *root = groupID.length ? [NSFileManager.defaultManager
        containerURLForSecurityApplicationGroupIdentifier:groupID] : nil;
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics"
                                             isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory
                           withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *report = @{
        @"schemaVersion": @1,
        @"testName": @"ZN RAM Donor Guest Bootstrap",
        @"timestamp": @(NSDate.date.timeIntervalSince1970),
        @"pid": @(getpid()),
        @"status": status ?: @"UNKNOWN",
        @"bootstrapReady": @(bootstrapReady),
        @"appInfoPresent": @(info != nil),
        @"donorEnabled": @([info[@"znRAMDonorEnabled"] boolValue]),
        @"testArmed": @([info[@"znRAMDonorTest"] boolValue]),
        @"endpointPresent": @([info[@"znRAMDonorEndpoint"] isKindOfClass:NSXPCListenerEndpoint.class]),
        @"groupPresent": @([info[@"strataDiagnosticsGroup"] length] > 0),
        @"guestBundleID": [info[@"selected"] isKindOfClass:NSString.class] ? info[@"selected"] : @""
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToURL:[directory URLByAppendingPathComponent:@"donor-bootstrap-status.json"]
                       options:NSDataWritingAtomic error:nil];
    NSLog(@"[ZN Donor Bootstrap] %@", report);
}

// A process-local handoff for the embedded game host. The guest executable is
// loaded by LiveProcess in this process; it can ask this class for the endpoint
// instead of guessing an App Group path or relying on an environment variable.
static BOOL gZNDonorDiagnosticsCompleted;

@interface ZNLiveProcessDonorBootstrap : NSObject
@end
@implementation ZNLiveProcessDonorBootstrap
+ (void)markDiagnosticsCompleted {
    @synchronized (self) { gZNDonorDiagnosticsCompleted = YES; }
}
+ (NSDictionary *)copyBootstrap {
    NSDictionary *info = LiveProcessHandler.retrievedAppInfo;
    if (!info) {
        ZNWriteDonorBootstrapDiagnostic(@"NO_APP_INFO", nil, NO);
        return nil;
    }
    BOOL testArmed = [info[@"znRAMDonorTest"] boolValue];
    BOOL donorEnabled = [info[@"znRAMDonorEnabled"] boolValue];
    @synchronized (self) {
        if (!donorEnabled && (!testArmed || !gZNDonorDiagnosticsCompleted)) {
            ZNWriteDonorBootstrapDiagnostic(@"DONOR_NOT_ENABLED_OR_TEST_NOT_READY", info, NO);
            return nil;
        }
    }
    NSXPCListenerEndpoint *endpoint = info[@"znRAMDonorEndpoint"];
    NSString *group = info[@"strataDiagnosticsGroup"];
    NSString *guest = info[@"selected"];
    if ((!testArmed && !donorEnabled) ||
        ![endpoint isKindOfClass:NSXPCListenerEndpoint.class] ||
        !group.length || !guest.length) {
        ZNWriteDonorBootstrapDiagnostic(@"BOOTSTRAP_INCOMPLETE", info, NO);
        return nil;
    }
    // LiveProcess is the guest-extension process that hosts NxNative. Pass the
    // execution mode explicitly so NxNative telemetry never reports an
    // unknown transport for a successfully bootstrapped guest.
    NSDictionary *bootstrap = @{@"endpoint":endpoint, @"group":group, @"guest":guest,
             @"test":@(testArmed), @"enabled":@(donorEnabled),
             @"guestExtension":@YES, @"executionMode":@"guestExtension",
             @"protocolVersion":@1};
    ZNWriteDonorBootstrapDiagnostic(@"BOOTSTRAP_READY", info, YES);
    return bootstrap;
}
@end

// Stable C entry point for NxNative and other code loaded in this process.
// Keep the NSXPC endpoint opaque at the ABI boundary; the caller receives the
// retained Foundation dictionary and may bridge its endpoint value in ObjC++.
CFDictionaryRef ZNLiveProcessCopyDonorBootstrap(void) {
    @autoreleasepool {
        NSDictionary *bootstrap = [ZNLiveProcessDonorBootstrap copyBootstrap];
        return bootstrap ? (CFDictionaryRef)CFBridgingRetain(bootstrap) : NULL;
    }
}


// Publish a short-lived heartbeat into the same App Group suite used by the host.
// Keep this Objective-C so LiveProcess does not need a second Swift runtime/target setup.
static dispatch_source_t znMemoryHeartbeatTimer;
static void ZNPublishLiveProcessMemorySnapshot(void) {
    NSString *groupID = [LCSharedUtils appGroupID];
    if (!groupID.length || [groupID isEqualToString:@"Unknown"]) return;
    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:groupID];
    if (!shared) return;

    struct mach_task_basic_info info = {0};
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    kern_return_t result = task_info(mach_task_self(), MACH_TASK_BASIC_INFO,
                                     (task_info_t)&info, &count);
    uint64_t resident = result == KERN_SUCCESS ? (uint64_t)info.resident_size : 0;
    NSDictionary *snapshot = @{
        @"timestamp": @(NSDate.date.timeIntervalSinceReferenceDate),
        @"origin": @"LiveProcess",
        @"physicalBytes": @(NSProcessInfo.processInfo.physicalMemory),
        @"residentBytes": @(resident),
        @"helperActive": @YES,
        @"statusNote": @"Active"
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
    if (data) {
        [shared setObject:data forKey:@"zn_library_memory_snapshot_v1"];
        [shared synchronize];
    }
}

// Record the entitlement actually attached to this running LiveProcess signature.
// Source .entitlements files are only requests; SecTask reads the current process signature.
static void ZNWriteAppGroupEntitlementDiagnostic(void) {
    @autoreleasepool {
        NSString *activeGroupID = [LCSharedUtils appGroupID] ?: @"Unknown";
        NSMutableArray<NSString *> *signedGroups = [NSMutableArray array];
        BOOL entitlementReadSucceeded = NO;
        BOOL entitlementArrayValid = NO;
        NSString *readError = nil;

        void *securityFramework = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
        ZNSecTaskCreateFromSelfFn createTask = securityFramework
            ? (ZNSecTaskCreateFromSelfFn)dlsym(securityFramework, "SecTaskCreateFromSelf") : NULL;
        ZNSecTaskCopyValueForEntitlementFn copyEntitlement = securityFramework
            ? (ZNSecTaskCopyValueForEntitlementFn)dlsym(securityFramework, "SecTaskCopyValueForEntitlement") : NULL;
        ZNSecTaskRef task = createTask ? createTask(kCFAllocatorDefault) : NULL;
        if (task && copyEntitlement) {
            CFErrorRef cfError = NULL;
            CFTypeRef value = copyEntitlement(
                task, CFSTR("com.apple.security.application-groups"), &cfError);
            if (value) {
                entitlementReadSucceeded = YES;
                if (CFGetTypeID(value) == CFArrayGetTypeID()) {
                    entitlementArrayValid = YES;
                    NSArray *groups = (__bridge NSArray *)value;
                    for (id item in groups) {
                        if ([item isKindOfClass:NSString.class]) [signedGroups addObject:item];
                    }
                } else {
                    readError = [NSString stringWithFormat:@"Unexpected entitlement value type: %@",
                                 CFBridgingRelease(CFCopyTypeIDDescription(CFGetTypeID(value)))];
                }
                CFRelease(value);
            } else if (cfError) {
                readError = [(__bridge NSError *)cfError localizedDescription] ?: @"Entitlement lookup returned NULL.";
            } else {
                readError = @"Entitlement lookup returned NULL (key may be absent).";
            }
            if (cfError) CFRelease(cfError);
            CFRelease(task);
        } else {
            readError = task ? @"SecTaskCopyValueForEntitlement is unavailable." : @"SecTaskCreateFromSelf is unavailable or failed.";
        }
        if (securityFramework) dlclose(securityFramework);

        BOOL hasActiveGroup = activeGroupID.length > 0 && ![activeGroupID isEqualToString:@"Unknown"];
        BOOL matched = entitlementReadSucceeded && entitlementArrayValid && hasActiveGroup &&
                       [signedGroups containsObject:activeGroupID];
        NSString *status = !entitlementReadSucceeded ? @"UNREADABLE" :
                           !entitlementArrayValid ? @"INVALID_TYPE" :
                           !hasActiveGroup ? @"NO_ACTIVE_GROUP" :
                           matched ? @"MATCH" : @"MISMATCH";
        NSMutableDictionary *report = [@{
            @"schemaVersion": @1,
            @"testName": @"ZN LiveProcess Signed App Group Entitlement",
            @"timestamp": @(NSDate.date.timeIntervalSince1970),
            @"pid": @(getpid()),
            @"bundleIdentifier": NSBundle.mainBundle.bundleIdentifier ?: @"Unknown",
            @"executionMode": @"LiveProcess",
            @"activeAppGroupID": activeGroupID,
            @"signedApplicationGroups": [signedGroups copy],
            @"entitlementReadSucceeded": @(entitlementReadSucceeded),
            @"entitlementArrayValid": @(entitlementArrayValid),
            @"appGroupEntitlementMatched": @(matched),
            @"status": status
        } mutableCopy];
        if (readError.length) report[@"readError"] = readError;

        NSError *jsonError = nil;
        NSData *json = [NSJSONSerialization dataWithJSONObject:report
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:&jsonError];
        if (!json) {
            NSLog(@"[ZNAppGroupEntitlement] JSON serialization failed: %@", jsonError);
            return;
        }

        NSURL *groupRoot = hasActiveGroup
            ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:activeGroupID]
            : nil;
        NSURL *directory = groupRoot
            ? [groupRoot URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES]
            : [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/StrataDiagnostics"] isDirectory:YES];
        NSError *directoryError = nil;
        [NSFileManager.defaultManager createDirectoryAtURL:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:&directoryError];
        NSURL *reportURL = [directory URLByAppendingPathComponent:@"app-group-entitlement.json"];
        NSError *writeError = nil;
        BOOL written = [json writeToURL:reportURL options:NSDataWritingAtomic error:&writeError];
        report[@"diagnosticWritten"] = @(written);
        report[@"diagnosticPath"] = reportURL.path ?: @"Unknown";
        if (!written) report[@"writeError"] = writeError.localizedDescription ?: @"Unable to write diagnostic file.";

        // Log the complete small JSON record as a fallback when the App Group
        // container is unavailable and the extension-local cache cannot be browsed.
        NSString *jsonText = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        NSLog(@"[ZNAppGroupEntitlement] %@", jsonText ?: @"JSON unavailable");
    }
}

static void ZNStartLiveProcessMemoryHeartbeat(void) {
    if (znMemoryHeartbeatTimer) return;
    znMemoryHeartbeatTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!znMemoryHeartbeatTimer) return;
    dispatch_source_set_timer(znMemoryHeartbeatTimer, dispatch_time(DISPATCH_TIME_NOW, 0), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(znMemoryHeartbeatTimer, ^{ ZNPublishLiveProcessMemorySnapshot(); });
    dispatch_resume(znMemoryHeartbeatTimer);
}

extern int LiveContainerMain(int argc, char *argv[]);
static char **_envp, **_apple = NULL;
int LiveProcessMain(int argc, char *argv[]) {
    // Let NSExtensionContext initialize, once it's done it will call CFRunLoopStop
    CFRunLoopRun();
    // Ensure app info is delivered
    NSDictionary *appInfo = LiveProcessHandler.retrievedAppInfo;
    NSCAssert(appInfo, @"Failed to retrieve app info");
    // SideStore owns the upstream Provider endpoint; the Library host receives
    // it over the separate nonce-validated rendezvous channel.
    ZNStartDonorProviderFromAppInfo(appInfo);
    ZNStartLiveProcessMemoryHeartbeat();
    ZNWriteAppGroupEntitlementDiagnostic();
    // The opt-in test must run before the guest extension is entered. The old
    // ordering returned from LCRunGuestExtension first, making this test path
    // unreachable for normal game launches.
    if ([appInfo[@"znRAMDonorTest"] boolValue]) {
        NSXPCListenerEndpoint *endpoint = appInfo[@"znRAMDonorEndpoint"];
        NSString *group = appInfo[@"strataDiagnosticsGroup"];
        if (endpoint && group.length) {
            dispatch_semaphore_t diagnosticsDone = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                ZNRunRAMDonorRuntimeTest(endpoint, group, appInfo[@"selected"]);
                dispatch_semaphore_signal(diagnosticsDone);
            });
            // Complete the bounded diagnostic before the guest starts allocating.
            // This suite proves XPC/shared-memory transport and lifecycle only; it
            // does not prove production game-heap backing or physical RAM donation.
            long waitResult = dispatch_semaphore_wait(diagnosticsDone,
                    dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC));
            if (waitResult != 0) {
                NSLog(@"[ZN Donor] device runtime diagnostics timed out.");
            }
            // Always release the one-shot gate so a failed/timed-out diagnostic
            // cannot prevent the normal guest bootstrap from continuing.
            [ZNLiveProcessDonorBootstrap markDiagnosticsCompleted];
            NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:group];
            [shared setBool:NO forKey:@"ZN_RAM_DONOR_TEST_ARMED"];
            [shared synchronize];
        } else {
            NSLog(@"[ZN Donor] runtime test was armed but its endpoint or App Group was missing.");
            if (group.length) {
                NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:group];
                [shared setBool:NO forKey:@"ZN_RAM_DONOR_TEST_ARMED"];
                [shared synchronize];
            }
            [ZNLiveProcessDonorBootstrap markDiagnosticsCompleted];
        }
    }

    NSDictionary *guestExtension = appInfo[@"LCGuestExtension"];
    if (guestExtension) {
        // Guest-extension launches return before LiveContainerMain. Start the
        // universal allocator here as well so the normal IPA guest path receives
        // its per-IPA arena and lazy Donor provider callback.
        BOOL guestAllocatorStarted = ZNUniversalAllocatorStartForGuest(appInfo);
        if ([appInfo[@"znRAMDonorEnabled"] boolValue] && !guestAllocatorStarted) {
            NSLog(@"[ZN Universal Allocator] Donor session unavailable; guest extension continues without Universal Allocator.");
        }
        int guestExtensionResult = LCRunGuestExtension(guestExtension, LiveProcessHandler.extensionContext);
        if (guestAllocatorStarted) ZNUniversalAllocatorStop();
        return guestExtensionResult;
    }

    // Check if we received a request to execute a custom payload
    NSString *customPayloadDylib = appInfo[@"customPayloadDylib"];
    if(customPayloadDylib) {
        void *handle = dlopen(customPayloadDylib.fileSystemRepresentation, RTLD_LAZY);
        NSCAssert(appInfo, @"Failed to load custom payload dylib at path: %@", customPayloadDylib);
        
        NSString *customPayloadEntry = appInfo[@"customPayloadEntry"];
        NSCAssert(customPayloadEntry, @"Missing customPayloadEntry");
        int (*payloadEntry)(int, char **, char **, char **) = dlsym(handle, customPayloadEntry.UTF8String);
        return payloadEntry(argc, argv, _envp, _apple);
    }
    

    // Set LiveContainer's home path
    setenv("LP_HOME_PATH", getenv("HOME"), 1);
    const char *overrideHomePath = [appInfo[@"lcHomePath"] fileSystemRepresentation];
    if(overrideHomePath) setenv("LC_HOME_PATH", overrideHomePath, 1);
    // Pass selected app info to user defaults
    NSUserDefaults *lcUserDefaults = NSUserDefaults.standardUserDefaults;
    [lcUserDefaults setObject:appInfo[@"hostUrlScheme"] forKey:@"hostUrlScheme"];
    [lcUserDefaults setObject:appInfo[@"launchAppUrlScheme"] forKey:@"launchAppUrlScheme"];
    [lcUserDefaults setObject:appInfo[@"selected"] forKey:@"selected"];
    [lcUserDefaults setObject:appInfo[@"selectedContainer"] forKey:@"selectedContainer"];
    
    bool access = false;
    NSArray* bookmarks = appInfo[@"bookmarks"];
    NSMutableArray<NSURL *>* bookmarkedUrls = [NSMutableArray array];
    for(int i = 0; i < bookmarks.count; i++) {
        bool isStale = false;
        NSError* error = nil;
        NSURL *url = [NSURL URLByResolvingBookmarkData:bookmarks[i] options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:&error];
        if (!url) {
            [LiveProcessHandler.extensionContext cancelRequestWithError:error ?: [NSError errorWithDomain:@"StrataRuntime" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Cannot resolve guest file access. Relaunch from the app library."}]];
            return 1;
        }
        [bookmarkedUrls addObject:url];
        access = [url startAccessingSecurityScopedResource];
    }
    
    NSString *runtimeName = appInfo[@"strataRuntimeName"];
    if (runtimeName.length) {
        bool shared = false;
        NSBundle *runtime = StrataFind32BitRuntime(runtimeName, [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")]], [LCSharedUtils appGroupPath]);
        if (!runtime.executablePath || ![NSFileManager.defaultManager isReadableFileAtPath:runtime.executablePath]) {
            [LiveProcessHandler.extensionContext cancelRequestWithError:[NSError errorWithDomain:@"StrataRuntime" code:4 userInfo:@{NSLocalizedDescriptionKey:@"The guest cannot read its selected 32-bit runtime after granting file access."}]];
            return 1;
        }
    }
    if ([appInfo[@"selected"] isEqualToString:@"builtinSideStore"]) {
        if(access && bookmarkedUrls.count > 0) {
            [lcUserDefaults setObject:bookmarkedUrls.firstObject.path forKey:@"specifiedSideStoreContainerPath"];
        }
        NSXPCListenerEndpoint* endpoint = appInfo[@"endpoint"];

        NSXPCConnection* connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RefreshServer)];
        connection.interruptionHandler = ^{
            NSLog(@"interrupted!!!");
        };
        
        [connection activate];
        
        NSObject<RefreshServer>* proxy = [connection remoteObjectProxy];
        LiveProcessSideStoreHandler.shared.server = proxy;
        LiveProcessSideStoreHandler.shared.connection = connection;
        
    }

    
    NSString *jitToken = appInfo[@"strataJITToken"];
    if (jitToken) {
        NSString *group = appInfo[@"strataJITGroup"];
        NSURL *root = group ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group] : nil;
        NSError *gateError = StrataWaitForGuestDebugger(jitToken, root, 360, ^BOOL(NSError **error) {
            unsigned int flags = 0;
            if (csops(getpid(), 0, &flags, sizeof(flags)) != 0) {
                *error = [NSError errorWithDomain:@"StrataJITGuest" code:13 userInfo:@{NSLocalizedDescriptionKey:@"Cannot read guest debugging status."}];
                return NO;
            }
            return (flags & CS_DEBUGGED) != 0;
        });
        if (gateError) {
            [LiveProcessHandler.extensionContext cancelRequestWithError:gateError];
            return 1;
        }
    }
    StrataStartGuestMemoryDiagnostics(appInfo[@"strataDiagnosticsGroup"], appInfo[@"selected"], appInfo[@"strataHostPID"]);
    BOOL universalAllocatorStarted = ZNUniversalAllocatorStartForGuest(appInfo);
    if ([appInfo[@"znRAMDonorEnabled"] boolValue] && !universalAllocatorStarted) {
        NSLog(@"[ZN Universal Allocator] Donor session unavailable; guest launch continues without Universal Allocator.");
    }
    int guestResult = LiveContainerMain(argc, argv);
    if (universalAllocatorStarted) ZNUniversalAllocatorStop();
    return guestResult;
}

// this is our fake UIApplicationMain called from _xpc_objc_uimain (xpc_main)
__attribute__((visibility("default")))
int UIApplicationMain(int argc, char * argv[], NSString * principalClassName, NSString * delegateClassName) {
    return LiveProcessMain(argc, argv);
}

// NSExtensionMain will load UIKit and call UIApplicationMain, so we need to redirect it to our fake one
static void* (*orig_dlopen)(void* dyldApiInstancePtr, const char* path, int mode);
static void* hook_dlopen(void* dyldApiInstancePtr, const char* path, int mode) {
    const char *UIKitFrameworkPath = "/System/Library/Frameworks/UIKit.framework/UIKit";
    if(path && !strncmp(path, UIKitFrameworkPath, strlen(UIKitFrameworkPath))) {
        // switch back to original dlopen
        performHookDyldApi("dlopen", 2, (void**)&orig_dlopen, orig_dlopen);
        // FIXME: may be incompatible with jailbreak tweaks?
        return RTLD_MAIN_ONLY;
    } else {
        __attribute__((musttail)) return orig_dlopen(dyldApiInstancePtr, path, mode);
    }
}

// Extension entry point
int NSExtensionMain(int argc, char *argv[], char *envp[], char *apple[]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
    method_setImplementation(class_getInstanceMethod(NSClassFromString(@"NSXPCDecoder"), @selector(_validateAllowedClass:forKey:allowingInvocations:)), (IMP)hook_do_nothing);
#pragma clang diagnostic pop
    // hook dlopen UIKit
    performHookDyldApi("dlopen", 2, (void**)&orig_dlopen, hook_dlopen);
    // call the real one
    _envp = envp;
    _apple = apple;
    int (*orig_NSExtensionMain)(int argc, char * argv[]) = dlsym(RTLD_NEXT, "NSExtensionMain");
    return orig_NSExtensionMain(argc, argv);
}
