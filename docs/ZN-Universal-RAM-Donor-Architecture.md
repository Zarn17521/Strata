# ZN Universal RAM Donor — Architecture

Status: bounded Host-side shared-region manager foundation and a versioned Guest Bridge v1 interface contract are present on the feature branch. The Guest Bridge v1 contract is wired to a connection-bound Host session/region service and an on-device LiveProcess smoke test. No NxNative guest allocator adapter is implemented yet.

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

Owned by ZN's Library. Responsible for:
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

- NxNative adapter (first): integrate at a documented guest allocator boundary. Keep donor regions separate from the existing heap, alias mapping, guest-file backing, page punching, zeroing, and guest_release lifecycle until a complete ownership model is proven.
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
- Host scene teardown now explicitly invalidates the diagnostic listener and cleans outstanding proof mappings. The Host-side region manager also enforces a 64 MiB maximum aggregate active mapping budget and rejects duplicate tokens or requests exceeding that budget; rejected mappings are immediately unmapped, closed, and unlinked.
- These are source-level additions only until the updated build and device-generated Schema v4 report pass. The 64 MiB cap is a conservative mapped-region limit for the manager proof, not extra physical RAM and not a claim that a game allocator is using those bytes.
- Verify orderly unmap/release and cleanup on normal exit, timeout, interruption, and guest crash.
- Repeat under memory pressure.

### Gate C — first runtime adapter
- Integrate one NxNative test runtime at its allocator boundary.
- Prove that allocations are actually served from the donor region and that deallocations return to the correct owner.
- Keep ordinary guest heap and donor allocations separately accounted.
- Test fragmentation, concurrency, failure fallback, and repeated launch/exit cycles.

### Gate D — device testing
- Test on supported physical iPhone hardware.
- Record host/guest footprints, donor mapped/allocated/free bytes, available-memory estimate, thermal state, frame pacing, and jetsam/crash outcomes.
- Only call the feature usable after sustained in-game tests pass.

## Compatibility and release policy

- Keep this work on codex/ram-donor-shared-memory-ui until the validation gates pass.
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

- The Stage 1 Host↔Guest proof previously passed for 16/32/64 MiB with separate PIDs, bidirectional byte verification, and release/cleanup checks.
- This is a test harness proof. It does not yet establish a production Donor Manager, authenticated long-lived sessions, crash recovery, memory-pressure behavior, or allocator ownership.
- The current proof code must be extended with explicit interruption/timeout/guest-crash cleanup tests and repeated-cycle validation before Gate B can pass.

### Gates C and D — runtime adapter and device validation

- No NxNative allocator adapter has been implemented or validated.
- No donor-backed allocations have been demonstrated inside a guest allocator. The existing guest heap remains separate.
- No sustained in-game donor test, jetsam validation, or donor-specific frame-pacing test has passed.

### Next implementation sequence

1. **Host diagnostic source added** on this feature branch: Memory settings now has “Run & Copy Host App Entitlement Check”, which reads the running host process's signed App Group entitlement, compares it with the active group, and copies a JSON report. This still requires a successful Xcode build and on-device execution; it is not yet validated.
2. Validate the bounded Host Donor Manager capacity policy and lifecycle cleanup on-device using the Schema v4 report.
3. **Guest Bridge v1 Host service wired** on the feature branch: connection-bound sessions, selected guest bundle ID check, 32 MiB per-session and 64 MiB global caps, shared-region creation, map acknowledgement, guest-confirmed release, and session close.
4. **LiveProcess Guest Bridge smoke test added**: open session, request/map a 16 MiB region, acknowledge mapping, unmap, release, and close; the result is included in the Schema v4 lifecycle report.
5. Implement the NxNative guest-side bridge client and isolated allocator experiment on a separate branch from `no-bc`; do not redirect ordinary allocations or change BOTW/TOTK defaults until allocator ownership and fallback are proven.

The current implementation is still a proof harness and design stage, not a usable RAM donor allocator. Keep all work on `codex/ram-donor-shared-memory-ui`; do not modify Stable/Main or NxNative `no-bc`.
