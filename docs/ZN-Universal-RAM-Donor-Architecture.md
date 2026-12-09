# ZN Universal RAM Donor — Architecture

Status: Strata contains a Host-side `ZNRAMDonorHost` implementing the versioned `ZNDonorGuestBridgeV1` XPC contract, bounded region/session ownership, map/release acknowledgements, and per-connection cleanup in `MultitaskSupport/AppSceneViewController.m`. It hands an anonymous listener endpoint to LiveProcess for an explicitly opted-in guest launch. Device evidence validates the Host/LiveProcess App Group entitlements and the separate-process shared-memory/XPC lifecycle. NxNative `no-bc` now requests a 512 MiB Host region and maps that shared file at the beginning of the real guest heap before `SetHeapSize` opens it. This is a source-level guest heap backing integration; device validation of page commitment, sustained game allocations, memory pressure, and performance remains pending. GPU alias/Metal allocations are not redirected.

## Goal

Provide a reusable shared-memory service managed by ZN's Library rather than a BOTW-only feature. The first supported runtime adapter should be NxNative. Other applications can participate only when they include a compatible bridge or allocator integration.

## Non-goals and platform limits

- This does not increase the iPhone's physical RAM or bypass iOS memory limits.
- ZN's Library cannot take over or enlarge an unrelated app's heap merely by launching a helper or sharing an App Group container.
- A shared mapping is not automatically usable heap memory. The guest runtime must explicitly reserve, map, own, allocate from, and release donor-backed regions.
- iOS sandboxing and code-signing entitlements remain in force. Every participating process must have the correct signed App Group entitlement; a source entitlement placeholder is not proof.
- No claim of compatibility with arbitrary third-party apps.

## Proposed components

### 1. ZN Donor Manager (host)

Implemented as `ZNRAMDonorHost` in `MultitaskSupport/AppSceneViewController.m`; owned by the active ZN Library scene. Responsible for:
- user consent and per-app enable/disable policy;
- donor session lifecycle and limits;
- creating and owning App Group-backed shared-memory regions;
- reporting session state and safe accounting to the HUD;
- stopping new allocations and requesting orderly release under memory pressure.

It must not report a region as donated/usable until the guest confirms a successful mapping and handshake.

### 2. Donor Transport / Shared Region Provider

A narrow IPC contract over the existing host/helper connection. It should:
- authenticate the expected guest identity and session token;
- negotiate protocol version, region size, alignment, and capabilities;
- create uniquely named, access-controlled backing files inside the verified App Group container;
- use MAP_SHARED for the shared region;
- exchange explicit map-ready, read/write validation, release, and error acknowledgements;
- reject path traversal, symlinks, stale tokens, unexpected file sizes, and duplicate ownership;
- guarantee guest unmap acknowledgement before host unmaps and unlinks the backing object.

The existing 16/32/64 MiB proof validates a transport prerequisite, not a production allocator.

### 3. Guest Bridge SDK

A small reusable API embedded in a participating guest runtime. Conceptual operations:
- connect(sessionConfiguration)
- requestRegion(minimumSize, preferredSize, purpose)
- mapRegion(regionDescriptor)
- reportUsage(allocatedBytes, highWaterBytes)
- releaseRegion(regionID)
- disconnect()

The API must define ownership, alignment, lifetime, concurrency, failure, and fallback behavior. It must never silently substitute donor memory for ordinary heap allocations.

### 4. Runtime adapters

Adapters connect a specific runtime allocator to the Guest Bridge SDK.

- NxNative adapter (first): the opt-in LiveProcess bridge requests a 512 MiB region, then maps the Host-created file at the start of `g_heap` with `MAP_SHARED | MAP_FIXED` before the game opens `SetHeapSize`. The game's normal heap pointers and allocator remain unchanged; `SetHeapSize` commits pages on demand. The donor window is punched on heap shrink and zero-checked on reuse. The remainder of the heap continues using the existing guest-file/anonymous backing. Alias `MapPhysicalMemory`, NVN, and Metal allocations remain separate.
- NxNative source audit (`dm/host/hle_svc.c`, `no-bc`): `SetHeapSize` grows/shrinks one contiguous `g_heap` range and calls `guest_release` on shrink. The Donor adapter now replaces the first 512 MiB of that reservation with the Host's shared file before the heap opens. Donor heap pages are punched on shrink and zero-checked on reuse; the guest-file watchdog counts their dirty pages and disk blocks. Alias-region mappings and GPU/no-copy lifetimes remain separate and require their own integration.
- Other runtimes/apps: require their own adapter or embedded SDK integration. No universal injection into arbitrary apps is assumed.

### 5. ZN Memory HUD

Display distinct values rather than conflating them:
- Host process footprint;
- Guest process footprint (when separately measurable);
- donor region size mapped;
- donor bytes actively allocated by the guest;
- donor bytes free within the mapped region;
- system available-memory estimate;
- session state and last error.

Mapped bytes must not be labelled as actively used RAM. System available memory is an estimate and is not the same as donor capacity.

## Safety and memory-pressure policy

1. Apply conservative per-session caps; never reserve all reported available memory.
2. Start with a small test region and increase only after runtime validation.
3. On warning pressure, stop growth and ask the guest allocator to release eligible unused pages.
4. On critical pressure, request orderly shutdown/release; do not unmap memory still owned by the guest.
5. If the guest crashes or disconnects, use a bounded cleanup/recovery path and record incomplete release rather than claiming success.
6. Do not use private APIs, kernel access, swap tricks, or unsupported cross-process heap manipulation.

## Validation gates

### Gate A — build and signed entitlement
- Build the current feature branch.
- Inspect the installed/signed host and helper entitlements.
- Require the exact active App Group identifier to match the signed entitlement in each process that accesses the container.
- A failed or unavailable entitlement query is inconclusive, not a pass.

### Gate B — production shared-region lifecycle
- Separate host and guest PIDs.
- Verify App Group access, file identity, MAP_SHARED visibility in both directions, bounds, and alignment.
- The diagnostic harness now includes five repeated 16 MiB create/map/read/write/unmap/unlink cycles, a bounded-capacity test, and a Guest-XPC-disconnect test that deliberately omits the normal finish call; it checks whether the Host invalidation handler removes the backing file.
- Host scene teardown now explicitly invalidates the diagnostic listener and cleans outstanding proof mappings. The Host-side Donor Manager now enforces a 512 MiB maximum aggregate active mapping budget and per-session ceiling, and rejects duplicate tokens or requests exceeding that budget; rejected mappings are immediately unmapped, closed, and unlinked. The 16/32/64 MiB byte-pattern proof stages remain separate diagnostic tests. XPC disconnect cleanup is connection-scoped so one guest cannot clear another guest's active proof stages; stage verification holds the manager lock while reading mapped bytes, map acknowledgement validates session/region ownership atomically, and delayed stage timeout cleanup is bound to the exact record to prevent an old timer from deleting a later stage that reuses the same UUID.
- These are source-level additions only until the updated build and device-generated Schema v4 report pass. The 512 MiB cap is a mapped-region quota, not extra physical RAM. The current source maps it as the first 512 MiB of the guest heap, but actual pages touched, allocation volume, and in-game stability still require device telemetry.
- Verify orderly unmap/release and cleanup on normal exit, timeout, interruption, and guest crash.
- Repeat under memory pressure.

### Gate C — first runtime adapter
- NxNative `no-bc` now has an opt-in LiveProcess bootstrap that attaches the 512 MiB shared file to the real guest heap before game startup. The separate 16/32/64 MiB Host diagnostics and sparse 512 MiB capacity regression remain distinct from the game heap test.
- The guest enables `DM_GUEST_FILE=1` before module preload only when the Host Donor is enabled and the user has not explicitly disabled it. Attachment is refused unless the guest-file watchdog is running, the configured minimum free-space reserve is at least the requested 512 MiB, and both files are on the same APFS volume. On failure the Host region is released and the game continues without Donor backing.
- Build both draft branches and run the opt-in on-device bridge/allocator smoke test before treating this gate as passed.
- Run Link's Awakening and verify its `SetHeapSize`/StandardAllocator heap pages are actually committed in the Donor-backed window.
- Add runtime telemetry for Donor-backed heap pages and free/dirty bytes; the current Host status reports the attached heap window but not per-allocation counts.
- Keep alias `MapPhysicalMemory` and GPU allocations separately accounted.
- Test fragmentation, concurrency, failure fallback, and repeated launch/exit cycles.

### Gate D — device testing
- Test on supported physical iPhone hardware.
- Record host/guest footprints, donor mapped/allocated/free bytes, available-memory estimate, thermal state, frame pacing, and jetsam/crash outcomes.
- Only call the feature usable after sustained in-game tests pass.

## Compatibility and release policy

- Keep this work on `codex/zn-full-switch-ui-donor-merge` until the validation gates pass. Stable/Main and Build #318 remain untouched.
- Do not modify Stable/Main or the NxNative no-bc branch as part of this design step.
- Do not require users to rebuild or redownload game data unless the selected runtime adapter technically requires a guest-side binary change; if it does, disclose that requirement before proceeding.
- A future SDK can be published for other app/runtime developers, but each integration must be explicitly tested and versioned.

## Current evidence and gate status

### Gate A — build and signed entitlement

- Build #368 completed successfully on the `codex/ram-donor-shared-memory-ui` branch. Archive, IPA creation, entitlement handoff audit, and signed-entitlement audit all passed.
- The build produced both the standard ZN Library beta IPA and the SideStore beta IPA, plus signed-entitlement audit artifacts.
- A device-generated `ZN LiveProcess Signed App Group Entitlement` report returned `status: MATCH`, with successful entitlement read, valid array, and the active App Group ID present in the running LiveProcess signed application-groups list.
- This device report verifies the LiveProcess/helper signature only. The host app's currently installed runtime entitlement has not yet been independently read and compared against its active App Group ID. Gate A is therefore **partially verified**, not fully closed.

### Gate B — shared-region lifecycle

- The user-provided Schema v4 device report passed with `allStagesPassed: true`, `runtimeChecksPassed: true`, `crossProcessVerified: true`, and `processSurvivedThroughReport: true`. Host and Guest ran as separate processes (host PID 9535, guest PID 9577).
- The 16/32/64 MiB stages passed Host/Guest mmap, bidirectional byte verification, and unmap/release checks with zero byte mismatches. The XPC test passed 100/100 requests with zero timeouts/errors and a successful reconnect; five repeated 16 MiB lifecycle cycles also passed.
- The Bridge v1 session smoke test passed open/create/map/ack/unmap/release/close. The capacity test is designed to map a sparse 768 MiB region, reject an additional 16 MiB request, then release and remove the backing file; this validates quota and cleanup only, not physical RAM commitment.
- The report returned `jetsamStatus: NOT_VERIFIABLE_IN_PROCESS`; this is not proof that iOS jetsam will permit larger workloads. The evidence validates the shared-region transport/lifecycle only, not NxNative allocator use or extra physical RAM.
- The current draft adds connection-scoped cleanup, atomic map acknowledgement, mapping-read lifetime protection, record-bound timeout cleanup, one session per XPC peer, and two-peer harness cases that reject a duplicate session on one peer, reject a cross-owner diagnostic-stage finish and Donor-region request, disconnect the second peer, then verify the first peer's mapping/session remains usable. These source changes still require a new build and on-device regression run; they are not part of the user's already-passed Schema v4 report.

### Gates C and D — runtime adapter and device validation

- An NxNative LiveProcess bridge client and isolated Donor pool allocator smoke test now exist in draft source on codex/zn-universal-ram-donor-adapter; they have not been compiled or run on-device.
- No donor-backed allocations have been demonstrated inside the Switch guest allocator. The existing guest heap remains separate.
- No sustained in-game donor test, jetsam validation, or donor-specific frame-pacing test has passed.

### Next implementation sequence

1. **Host diagnostic source added** on this feature branch: Memory settings now has “Run & Copy Host App Entitlement Check”, which reads the running host process's signed App Group entitlement, compares it with the active group, and copies a JSON report. This still requires a successful Xcode build and on-device execution; it is not yet validated.
2. Validate the bounded Host Donor Manager capacity policy and lifecycle cleanup on-device using the Schema v4 report.
3. The Guest Bridge v1 protocol is declared in `LiveProcess/StrataRAMDonorTest.h`; the Host implementation exists in `MultitaskSupport/AppSceneViewController.m`, including session authentication, region creation, mapping acknowledgement, release, and connection-scoped cleanup. It remains an opt-in bridge, not a production game allocator.
4. The diagnostic report runs a Guest Bridge v1 smoke-test sequence against the Host listener endpoint. Updated source still requires a fresh Actions build and on-device report before this gate can be considered passed.
5. **Drafted, not yet verified:** implement the NxNative guest-side bridge client and isolated allocator experiment on `codex/zn-universal-ram-donor-adapter`; it uses the LiveProcess endpoint and App Group entitlement already held by the LiveProcess process, not a guessed standalone app group.
6. Build both feature branches, run source regression and host tests, then run the existing Host diagnostic suite followed by the NxNative 16 MiB bridge/allocator smoke test on-device. Do not redirect ordinary allocations or change BOTW/TOTK defaults until allocator ownership, fallback, and GPU lifetime are proven.

The source now contains a real guest-heap backing path, but it is not yet device-validated or a physical-RAM expansion. Do not label the feature production-ready until the Link IPA build, device-generated heap-page telemetry, memory-pressure tests, and sustained gameplay pass. Keep work on `codex/zn-full-switch-ui-donor-merge`; do not modify Stable/Main.


## Launcher removal and current integration boundary

The Built-in ZN Launcher was scaffolding for game-profile cataloguing and cloud IPA builds, not a requirement for the Host Donor Manager. Its Swift module, profile JSON resource, and launcher-specific documentation were removed from the no-launcher feature branch. The existing ZN Library app icon and imported game icons are not launcher assets and remain intact. The Donor enable switch is in the existing Memory settings screen and writes the same App Group preference read by the Host scene.

The Host session is not a universal allocator injector. The guest adapter now loads in LiveProcess and maps the Donor file into the guest heap. The next gate is to prove on-device that Link's Awakening actually commits and uses those pages safely. Existing NxNative source integration still requires an updated guest build unless a separately signed and safely injected adapter can be proven to work with the target IPA. Do not describe imported BOTW/TOTK IPAs as Donor-enabled until that proof exists.


## 2026-12-06 — Configured 768 MiB Host ceiling

- The Host-side aggregate Donor region ceiling and per-session requested-region ceiling are now configured to 768 MiB. The Guest Bridge advertises the same maximum.
- The runtime capacity regression reserves a sparse 768 MiB file-backed mapping and verifies that a concurrent 16 MiB request is rejected, then confirms cleanup. This is a mapping/quota test only; it does not commit 768 MiB of physical pages.
- The NxNative game allocator is still not proven to allocate from these Donor regions. Do not label this setting as 768 MiB of usable extra RAM or assume BOTW/TOTK consume it. Physical page commitment, memory-pressure behavior, and jetsam validation remain required before treating 768 MiB as a safe in-game operating limit.


## 2026-12-09 — 512 MiB Link's Awakening target

- The active Host Donor aggregate/per-session mapping quota is set to 512 MiB; the Strata regression now requests a sparse 512 MiB region and checks over-limit rejection and cleanup.
- NxNative's opt-in guest bootstrap requests a 512 MiB region and verifies the Host-negotiated maximum before requesting it.
- NxNative now attaches the 512 MiB Host-owned `MAP_SHARED` file to the first 512 MiB of Link's Awakening's real guest heap before `SetHeapSize` runs. This allows ordinary heap allocations to use the Donor-backed window without pointer rewriting; the remainder of the heap uses the existing guest backing. This is still source-level until the updated IPA runs on the iPhone and confirms committed/touched pages, cleanup, memory pressure, and sustained gameplay. It does not add physical RAM, and alias `MapPhysicalMemory`/GPU allocations remain outside this integration. The 128–1024 MiB virtual-address probes are not physical RAM tests.
