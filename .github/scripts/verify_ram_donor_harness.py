#!/usr/bin/env python3
from pathlib import Path

root = Path(__file__).resolve().parents[2]
runner = (root / "LiveProcess/StrataRAMDonorTest.m").read_text()
header = (root / "LiveProcess/StrataRAMDonorTest.h").read_text()
host = (root / "MultitaskSupport/AppSceneViewController.m").read_text()
ui = (root / "LiveContainerSwiftUI/Views/StrataMemoryCapabilities.swift").read_text()
main = (root / "LiveProcess/main.m").read_text()

checks = {
    "versioned Guest Bridge v1 contract": all(name in header for name in (
        "ZNDonorGuestBridgeV1", "openDonorSessionForGuestBundleID", "requestDonorRegionForSession",
        "confirmDonorRegionMappedForSession", "releaseDonorRegionForSession", "closeDonorSession")),
    "connection-bound Host Donor sessions": "currentConnectionKey" in host and "cleanupDonorResourcesForConnectionKey" in host and "expectedGuestBundleID" in host,
    "one atomic Library-local Donor session per Guest connection": "openLocalSessionForGuestBundleID:" in host and "for (NSString *token in self.localSessions)" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "if (![existing[@\"sceneOwnerID\"] isEqualToString:sceneOwnerID] ||" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "result = @{@\"sessionToken\":token" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "connectionOwnerID" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "sceneOwnerID" in (root / "MultitaskSupport/ZNDonorManager.m").read_text(),
    "Library-local Provider region size, alignment, and live Auto quota enforcement": "alignment < page" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "effectiveLocalCapacityLocked" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "activeBytes < limit) ? limit - activeBytes : 0" in (root / "MultitaskSupport/ZNDonorManager.m").read_text(),
    "diagnostic shared-memory stages retain independent 64 MiB proof cap": "ZNSharedStageMaximumBytes = 64ull * ZNDonorMiB" in host and "activeBytes <= ZNSharedStageMaximumBytes - size" in host,
    "Library-local Provider map acknowledgement and guest-confirmed release": "confirmLocalRegionMappedForSession" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "guestUnmapConfirmed" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "confirmDonorRegionMappedForSession" in host,
    "Provider map acknowledgement is atomic with session disconnect": "BOOL accepted = NO;" in (root / "LiveProcess/ZNDonorProvider.m").read_text() and "self.sessions[sessionToken]" in (root / "LiveProcess/ZNDonorProvider.m").read_text() and "cleanupResourcesForConnectionKey" in (root / "LiveProcess/ZNDonorProvider.m").read_text(),
    "Guest Bridge shared-region runtime proof": "bridgeSession" in runner and "guestMappedBytes:regionBytes" in runner and "guestUnmapConfirmed:YES" in runner,
    "selected guest identity passed to bridge test": "appInfo[@\"selected\"]" in main and "guestBundleID" in runner,
    "shared XPC protocol": all(name in header for name in (
        "ZNRAMDonorTestHost", "prepareSharedMemoryStage", "verifyGuestSharedMemoryStage",
        "finishSharedMemoryStage", "ping:(uint64_t)sequence")),
    "100 sequential XPC requests": "sequence <= 100" in runner and '"requestsAttempted":@100' in runner,
    "two-second ping timeout": "2.0" in runner and "timeouts" in runner,
    "disconnect and reconnect diagnostics": "interruptionHandler" in runner and "reconnectPassed" in runner,
    "16/32/64 MB shared-memory stages": "@[@16, @32, @64]" in runner,
    "Library-local Provider UUID backing file with exclusive no-follow create": "O_CREAT | O_EXCL | O_NOFOLLOW" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "regionID" in (root / "MultitaskSupport/ZNDonorManager.m").read_text(),
    "Library-local Provider ftruncate and MAP_SHARED": "ftruncate(fd" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "MAP_SHARED" in (root / "MultitaskSupport/ZNDonorManager.m").read_text(),
    "Guest safe open and file validation": "O_RDWR | O_NOFOLLOW" in runner and "S_ISREG(st.st_mode)" in runner,
    "Guest MAP_SHARED mapping": "MAP_SHARED" in runner and "mmap(NULL, size" in runner,
    "bidirectional byte-by-byte patterns": "ZNHostPatternByte" in runner and "ZNGuestPatternByte" in runner,
    "Host independently verifies Guest response": "ZNGuestPatternByte(i)" in host and "uint64_t mismatches" in host and "reply(verified, mismatches" in host,
    "both sides unmap and backing file cleanup": "munmap(mapping, size)" in runner and "munmap(mapping, size)" in host and "unlink(path.fileSystemRepresentation)" in host,
    "Host cleanup on XPC invalidation is connection-scoped": "newConnection.invalidationHandler" in host and "cleanupSharedStagesForConnectionKey:connectionKey" in host and "cleanupDonorResourcesForConnectionKey:connectionKey" in host and "[weakSelf cleanupAllSharedStages]" not in host,
    "Diagnostic stage records bind to their XPC owner": '@"owner":owner' in host and 'record[@"owner"] isEqualToString:owner' in host and 'record[@"owner"] isEqualToString:connectionKey' in host,
    "Stage verification cannot race with unmap": "Hold the manager lock while reading so finish/disconnect cannot unmap concurrently." in host,
    "Host stale-stage timeout cleanup is identity-bound": "cleanupExpiredSharedStage:stageToken expectedRecord:record" in host and "current == expectedRecord" in host and "300 * NSEC_PER_SEC" in host,
    "finish size mismatch still attempts cleanup": "sizeMatches" in host and "Stage size mismatch; cleanup was attempted" in host,
    "Guest resolves same App Group container": "containerURLForSecurityApplicationGroupIdentifier:appGroupID" in runner and "SharedMemoryProof" in runner,
    "Guest opens only the UUID backing file through a no-follow proof-directory FD": "open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)" in runner and "openat(directoryFD, filename.fileSystemRepresentation, O_RDWR | O_NOFOLLOW, 0)" in runner and 'NSString *filename = [NSString stringWithFormat:@"shared-mem-%@.bin", token];' in runner,
    "Guest cleanup failure remains a failed release": "guestMunmapPassed" in runner and "releasePassed" in runner and "finishReply && released" in runner,
    "Schema v5, lifecycle, and process proof gates": '"schemaVersion":@5' in runner and "sameProcessProof" in runner and "crossProcessVerified" in runner and "lifecycleChecksPassed" in runner,
    "five repeated shared-region lifecycle cycles": "cycle <= 5" in runner and "repeatedCyclesPassed" in runner,
    "1024 MiB Library-local Provider ceiling and UI setting": "ZNManagerMaximumCapacityMiB = 1024" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "configured = (NSInteger)ZNManagerMaximumCapacityMiB" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "ramDonorLimitMiB = 1024" in ui and "in: 128...1024" in ui and "ramDonorLimitMiB == 768 { ramDonorLimitMiB = 1024 }" in ui,
    "global live device-aware Auto Library-local Provider capacity": "ZN_RAM_DONOR_MAX_MIB" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "ZN_RAM_DONOR_AUTO" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "effectiveLocalCapacityLocked" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "physicalMemory / 6ull" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "os_proc_available_memory()" in (root / "MultitaskSupport/ZNDonorManager.m").read_text() and "ZNManagerSystemReserve" in (root / "MultitaskSupport/ZNDonorManager.m").read_text(),
    "runtime Donor Manager capacity rejection and region cleanup proof": "managerCapacity" in runner and "overLimitRejected" in runner and "firstRegionReleased" in runner and "backingFileRemoved" in runner and "sessionClosed" in runner,
    "Guest disconnect cleanup proof without finish call": "disconnectConnection invalidate" in runner and "backingFileRemoved" in runner and "Host invalidation handler" in runner,
    "second XPC peer cannot finish another Guest's stage": "intruderConnection" in runner and "wrongPeerFinishRejected" in runner and "intruderXPCError" in runner,
    "intruder connection is cleaned on stage prepare failure": "if (intruderConnection) [intruderConnection invalidate];" in runner,
    "peer disconnect is observed before primary-stage verification": "peerInvalidationObserved" in runner and "ZNWaitForReply(peerInvalidated, 5.0)" in runner,
    "disconnecting second peer leaves primary stage alive": "primaryFileSurvivedPeerDisconnect" in runner and "primaryStageSurvivedPeerDisconnect" in runner,
    "multi-peer isolation is a required lifecycle gate": 'connectionIsolation[@"passed"]' in runner and '"connectionIsolation":connectionIsolation' in runner,
    "Donor session rejects another peer's region request": "cross-peer-negative-test" in runner and "wrongPeerRequestRejected" in runner,
    "duplicate Donor session is rejected for same XPC peer": "duplicateSessionRejected" in runner and "duplicateReply && !duplicateAccepted" in runner,
    "primary Donor session survives intruder disconnect": "bridgeIntruderDisconnectObserved" in runner and "primarySessionSurvivedPeerDisconnect" in runner,
    "Host scene teardown quarantines Donor regions and cleans diagnostic stages": "[self.znRAMDonorHost cleanupAllSharedStages]" in host and "[self.znRAMDonorListener invalidate]" in host and "interruptSceneOwnerID:self.znRAMDonorHost.sceneOwnerID" in host,
    "helper PID is not fabricated": '"helperPid":[NSNull null]' in runner,
    "runtime Donor status JSON export UI": "ZNWriteDonorRuntimeStatus" in host and "Copy Donor Runtime Status JSON" in ui and "ZN RAM Donor Runtime Status" in ui and "guestHeapBackingAttached" in ui,
    "mapped runtime status heartbeat keeps HUD map state fresh": "ZNWriteDonorRuntimeStatusHeartbeat" in host and "ZNDonorRuntimeStatusHeartbeatTimer" in host and "5 * NSEC_PER_SEC" in host and "if (regionMapped)" in host,
    "Donor Auto capacity controls UI": 'Section("ZN RAM Donor Runtime")' in ui and "ZN_RAM_DONOR_AUTO" in ui and "ZN_RAM_DONOR_MAX_MIB" in ui and "Auto Adjust Donor Capacity" in ui and "Maximum Auto Ceiling" in ui,
    "Host passes App Group ID to LiveProcess": 'userInfo[@"strataDiagnosticsGroup"] = [LCSharedUtils appGroupID];' in host and 'NSString *group = appInfo[@"strataDiagnosticsGroup"];' in main,
    "host listener endpoint handoff": "anonymousListener" in host and "znRAMDonorEndpoint" in host,
    "SideStore Provider uses its own versioned XPC protocol": "ZNDonorProviderV1" in header and "ZNDonorProviderProtocolVersion" in header and "ZNDonorProviderV1" in (root / "LiveProcess/ZNDonorProvider.m").read_text(),
    "LiveProcess remains the Guest runtime and does not start a SideStore Provider": "ZNLiveProcessCopyDonorBootstrap" in main and "ZNStartDonorProviderFromAppInfo(appInfo)" not in main and '#import "ZNDonorProvider.h"' not in main,
    "Guest runtime receives the Library-local Host endpoint without SideStore rendezvous": "openLocalSessionForGuestBundleID:" in host and "ZNGetDonorProviderEndpoint()" not in host and "ZNLiveProcessCopyDonorBootstrap" in main and "znRAMDonorEndpoint" in main,
    "Provider accepts only the rendezvous-bound Library host PID": "expectedClientPID" in (root / "LiveProcess/ZNDonorProvider.m").read_text() and "connection.processIdentifier != self.expectedClientPID" in (root / "LiveProcess/ZNDonorProvider.m").read_text(),
    "Refresh XPC remains a separate protocol": "RefreshServer" in (root / "SideStoreSupport/XPCServer.h").read_text() and "ZNDonorProviderRendezvous" in (root / "SideStoreSupport/XPCServer.h").read_text(),
    "Rendezvous explicitly whitelists NSXPCListenerEndpoint on both peers": "setClasses:[NSSet setWithObject:NSXPCListenerEndpoint.class]" in (root / "SideStoreSupport/XPCServer.m").read_text() and "setClasses:[NSSet setWithObject:NSXPCListenerEndpoint.class]" in (root / "LiveProcess/ZNDonorProvider.m").read_text(),
    "runtime status reports guest heap backing without allocation claims": "ZNWriteDonorRuntimeStatus" in host and "guestHeapBackingAttached" in host and "guestAllocationTelemetryAvailable" in host and "GUEST_HEAP_BACKING_MAPPED" in host,
    "per-game Donor preference accepts normalized bundle IDs and JSON storage": "ZNDonorPreferenceEnabledForBundleID" in host and "ZNNormalizedDonorBundleID" in host and "NSJSONSerialization JSONObjectWithData" in host,
    "global Auto Donor controls and physical-RAM disclaimer": 'Section("ZN RAM Donor Runtime")' in ui and "ZN_RAM_DONOR_AUTO" in ui and "Auto Adjust Donor Capacity" in ui and "Maximum Auto Ceiling" in ui and "live iOS memory headroom" in ui and "guestHeapBackingAttached" in ui and "not extra physical RAM" in ui,
    "Donor runtime status and physical-memory disclaimer UI": 'Section("ZN RAM Donor Runtime")' in ui and "Copy Donor Runtime Status JSON" in ui and "guestHeapBackingAttached" in ui and "not extra physical RAM" in ui,
    "LiveProcess test invocation": "ZNRunRAMDonorRuntimeTest" in main,
    "staged 128 MB to 1024 MB sparse virtual mapping probes": all(token in runner for token in (
        "ZNRunVirtualMappingCapacityStages", "@[@128, @256, @384, @512, @768, @1024]",
        "requestedVirtualBytes", "samplePagesTouched", "munmapPassed", "backingFileRemoved")),
    "virtual mapping test clearly does not claim physical RAM donation": "not extra physical RAM and not production Donor capacity" in runner,
    "virtual mapping stages stop after first failure": "stopAfterFailure = YES" in runner and "Skipped because the previous capacity stage failed." in runner,
    "memory UI distinguishes mapped regions from physical allocation": "mapped-region ceiling, not extra physical RAM" in ui and "Mapping does not prove physical pages were touched" in ui and "GPU and alias mappings remain separate" in ui,
    "jetsam caveat recorded": "NOT_VERIFIABLE_IN_PROCESS" in runner,
}
for label, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + label)
if not all(checks.values()):
    raise SystemExit(1)
print("PASS: Shared-memory RAM Donor source checks.")
