# Zn Self-Hosted RAM Donor: Implementation Plan

Date: 2026-12-26
Branch: codex/sidestore-donor-provider-v1
Status: implementation plan based on static source audit; no implementation/build/device PASS is claimed.

## Target architecture

- Zn's Library process owns the Donor Manager, quota authority, region allocation, session registry, region lifecycle, and Guest Bridge.
- NxNative remains the Guest runtime and engine-specific allocator adapter.
- SideStore remains an installation/signing workflow only. It is not part of the runtime Donor request path.
- Keep the existing Guest-facing `ZNDonorGuestBridgeV1` protocol and endpoint handoff stable during the first migration.
- Keep file-backed App Group `mmap(MAP_SHARED)` as v1 transport. Introduce `xpc_shmem` only as a separately negotiated v2 transport after a two-process on-device NSXPC round-trip test.
- Never rebuild individual game IPAs. Only supported engine allocators integrated into NxNative can use the Donor pool; arbitrary engines and GPU heaps are not automatically redirected.

## Source facts that constrain the migration

### Current Library Guest Bridge

- `MultitaskSupport/AppSceneViewController.m` creates a new `ZNRAMDonorHost` and anonymous `NSXPCListener` for each Donor-enabled guest scene.
- The Guest endpoint is inserted into the LiveProcess extension request's `NSExtensionItem.userInfo[@"znRAMDonorEndpoint"]`.
- The listener authenticates the Guest connection using `expectedGuestPID`; the bridge also checks the requested Guest bundle ID and protocol version.
- `ZNRAMDonorHost` currently stores `sharedStages`, `providerConnections`, and `providerRegions` in instance dictionaries. It forwards Provider RPCs through a second XPC connection obtained from `ZNGetDonorProviderEndpoint()`.
- `appTerminationCleanUp` calls `cleanupAllSharedStages`, invalidates the scene listener, and releases the scene's `znRAMDonorHost` reference. The host cleanup path marks active region records orphaned, but the scene-owned in-memory dictionaries do not provide a durable process-wide registry after the host object is released.
- This is acceptable only as a diagnostic/proxy-era limitation. It is not a safe ownership model for a self-hosted Provider that must preserve mappings and quota accounting across scene interruptions.

### Current SideStore Provider

- `LiveProcess/ZNDonorProvider.m` contains the working reference implementation for quota, session, region-file creation, host `mmap`, map acknowledgement, explicit unmap release, and connection invalidation quarantine.
- Capacity is bounded by the configured limit (maximum 1024 MiB), a physical-memory ceiling, and an Auto budget derived from the Provider process's `os_proc_available_memory()` with a reserve. This is a quota estimate, not a physical-residency guarantee.
- Region allocation subtracts active and quarantined region sizes and rechecks quota while reserving the region.
- Session and region ownership are keyed to the authenticated XPC connection. A disconnected connection quarantines regions rather than unlinking files.
- The Provider currently owns session/region dictionaries only in process memory. A process restart therefore requires explicit reconciliation of persisted region files/records before any quota can be safely reused.

## Required implementation decomposition

### 1. Introduce a process-lifetime Library Donor Manager

Create a Library-owned manager/service object with process lifetime, independent of `AppSceneViewController` and scene lifecycle.

Responsibilities:
- Own the configured App Group ID and validated build-time identity.
- Own session registry, Guest identity/PID binding, region registry, backing file descriptors, host mappings, quota reservations, and lifecycle transitions.
- Provide serialized operations for open session, request region, map acknowledgement, release, close, Guest disconnect, scene interruption, and process-exit reconciliation.
- Keep a strong process-lifetime reference (for example, a single service coordinator initialized by the app process), not a scene-owned singleton that is discarded when a view controller deallocates.
- Expose diagnostics that distinguish active, quarantined, unknown, and safely releasable bytes.
- On startup, reconcile the donor region directory and durable metadata. Unknown or partially written records must be quarantined, not silently counted as free or deleted.

Do not simply move the existing dictionaries to global variables. The manager needs explicit serialized state transitions and durable identity/generation metadata.

### 2. Keep Guest Bridge as a thin authenticated frontend

Refactor `ZNRAMDonorHost` to:
- Retain the existing `ZNDonorGuestBridgeV1` selectors and PID/bundle checks.
- Forward authenticated requests to the process-lifetime Library Donor Manager, not to `ZNGetDonorProviderEndpoint()`.
- Keep per-connection identity and session authorization.
- Treat a Guest connection invalidation as `OrphanPending`; do not infer unmap or process exit.
- Permit a new scene to reconnect only through a fresh authenticated Guest connection and a verified session-recovery policy. Never reuse a stale PID/session token solely because bundle ID matches.

### 3. Port Provider policy and region operations

Port the behavior of `ZNDonorProviderService` into the Library Donor Manager, adapting it to Library process memory telemetry and app lifecycle:
- Validate requested minimum/preferred sizes, alignment, purpose, session token, Guest identity, and per-Guest quotas.
- Enforce a device-aware adaptive cap. The 1024 MiB setting is an upper configured ceiling only; current safe capacity may be lower or zero.
- Recheck available quota under the same lock/actor/serial queue used to reserve a new region.
- Use safe directory-relative file creation (`openat`, `O_NOFOLLOW`, exclusive UUID filenames), checked `ftruncate`, and `MAP_SHARED` mapping.
- Record UUID, generation, Guest bundle ID, exact process identity evidence, session ID, size, alignment, purpose, creation time, backing file identity, mapping/fd ownership, and lifecycle state.
- Validate every operation against exact owner/session/region/generation; reject replayed or cross-Guest requests.

### 4. Region lifecycle and crash safety

Use the shared `ZNDonorRegionLifecycle` contract:
- Active -> OrphanPending on disconnect/interruption.
- Active/OrphanPending -> SafeToRelease only on an authenticated Guest unmap acknowledgement or independent exact-process-exit proof.
- Identity uncertainty or manager restart without reliable reconciliation -> Unknown.
- Release/unmap/unlink only from SafeToRelease.
- Keep quarantined and Unknown regions charged against quota until safely resolved.
- Persist metadata atomically before exposing a new region to the Guest and update lifecycle metadata before/after release in a crash-safe order.
- Do not treat a PID alone as durable identity; pair it with process start/audit identity where available and a generation/session nonce.

### 5. Remove SideStore runtime dependency only after parity

After Library Manager parity:
- Stop creating the SideStore Provider rendezvous listener in `SideStoreSupport/XPCServer.m`.
- Remove SideStore Provider startup from `LiveProcess/main.m` and the `ZNStartDonorProviderFromAppInfo` bootstrap.
- Remove Library Guest Bridge dependency on `ZNGetDonorProviderEndpoint()`.
- Keep SideStore install/signing behavior unchanged.
- Search all source and project targets for the old provider protocol, rendezvous keys, and provider bootstrap symbols before deleting old code.

Do not remove the v1 file-backed region format or Guest Bridge selectors in the same change.

## Verification gates

### Static/source gate
- No runtime Donor call path references SideStore, `ZNGetDonorProviderEndpoint`, or rendezvous state.
- Exactly one process-lifetime Library manager owns quota and region state.
- No region is freed from disconnect, timeout, scene destruction, or ambiguous identity.
- All XPC methods validate connection/session/Guest/region/generation and enforce size limits.
- No private NSXPC decoder bypass is used for Donor transport.
- Custom Bundle ID and App Group remain build-time settings; signing uses concrete matching values and does not hard-code a personal Team ID.

### Build gate
- Codemagic builds the affected Library and NxNative targets.
- All targets compile with the actual project deployment settings and entitlements.
- Unit tests cover concurrent quota reservations, arithmetic overflow, invalid alignment, duplicate IDs, session replay, disconnect quarantine, process restart, and every lifecycle transition.
- Build/source results are not runtime PASS.

### Device gate
- Test two-process Guest Bridge connect/disconnect/reconnect on device.
- Verify actual file mapping in both processes and correct size/content.
- Verify allocator adapter attaches and allocations are served from Donor-backed memory for each supported engine profile.
- Verify release only after Guest unmap or independently proven exact process exit.
- Test scene close/reopen, host interruption, app restart, Provider removal, memory pressure, and Jetsam/stability.
- Report each evidence level separately: region created, mapped, heap attached, allocator active, game allocation observed, residency observed, stability validated.
- Never report a mapping acknowledgement as heap attachment or physical residency.

## Explicit non-goals

- No private decoder bypass or broad NSXPC class-validation bypass.
- No global malloc replacement across arbitrary engines.
- No GPU heap replacement.
- No claim that shared memory creates physical RAM, guarantees residency, removes Jetsam, or bypasses iOS memory policy.
- No individual game IPA rebuilds.
- No IPA/build/runtime PASS until the relevant Codemagic and device evidence exists.
