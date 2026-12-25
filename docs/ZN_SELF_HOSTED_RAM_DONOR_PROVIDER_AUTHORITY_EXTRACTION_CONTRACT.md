# ZN Self-Hosted RAM Donor — Provider Authority Extraction Contract

Branch: `codex/sidestore-donor-provider-v1`

Status: source-audited extraction contract; implementation and runtime verification pending.

## Audit baseline

The current SideStore implementation in `LiveProcess/ZNDonorProvider.m` owns all of the following:

- Session tokens and per-XPC-connection ownership.
- Configured capacity, physical-memory ceiling, Auto headroom calculation and system reserve.
- Quota accounting across active and quarantined regions.
- App Group region directory creation and UUID-only backing-file creation with `openat(O_EXCL | O_NOFOLLOW)`.
- Region sizing with `ftruncate`, Provider-side `mmap(MAP_SHARED)`, and ownership of the resulting fd and mapping.
- Map acknowledgement, unmap-gated release, and disconnect quarantine.
- Cleanup of Provider resources after connection invalidation.

The process-lifetime `ZNDonorManager` currently owns only scene/connection ownership, Provider XPC connections, and metadata records. Its JSON persistence deliberately strips fd/mapping values. It therefore does **not** own backing resources and cannot yet replace the Provider.

The Guest-facing `ZNRAMDonorHost` in `MultitaskSupport/AppSceneViewController.m` still obtains `ZNGetDonorProviderEndpoint()`, opens an upstream Provider XPC connection, and forwards every session/region operation.

## Required target ownership

The self-hosted Library process must become the single authority for:

1. Guest sessions and authenticated ownership.
2. Adaptive quota calculation and reservation.
3. Backing file creation and region fd/mapping lifetime.
4. Lifecycle state and safe-release decisions.
5. Recovery metadata and quarantine after interruption/restart.

The Guest Bridge remains the external XPC boundary for NxNative. It should delegate to the in-process Manager/service rather than opening a second Provider XPC hop.

SideStore must remain the install/signing workflow only after the Library implementation reaches parity. Do not remove its Provider/rendezvous path before the parity gates below pass.

## Proposed Manager service surface

Keep the public Guest Bridge v1 protocol stable. Add internal Manager operations with explicit scene and connection owner arguments:

- `openSessionForGuestBundleID:protocolVersion:features:sceneOwnerID:connectionOwnerID:guestPID:processGenerationID:reply:`
- `requestRegionForSession:minimumBytes:preferredBytes:alignment:purpose:sceneOwnerID:connectionOwnerID:reply:`
- `confirmRegionMappedForSession:regionID:guestMappedBytes:sceneOwnerID:connectionOwnerID:reply:`
- `releaseRegionForSession:regionID:guestUnmapConfirmed:sceneOwnerID:connectionOwnerID:reply:`
- `closeSession:sceneOwnerID:connectionOwnerID:reply:`

These are design signatures, not existing declarations. Every operation must authenticate the tuple of scene owner, Guest connection owner, PID, process generation, session token and Guest bundle ID. Never accept owner identity supplied only by an untrusted Guest payload.

## Resource ownership model

- Keep the existing serial Manager state queue as the sole mutation authority.
- Store live fd and mapping ownership in process memory, associated with the Manager region record. Persist only recoverable metadata (region UUID, relative path, size, owner IDs, session ID, process generation and lifecycle state).
- Never serialize raw pointers or fd integers as if they survive process restart.
- A Manager restart must treat old mappings as unknown; do not unlink or truncate uncertain backing files merely because JSON metadata exists.
- Create files only beneath the validated App Group region directory, with UUID filenames, `openat`, `O_EXCL`, and `O_NOFOLLOW`.
- Use checked arithmetic for quota sums and alignment. Reserve quota atomically on the Manager state queue before exposing a region.
- Recompute adaptive capacity at reservation time. Keep the existing conservative system reserve and configured physical ceiling. A configured 1024 MiB is a ceiling, not a promise that 1024 MiB is currently allocatable.
- Quarantined regions continue to consume quota until safe release is proven.
- Guest XPC invalidation is not proof of unmap or process exit.
- Release requires an explicit valid Guest unmap acknowledgement or independently verified exact-process exit, followed by the lifecycle state machine's safe-release condition.
- Per-scene cleanup must not mutate another scene's sessions, regions, or live Guest connections.

## Migration sequence

### Slice A — Manager-owned allocation service

Extract the capacity, session, region creation, fd/mapping, map-ack, release and cleanup logic from `ZNDonorProviderService` into a Manager-owned internal service. Preserve the file-backed App Group mmap backend. Do not change the public Guest Bridge v1 selectors.

### Slice B — Guest Bridge local delegation

Change `ZNRAMDonorHost` to call the Manager service directly. Keep all caller identity capture before asynchronous callbacks. Remove only the upstream Provider XPC forwarding after local parity tests pass.

### Slice C — Recovery and concurrency proof

Add tests for concurrent region reservations, quota overflow, alignment validation, failed file creation/mmap rollback, provider/guest disconnect, manager restart quarantine, explicit unmap release, exact-process-exit release, and cross-scene isolation.

### Slice D — Remove SideStore runtime dependency

Only after A-C pass, remove `ZNStartDonorProviderFromAppInfo`, Provider rendezvous registration and the SideStore runtime Provider dependency. Keep SideStore's installation/signing functions unchanged.

## Mandatory parity gates

- Same protocol version/features and session ownership semantics as current Provider.
- Same adaptive quota ceiling and Auto behavior, with overflow-safe accounting.
- No double reservation under concurrent Guest requests.
- Failed allocation fully closes/unmaps/unlinks only the allocation created by that failed request.
- Disconnect quarantines; it does not free backing resources.
- One scene's cleanup cannot affect another scene.
- Release cannot occur from a map acknowledgement alone.
- Restart never trusts stale pointers/fds or assumes a Guest unmapped.
- Existing Guest Bridge v1 ABI and existing guest IPAs remain unchanged.
- Source verifier and Codemagic compile/test pass before device testing.

## Verification status

This document records a static source audit and a migration contract only. No allocation authority has been moved by this document. No Codemagic build, compiler run, or iPhone runtime test has been performed. Heap attachment, allocator activity, physical residency and Jetsam stability remain **NOT VERIFIED**.
