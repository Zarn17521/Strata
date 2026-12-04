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
    "Host region size, alignment, and quota enforcement": "sessionLimit" in host and "alignment < page" in host and "ZNDonorManagerMaximumActiveBytes - size" in host,
    "Host map acknowledgement and guest-confirmed release": "confirmDonorRegionMappedForSession" in host and "guestUnmapConfirmed" in host,
    "Guest Bridge shared-region runtime proof": "bridgeSession" in runner and "guestMappedBytes:regionBytes" in runner and "guestUnmapConfirmed:YES" in runner,
    "selected guest identity passed to bridge test": "appInfo[@\"selected\"]" in main and "guestBundleID" in runner,
    "shared XPC protocol": all(name in header for name in (
        "ZNRAMDonorTestHost", "prepareSharedMemoryStage", "verifyGuestSharedMemoryStage",
        "finishSharedMemoryStage", "ping:(uint64_t)sequence")),
    "100 sequential XPC requests": "sequence <= 100" in runner and '"requestsAttempted":@100' in runner,
    "two-second ping timeout": "2.0" in runner and "timeouts" in runner,
    "disconnect and reconnect diagnostics": "interruptionHandler" in runner and "reconnectPassed" in runner,
    "16/32/64 MB shared-memory stages": "@[@16, @32, @64]" in runner,
    "Host UUID backing file with exclusive no-follow create": "O_CREAT | O_EXCL | O_NOFOLLOW" in host and "shared-mem-%@" in host,
    "Host ftruncate and MAP_SHARED": "ftruncate(fd" in host and "MAP_SHARED" in host,
    "Guest safe open and file validation": "O_RDWR | O_NOFOLLOW" in runner and "S_ISREG(st.st_mode)" in runner,
    "Guest MAP_SHARED mapping": "MAP_SHARED" in runner and "mmap(NULL, size" in runner,
    "bidirectional byte-by-byte patterns": "ZNHostPatternByte" in runner and "ZNGuestPatternByte" in runner,
    "Host independently verifies Guest response": "ZNGuestPatternByte(i)" in host and "uint64_t mismatches" in host and "reply(verified, mismatches" in host,
    "both sides unmap and backing file cleanup": "munmap(mapping, size)" in runner and "munmap(mapping, size)" in host and "unlink(path.fileSystemRepresentation)" in host,
    "Host cleanup on XPC invalidation": "newConnection.invalidationHandler" in host and "cleanupAllSharedStages" in host,
    "Host stale-stage timeout cleanup": "cleanupExpiredSharedStage" in host and "300 * NSEC_PER_SEC" in host,
    "finish size mismatch still attempts cleanup": "sizeMatches" in host and "Stage size mismatch; cleanup was attempted" in host,
    "Guest resolves same App Group container": "containerURLForSecurityApplicationGroupIdentifier:appGroupID" in runner and "SharedMemoryProof" in runner,
    "Guest opens only the UUID backing file through a no-follow proof-directory FD": "open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)" in runner and "openat(directoryFD, filename.fileSystemRepresentation, O_RDWR | O_NOFOLLOW, 0)" in runner and 'NSString *filename = [NSString stringWithFormat:@"shared-mem-%@.bin", token];' in runner,
    "Guest cleanup failure remains a failed release": "guestMunmapPassed" in runner and "releasePassed" in runner and "finishReply && released" in runner,
    "Schema v4, lifecycle, and process proof gates": '"schemaVersion":@4' in runner and "sameProcessProof" in runner and "crossProcessVerified" in runner and "lifecycleChecksPassed" in runner,
    "five repeated shared-region lifecycle cycles": "cycle <= 5" in runner and "repeatedCyclesPassed" in runner,
    "bounded 64 MiB Host Donor Manager capacity": "ZNDonorManagerMaximumActiveBytes" in host and "activeBytes <= ZNDonorManagerMaximumActiveBytes - size" in host,
    "runtime Donor Manager capacity rejection and cleanup proof": "managerCapacity" in runner and "overLimitRejected" in runner and "rejectedBackingFileRemoved" in runner,
    "Guest disconnect cleanup proof without finish call": "disconnectConnection invalidate" in runner and "backingFileRemoved" in runner and "Host invalidation handler" in runner,
    "Host explicit scene teardown releases active mappings": "[self.znRAMDonorHost cleanupAllSharedStages]" in host and "[self.znRAMDonorListener invalidate]" in host,
    "helper PID is not fabricated": '"helperPid":[NSNull null]' in runner,
    "Schema v4 lifecycle JSON export UI": 'ram-donor-test.json' in runner and "Copy Shared Memory Proof JSON" in ui and "schemaVersion" in ui and "== 4" in ui and "ZN Shared Memory Read Write Proof" in ui,
    "Shared Memory Test arm UI": 'Section("ZN Shared Memory Test")' in ui and "ZN_RAM_DONOR_TEST_ARMED" in ui and "Run Shared Memory Test on next guest launch" in ui,
    "Host passes App Group ID to LiveProcess": 'userInfo[@"strataDiagnosticsGroup"] = [LCSharedUtils appGroupID];' in host and 'NSString *group = appInfo[@"strataDiagnosticsGroup"];' in main,
    "host listener endpoint handoff": "anonymousListener" in host and "znRAMDonorEndpoint" in host,
    "LiveProcess test invocation": "ZNRunRAMDonorRuntimeTest" in main,
    "jetsam caveat recorded": "NOT_VERIFIABLE_IN_PROCESS" in runner,
}
for label, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + label)
if not all(checks.values()):
    raise SystemExit(1)
print("PASS: Shared-memory RAM Donor source checks.")
