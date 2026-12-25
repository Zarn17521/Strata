# Zn Self-Hosted Donor: Phase 1 Extraction Contract

Date: 2026-12-26
Branch: codex/sidestore-donor-provider-v1
Status: additional static audit; no production code changed and no build/device PASS is claimed.

## Confirmed implementation seams

### Guest Bridge frontend

File: `MultitaskSupport/AppSceneViewController.m`

- `ZNRAMDonorHost` implements `ZNDonorGuestBridgeV1`.
- The scene creates an anonymous listener, exports the host, and passes its endpoint through `userInfo[@"znRAMDonorEndpoint"]`.
- The listener authenticates the connecting PID against `expectedGuestPID`.
- Session open additionally validates the selected Guest bundle ID and Guest Bridge protocol version.
- The current frontend forwards each Provider operation through `ZNGetDonorProviderEndpoint()` and a per-Guest `NSXPCConnection`.
- The scene owns the host and listener. `appTerminationCleanUp` cleans diagnostic shared stages, invalidates the listener, then releases `znRAMDonorHost`.
- The host's `sharedStages`, `providerConnections`, and `providerRegions` dictionaries are instance state. They are not a process-lifetime ownership registry.

### Provider backend

File: `LiveProcess/ZNDonorProvider.m`

- `ZNDonorProviderService` implements the current Provider policy and region backend.
- It authenticates the Library PID, creates sessions keyed to the Library XPC connection, and enforces one session per Library connection/Guest identity.
- Region allocation validates sizes/alignment/purpose, subtracts active and quarantined region sizes, creates UUID-named files using directory-relative `openat` with `O_NOFOLLOW` and `O_EXCL`, sizes them, and creates a host `MAP_SHARED` mapping.
- It rechecks the effective capacity while reserving the region to close concurrent quota races.
- A mapping acknowledgement checks the reported byte count against the region size. It remains an acknowledgement, not independent proof of the Guest's mapping or heap use.
- Disconnect quarantines the Provider's region records. It does not unlink those regions merely because the XPC connection ended.
- The Provider's session and region registries are also in-memory. Moving this implementation into Library without adding restart reconciliation would transfer, not solve, that lifecycle limitation.

### Shared lifecycle contract

File: `Shared/ZNDonorRegionLifecycle.h`

- The existing shared transition helper already defines Active, OrphanPending, SafeToRelease, Released, and Unknown.
- Disconnect/interruption leads to OrphanPending.
- Explicit Guest unmap acknowledgement or independently verified exact-process exit is required before SafeToRelease.
- Identity uncertainty or Provider restart leads to Unknown.
- Only SafeToRelease may be released.

## Required first implementation boundary

Do not start by deleting the SideStore Provider or changing the Guest Bridge protocol.

The first production refactor should introduce a Library-process-owned manager with these boundaries:

1. **Process lifetime:** one strong coordinator initialized by the Library application process, not by an individual scene or view controller.
2. **Serialized ownership:** all session/region mutations run on one serial queue or actor. Avoid independently synchronized dictionaries split between the frontend and backend.
3. **Frontend identity:** the Guest Bridge keeps its existing PID and Bundle ID checks. Each accepted connection receives a fresh connection identity and session authorization.
4. **Backend identity:** every operation validates connection identity, session UUID, Guest Bundle ID, region UUID, and generation. A stale callback must not mutate a newer session.
5. **Region ownership:** the manager owns the backing fd, host mapping, file path, quota reservation, and lifecycle record for the full region lifetime.
6. **Crash recovery:** write durable metadata atomically before exposing a region. On startup, reconcile metadata and backing files. Any ambiguous record is Unknown/quarantined and remains charged against quota.
7. **Scene teardown:** closing a scene invalidates only that scene's Guest endpoint/connection. It must not destroy the process manager or free any region that the Guest may still map.
8. **v1 compatibility:** retain the existing App Group file-backed `mmap(MAP_SHARED)` transport and the current `ZNDonorGuestBridgeV1` selectors during this extraction.
9. **Provider parity:** port the Provider's validation, adaptive quota, safe file creation, map acknowledgement, release, and quarantine behavior before removing its SideStore implementation.
10. **Diagnostics:** distinguish region creation, Guest map acknowledgement, heap attachment, allocator activity, actual game allocation, residency, and stability. Never upgrade one evidence level based only on a lower-level acknowledgement.

## Tests required before the next migration step

- Two simultaneous Guest requests cannot reserve the same remaining quota.
- Overflow, zero/oversized sizes, invalid alignment, malformed purpose, duplicate region IDs, stale session tokens, wrong Guest Bundle IDs, and wrong connection owners are rejected.
- A delayed reply from an old connection cannot alter a newer generation.
- Scene close, scene interruption, Guest disconnect, and host process restart never reclaim an uncertain region.
- Reconciliation handles missing metadata, missing backing files, truncated metadata, and orphaned region files by quarantining rather than guessing.
- Release succeeds only after an authenticated unmap acknowledgement or independent exact-process-exit proof.
- Existing Guest Bridge v1 and NxNative file-backed mapping continue to work unchanged.

## Migration completion criteria

Only after the Library manager passes static review, Codemagic build, unit tests, and on-device two-process mapping/lifecycle tests may the project remove:
- SideStore Provider rendezvous registration;
- SideStore LiveProcess Provider startup;
- Library calls to `ZNGetDonorProviderEndpoint()`;
- the old SideStore Provider service and obsolete bootstrap keys.

The first extraction commit must not also introduce `xpc_shmem`, private NSXPC decoder bypasses, or a new allocator ABI. Keep those changes isolated behind later, independently testable gates.
