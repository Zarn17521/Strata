# ZN Universal RAM Donor — Architecture

Status: Strata contains a Host-side `ZNRAMDonorHost` implementing the versioned `ZNDonorGuestBridgeV1` XPC contract, bounded region/session ownership, map/release acknowledgements, and per-connection cleanup in `MultitaskSupport/AppSceneViewController.m`. It hands an anonymous listener endpoint to LiveProcess for an explicitly opted-in guest launch. Device evidence validates the Host/LiveProcess App Group entitlements and the separate-process shared-memory/XPC lifecycle. A separate NxNative branch contains an opt-in bridge client and isolated pool smoke-test draft, but its latest workflow run failed without returning job logs; runtime adapter compilation and in-game allocator use remain unverified. No normal game or GPU allocations have been proven to use Donor memory.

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

- NxNative adapter (first): the draft now consumes the LiveProcess-provided XPC endpoint, maps a Host-created App Group region, confirms mapping/release, and exercises an isolated allocator. It deliberately does not redirect the existing heap, alias mapping, guest-file backing, page punching, zeroing, guest_release, NVN, or Metal allocations. Keep those separate until a complete ownership and GPU lifetime model is proven.
- NxNative source audit (`dm/host/hle_svc.c`, `no-bc`, read-only): `SetHeapSize` grows/shrinks one contiguous `g_heap` range, checks the application-pool budget, and calls `guest_release` on shrink. The guest address block may already be backed by MAP_SHARED guest files; released pages can be punched and zeroed on reuse. Alias-region mappings have separate tracking and accounting. Therefore, a Donor region cannot safely be inserted by merely changing the heap base, increasing `SetHeapSize`, or reusing an alias pointer. A future adapter must be a separately owned pool with explicit allocation call sites, bounded accounting, and GPU/no-copy lifetime rules.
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
- Host scene teardown now explicitly invalidates the diagnostic listener and cleans outstanding proof mappings. The Host-side region manager also enforces a 64 MiB maximum aggregate active mapping budget and rejects duplicate tokens or requests exceeding that budget; rejected mappings are immediately unmapped, closed, and unlinked. XPC disconnect cleanup is connection-scoped so one guest cannot clear another guest's active proof stages; stage verification holds the manager lock while reading mapped bytes, map acknowledgement validates session/region ownership atomically, and delayed stage timeout cleanup is bound to the exact record to prevent an old timer from deleting a later stage that reuses the same UUID.
- These are source-level additions only until the updated build and device-generated Schema v4 report pass. The 64 MiB cap is a conservative mapped-region limit for the manager proof, not extra physical RAM and not a claim that a game allocator is using those bytes.
- Verify orderly unmap/release and cleanup on normal exit, timeout, interruption, and guest crash.
- Repeat under memory pressure.

### Gate C — first runtime adapter
- Draft implementation now exists on NxNative branch codex/zn-universal-ram-donor-adapter: an opt-in LiveProcess bootstrap handoff plus a separate 16 MiB region allocator smoke test. The existing 16/32/64 MiB Host diagnostics are made to complete before this second test starts, avoiding overlap under the Host's 64 MiB cap.
- Build both draft branches and run the opt-in on-device bridge/allocator smoke test before treating this gate as passed.
- Integrate one NxNative test runtime at a documented allocator boundary.
- Prove that allocations are actually served from the donor region and that deallocations return to the correct owner.
- Keep ordinary guest heap and donor allocations separately accounted.
- Test fragmentation, concurrency, failure fallback, and repeated launch/exit cycles.

### Gate D — device testing
- Test on supported physical iPhone hardware.
- Record host/guest footprints, donor mapped/allocated/free bytes, available-memory estimate, thermal state, frame pacing, and jetsam/crash outcomes.
- Only call the feature usable after sustained in-game tests pass.

## Compatibility and release policy

- Keep this work on the isolated `codex/zn-donor-adapter-no-launcher-v1` branch until the validation gates pass. Stable/Main and Build #318 remain untouched.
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
- The Bridge v1 session smoke test passed open/create/map/ack/unmap/release/close. The capacity test accepted the bounded 64 MiB limit and rejected over-limit allocation; disconnect cleanup removed the backing file and invalidated the connection.
- The report returned `jetsamStatus: NOT_VERIFIABLE_IN_PROCESS`; this is not proof that iOS jetsam will permit larger workloads. The evidence validates the shared-region transport/lifecycle only, not NxNative allocator use or extra physical RAM.
- The current draft adds connection-scoped cleanup, atomic map acknowledgement, mapping-read lifetime protection, record-bound timeout cleanup, one session per XPC peer, and two-peer harness cases that reject a duplicate session on one peer, reject a cross-owner diagnostic-stage finish and Donor-region request, disconnect the second peer, then verify the first peer's mapping/session remains usable. These source changes still require a new build and on-device regression run; they are not part of the user's already-passed Schema v4 report.

### Gates C and D — runtime adapter and device validation

- An NxNative LiveProcess bridge client and isolated Donor pool allocator smoke test now exist in draft source on codex/zn-universal-ram-donor-adapter; they have not been compiled or run on-device.
- No donor-backed allocations have been demonstrated inside the Switch guest allocator. The existing guest heap remains separate.
- No sustained in-game donor test, jetsam validation, or donor-specific frame-pacing test has passed.

### Next implementation sequence

1. **Host diagnostic source added** on this feature branch: Memory settings now has “Run & Copy Host App Entitlement Check”, which reads the running host process's signed App Group entitlement, compares it with the active group, and copies a JSON report. This still requires a successful Xcode build and on-device execution; it is not yet validated.
2. Validate the bounded Host Donor Manager capacity policy and lifecycle cleanup on-device using the Schema v4 report.
3. The Guest Bridge v1 protocol is declared in `LiveProcess/StrataRAMDonorTest.h`, and the guest-side test client invokes it. **The Host implementation is missing** from the current source tree, so session authentication, region creation, mapping acknowledgement, release, and cleanup are not available as production functionality.
4. The diagnostic report code contains a Guest Bridge v1 smoke-test sequence, but that test cannot pass against the current branch until a Host service implementing the protocol is added and supplied as an endpoint.
5. **Drafted, not yet verified:** implement the NxNative guest-side bridge client and isolated allocator experiment on `codex/zn-universal-ram-donor-adapter`; it uses the LiveProcess endpoint and App Group entitlement already held by the LiveProcess process, not a guessed standalone app group.
6. Build both feature branches, run source regression and host tests, then run the existing Host diagnostic suite followed by the NxNative 16 MiB bridge/allocator smoke test on-device. Do not redirect ordinary allocations or change BOTW/TOTK defaults until allocator ownership, fallback, and GPU lifetime are proven.

The current implementation is still a proof harness and design stage, not a usable RAM donor allocator. Keep all work on `codex/ram-donor-shared-memory-ui`; do not modify Stable/Main or NxNative `no-bc`.


## Launcher removal and current integration boundary

The Built-in ZN Launcher was scaffolding for game-profile cataloguing and cloud IPA builds, not a requirement for the Host Donor Manager. Its Swift module, profile JSON resource, and launcher-specific documentation were removed from the no-launcher feature branch. The existing ZN Library app icon and imported game icons are not launcher assets and remain intact. The Donor enable switch is in the existing Memory settings screen and writes the same App Group preference read by the Host scene.

The Host session is not a universal allocator injector. The next required gate is to deliver and load a compatible guest adapter in the LiveProcess address space, prove its XPC handshake, and then integrate allocations at a documented runtime allocator boundary. Existing NxNative source integration still requires an updated guest build unless a separately signed and safely injected adapter can be proven to work with the target IPA. Do not describe imported BOTW/TOTK IPAs as Donor-enabled until that proof exists.


## 2026-12-11 — Global live Auto Donor capacity

- Memory Settings expose one global `ZN_RAM_DONOR_AUTO` mode and `ZN_RAM_DONOR_MAX_MIB` ceiling shared by every game. Auto is enabled by default; the ceiling is configurable from 128 to 2048 MiB.
- The Host is model-independent: it reads the current device's physical RAM and `os_proc_available_memory()` rather than matching a hard-coded iPhone model. This includes newer devices such as iPhone 17 Pro Max without a model-specific table.
- The device ceiling remains one-sixth of reported physical RAM. In Auto mode, the Host also preserves a 768 MiB system reserve and permits Donor growth up to half of the remaining currently reported headroom. It recalculates this budget for each new region request, and reduces a new preferred request to the current safe budget when its minimum still fits.
- Existing Guest mappings are never revoked by a falling headroom estimate. If available memory is at or below the reserve, new Auto Donor regions are rejected. Auto does not currently force-release mapped regions or promise that iOS will not jetsam a process.
- The Settings estimate refreshes from the latest memory sample; the Host's live check is authoritative. The HUD estimate is informational only.
- This remains a mapped-region quota, not extra physical RAM or proof of guest allocation usage. Sparse mapping/quota tests do not commit all mapped pages. Physical page commitment, pressure-transition tests, jetsam validation, and sustained in-game adapter use remain required before treating any capacity as a safe operating limit.

## 2026-12-06 — Initial 768 MiB Host ceiling

- The original Host-side aggregate Donor region ceiling and per-session requested-region ceiling were fixed at 768 MiB. This is now the default global setting, not a universal hard-coded limit.

## 2026-12-09 — v0.1.2(final) Donor integration (768 MiB ceiling)

- The `v0.1.2(final)` branch now carries the Host Guest Bridge runtime status writer, normalized per-game Donor preference lookup, and a 768 MiB aggregate/per-session mapped-region ceiling.
- The Guest Bridge capacity regression now reserves a sparse 768 MiB region, checks over-limit rejection, and verifies release/cleanup. The separate 16/32/64 MiB shared-memory proof remains a transport/lifecycle test.
- Memory settings now expose controls to arm the shared-memory proof and copy its Schema v4 report, plus a Donor runtime status JSON action that reports whether the region and guest-heap backing window were mapped.
- `guestHeapBackingAttached` and `guestHeapBackingBytes` describe the mapped window only. They do not measure touched pages or per-allocation usage and do not mean the iPhone gained physical RAM. GPU and alias allocations remain separate.
- The branch's GitHub Actions build now runs the Donor source verifier. A successful archive/IPA build is still not an on-device runtime PASS; install and test on the iPhone, inspect the runtime JSON, then validate cleanup and memory-pressure behavior.