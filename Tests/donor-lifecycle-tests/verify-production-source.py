from pathlib import Path

host = Path("MultitaskSupport/AppSceneViewController.m").read_text()
provider = Path("LiveProcess/ZNDonorProvider.m").read_text()
contract = Path("Shared/ZNDonorRegionLifecycle.h").read_text()
manager_header = Path("MultitaskSupport/ZNDonorManager.h").read_text()
manager_impl = Path("MultitaskSupport/ZNDonorManager.m").read_text()
guest_memory_header = Path("LiveProcess/StrataGuestMemory.h").read_text()
guest_memory_impl = Path("LiveProcess/StrataGuestMemory.m").read_text()

assert '#import "../Shared/ZNDonorRegionLifecycle.h"' in host
assert '#import "../Shared/ZNDonorRegionLifecycle.h"' in provider
assert "newConnection.processIdentifier != expectedPID" in host
assert "self.znRAMDonorHost.expectedGuestPID = self.pid;" in host
assert "self.znRAMDonorHost.expectedGuestPID = ownPID;" in host
assert "ZNDonorRegionEventDisconnected" in manager_impl
assert "ZNDonorRegionEventHostInterrupted" in manager_impl
assert "ZNDonorRegionEventDisconnected" in provider
assert "ZNDonorRegionEventGuestUnmapAcknowledged" in provider
assert "if (ZNDonorRegionMayRelease(state))" in provider

# Disconnect cleanup must quarantine, not unlink or munmap Guest-shared files.
host_cleanup = host.rsplit("- (void)cleanupDonorResourcesForConnectionKey:", 1)[1].split("- (NSXPCConnection *)providerConnectionForCurrentGuest", 1)[0]
assert "unlink(" not in host_cleanup
assert "cleanupRecord:" not in host_cleanup
provider_cleanup = provider.rsplit("- (void)cleanupResourcesForConnectionKey:", 1)[1].split("@end", 1)[0]
assert "[self cleanupRecord:" not in provider_cleanup
assert "ZNDonorRegionEventDisconnected" in provider_cleanup

# Host interruption preserves donor region records; only local diagnostic stages are torn down.
all_cleanup = host.rsplit("- (void)cleanupAllSharedStages", 1)[1].split("\n}", 1)[0]
assert "[self.providerRegions removeAllObjects]" not in all_cleanup
assert "unlink(path.fileSystemRepresentation)" not in all_cleanup

for required in ("ZNDonorRegionStateOrphanPending", "ZNDonorRegionStateSafeToRelease",
                 "ZNDonorRegionStateUnknown", "ZNDonorRegionStateReleased"):
    assert required in contract

# A Provider MAP_ACK is not independent proof that the region backs the real
# Guest heap or that allocator hooks are using it.
assert "guestHeapBackingMapAcknowledged" in host
assert "guestHeapBackingClaimedBytes" in host
assert "guestHeapBackingVerified = NO" in host
assert '@"guestHeapBackingAttached": @(guestHeapBackingVerified)' in host
assert '@"guestHeapBackingBytes": @(guestHeapBackingVerified ? mappedBytes : 0)' in host

# Guest allocator telemetry is an explicit hook contract. It must never infer
# Donor allocation usage from mmap size or process footprint.
for symbol in ("ZNDonorGuestHeapDidAttach", "ZNDonorGuestHeapSetAllocatorHooksReady",
               "ZNDonorGuestHeapRecordAllocation", "ZNDonorGuestHeapRecordFree",
               "ZNDonorGuestHeapPublishTelemetry"):
    assert symbol in guest_memory_header and symbol in guest_memory_impl
for field in ("allocationTelemetryAvailable", "donorRegionBytes", "donorAllocatedBytes",
              "donorPeakAllocatedBytes", "donorAllocationCount", "donorFreeCount",
              "allocationEventsOutsideDonorRegion", "invalidFreeEvents"):
    assert field in guest_memory_impl
assert "usableBytes <= znHeapRegionBytes - offset" in guest_memory_impl
assert "usableBytes <= UINT64_MAX - znHeapAllocatedBytes" in guest_memory_impl
assert "Counts only allocations/frees explicitly reported by the guest allocator hooks" in guest_memory_impl

# Process-lifetime Manager must own donor connection and region state, with per-scene/per-connection isolation.
assert '#import "ZNDonorManager.h"' in host
assert "self.providerConnections" not in host and "self.providerRegions" not in host
assert "sceneOwnerID" in host and "processGenerationID" in host
assert "ZNDonorCurrentProcessGenerationID" in host
assert "interruptSceneOwnerID:self.znRAMDonorHost.sceneOwnerID" in host
# Objective-C selectors are split across source lines; normalize whitespace
# before checking the complete selector/argument sequence.
host_compact = "".join(host.split())
assert "markConnectionDisconnected:connectionKeysceneOwnerID:self.sceneOwnerID" in host_compact
assert "regionRecordForID:regionIDsceneOwnerID:self.sceneOwnerID" in host_compact
assert "dispatch_queue_create(\"com.zn.ramdonor.manager.state\", DISPATCH_QUEUE_SERIAL)" in manager_impl
assert "ZNDonorRegionEventProviderRestarted" in manager_impl
assert "recoveredAfterManagerRestart" in manager_impl
assert "connectionOwners" in manager_impl
assert "sceneOwnerID" in manager_impl and "connectionOwnerID" in manager_impl
assert "[connection invalidate]" in manager_impl
assert "ZNDonorRegionMayRelease(state)" in manager_impl
assert "region-ownership.json" in manager_impl
assert "completeReleaseForRegionID:" in manager_header
assert "markConnectionDisconnected:" in manager_header
assert "markProviderConnectionInvalidatedForSceneOwnerID:" in manager_header

# The Guest Bridge now talks directly to the Library-local Provider; SideStore rendezvous is not on the runtime RAM path.
for call in ("openLocalSessionForGuestBundleID:", "allocateLocalRegionForSession:",
             "confirmLocalRegionMappedForSession:", "releaseLocalRegionForSession:",
             "closeLocalSession:"):
    assert call in host
assert "ZNGetDonorProviderEndpoint()" not in host
live_process_main = Path("LiveProcess/main.m").read_text()
assert "ZNStartDonorProviderFromAppInfo(appInfo)" not in live_process_main
assert '#import "ZNDonorProvider.h"' not in live_process_main
assert "SideStore RAM Donor Provider is unavailable" not in host
# Library-local Provider authority owns session, quota, App Group region files and mappings.
for api in ("openLocalSessionForGuestBundleID:", "allocateLocalRegionForSession:",
            "confirmLocalRegionMappedForSession:", "releaseLocalRegionForSession:",
            "closeLocalSession:"):
    assert api in manager_header and api in manager_impl
assert "localSessions" in manager_impl
assert "effectiveLocalCapacityLocked" in manager_impl
assert "os_proc_available_memory()" in manager_impl
assert "ZNManagerSystemReserve" in manager_impl
assert "O_CREAT | O_EXCL | O_NOFOLLOW" in manager_impl
assert "ftruncate(fd, (off_t)size)" in manager_impl
assert "MAP_SHARED" in manager_impl
assert "activeBytes < limit) ? limit - activeBytes : 0" in manager_impl
assert "ZNDonorGuestProcessHasExited" in manager_impl
assert "ZNDonorRegionEventGuestProcessExitConfirmed" in manager_impl
assert "UINT64_MAX - activeBytes" in manager_impl
assert "ZNDonorRegionEventGuestUnmapAcknowledged" in manager_impl
assert "if (!ZNDonorRegionMayRelease(next)) return;" in manager_impl
assert "- (void)cleanupLocalRegionRecord:(NSDictionary *)record" in manager_impl
assert "if (fdNumber)" in manager_impl
release_method = manager_impl.split("- (BOOL)releaseLocalRegionForSession:", 1)[1].split("- (BOOL)closeLocalSession:", 1)[0]
assert release_method.index("[self persistRegionsLocked]") < release_method.index("[self cleanupLocalRegionRecord:candidate]")
assert release_method.index("[self cleanupLocalRegionRecord:candidate]") < release_method.rindex("[self persistRegionsLocked]")
assert 'if (![session[@"sceneOwnerID"] isEqualToString:sceneOwnerID] ||' in manager_impl
assert '![session[@"connectionOwnerID"] isEqualToString:connectionOwnerID]) return;' in manager_impl
assert 'orphanSession[@"sceneInterrupted"] = @YES' in manager_impl
assert 'orphanSession[@"disconnected"] = @YES' in manager_impl
assert "if (hasOwnedRegion)" in manager_impl
assert "orphanSession[@\"sceneInterrupted\"] = @YES" in manager_impl
assert "orphanSession[@\"disconnected\"] = @YES" in manager_impl
scene_cleanup = manager_impl.split("- (NSUInteger)interruptSceneOwnerID:", 1)[1].split("- (NSArray<NSDictionary<NSString *,id> *> *)regionSnapshotForSceneOwnerID:", 1)[0]
assert 'if (![record[@"sceneOwnerID"] isEqualToString:sceneOwnerID]) continue;' in scene_cleanup
assert 'hasPrefix:prefix' in scene_cleanup
connection_cleanup = manager_impl.split("- (NSUInteger)markConnectionDisconnected:", 1)[1].split("- (NSUInteger)interruptSceneOwnerID:", 1)[0]
assert 'record[@"connectionOwnerID"]' in connection_cleanup
assert 'record[@"sceneOwnerID"]' in connection_cleanup
provider_disconnect = manager_impl.split("- (NSUInteger)markProviderConnectionInvalidatedForSceneOwnerID:", 1)[1].split("- (BOOL)upsertRegionRecord:", 1)[0]
assert "ZNDonorRegionEventDisconnected" in provider_disconnect
assert 'record[@"providerConnectionInvalidated"] = @YES' in provider_disconnect


# The Library-local Provider/Manager publishes the files the HUD reads.
for needle in ('donor-provider-status.json', 'donor-guest-memory.json', 'REGISTERED_WITH_LIBRARY',
               'MINCORE_MODIFIED_OTHER', '__attribute__((constructor))'):
    assert needle in manager_impl, needle

# XPC shmem probe: diagnostic only, runs from the armed one-time test.
probe = Path("LiveProcess/ZNDonorShmemProbe.m").read_text()
envelope = Path("Shared/ZNDonorShmemEnvelope.h").read_text()
assert "xpc_shmem_create" in envelope and "xpc_shmem_map" in envelope
assert "ZNDonorAllowShmemClasses" in host and "ZNDonorAllowShmemClasses" in probe
assert "prepareShmemProbeVariant:" in host and "donor-shmem-probe.json" in probe
assert "ZNRunDonorShmemProbe(endpoint, group)" in Path("LiveProcess/main.m").read_text()
assert "allocateLocalRegionForSession" not in probe

print("PASS: Donor lifecycle and guest heap telemetry production-source invariants")
