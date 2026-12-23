# ZN Universal Allocator v1

## Scope
This is a runtime-neutral allocator core. It does not claim that every third-party IPA malloc/calloc/realloc/free/mmap call is automatically intercepted. Existing IPAs use Donor memory only when a compatible runtime adapter explicitly routes eligible allocation paths through this ABI.

## Architecture
- SideStore remains the Donor Provider and owns region creation and quota decisions.
- ZN's Library remains the broker/manager and authenticates Guest sessions over the existing XPC bridge.
- The Guest process maps Provider-created App Group regions and attaches them to one process-local Global Allocator.
- The Global Allocator owns a shared free-space pool within that Guest process.
- Each IPA receives a separate ZNArena with bundle ID, launch-instance ID, and quota. Allocated blocks carry an owning arena ID; cross-arena frees are rejected.
- Runtime adapters implement ZNRuntimeAdapterV1 and explicitly route supported runtime allocation paths to the arena API.

## Allocation and lazy mapping
zn_malloc, zn_calloc, zn_realloc, and zn_free operate on a specific ZNArena. The allocator never calls system free on a pointer it does not own. A failed realloc leaves the old allocation intact.
The region-provider callback is invoked only when the current pool cannot satisfy an allocation. It runs outside the allocator lock and must map and attach a Donor region before returning success. Arena metadata can therefore be created at IPA launch without mapping Donor memory for apps that never request it.

## Region lifecycle
zn_allocator_attach_region accepts a caller-owned mapped region and initializes allocator metadata in that mapping. The core does not perform App Group lookup, XPC, mmap, munmap, or Provider release. Those operations belong to the Guest bridge/session layer.
Normal zn_allocator_detach_region succeeds only when the region is fully free and coalesced. The caller then performs munmap and explicit Provider release acknowledgement. zn_allocator_destroy is process-teardown only: it frees local metadata and never unmaps caller-owned mappings.

## Isolation and sharing
Arena quotas and pointer ownership are enforced in the allocator. Arenas in one Guest process still share an address space; this is allocation isolation, not a security boundary against hostile code in that process. Cross-process or cross-arena sharing must use an explicitly authorized shared-region handle and offsets, never raw pointers. Explicit shared handles are outside v1.

## Priority and pressure
The core allocates only from attached Donor regions. Runtime adapters decide which allocation classes are eligible and must retain system-allocator fallback for unsupported or failed allocations. Do not globally redirect all malloc/mmap calls. Memory pressure may reclaim only fully free regions; it must never revoke live allocations.

## Telemetry
ZNAllocatorStats exposes aggregate region, allocated, free, largest-free-block, fragmentation, failure, arena, and reclaimable-region counters. ZNArenaStats exposes per-IPA bundle/instance identity, quota, usage, peak, allocation/free counts, and a view of free capacity in the shared pool. The snapshot API enumerates every arena for per-app telemetry. These counters describe allocator-owned allocations, not total process footprint or physical RAM residency.

## Implemented on codex/universal-allocator-core-v1
- Global pool allocator core with block splitting/coalescing, per-IPA quota and pointer ownership checks, lazy region-provider callback, and safe detach of fully free regions.
- Versioned generic runtime adapter ABI plus a built-in native C adapter descriptor.
- Guest session manager opens the existing authenticated Guest Bridge session at IPA launch, creates the per-IPA Arena, maps a Provider region only when an eligible adapter first allocates, confirms map acknowledgement, and releases mappings/session at guest exit.
- Universal telemetry writes aggregate pool counters and enumerated per-IPA usage to the App Group diagnostics directory.
- iOS memory-warning handling attempts to reclaim only fully free regions. Live blocks are never revoked.
- Portable C unit tests compile with clang and pass in GitHub Actions on the implementation commit.

## Remaining validation gates
1. Compile the full iOS LiveProcess target to validate the Objective-C/XPC session integration; no IPA archive has been produced.
2. Integrate and test at least one real non-native runtime adapter at a documented allocation boundary.
3. Existing arbitrary IPAs are not automatically redirected: they must have a compatible adapter or explicit API integration. No global malloc/mmap interposition is enabled.
4. Test concurrency, quota exhaustion, fragmentation, realloc failure, pressure reclaim, app exit, and repeated launch cycles on device.
5. Validate physical page residency and jetsam separately. A mapped region or allocator counter is not proof of additional physical RAM.
