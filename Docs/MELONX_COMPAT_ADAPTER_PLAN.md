# MeloNX Compatibility Adapter — Design and Safety Gates

Status: design-only first stage. No runtime adapter is enabled by this document.

## Target

Create an optional MeloNX provider adapter that speaks the existing ZN Host/Guest RAM Donor contract. The ZN host remains the authority for sessions, region ownership, limits, release, and diagnostics. MeloNX-specific behavior must stay behind a provider boundary.

## Protected surfaces

- Do not modify `main`, stable/release branches, the donor ABI baseline, donor-ABI CI, or Runtime Contract Mock.
- Do not change the existing NxNative allocator, `g_heap`, `g_alias`, guest file mappings, NVN, or Metal allocations.
- Do not inject a dylib, patch an IPA, or depend on private LiveContainer endpoint properties as part of this adapter.
- Do not treat shared memory as additional physical RAM or as a jetsam bypass.
- The adapter must be opt-in and default-off until device gates pass.

## Contract boundary

The provider adapter may expose only these logical operations to the ZN host:

1. `capabilities()`: report provider identity, protocol version, supported region sizes, and whether the provider is available. It must not allocate.
2. `openSession(sessionID, policy)`: create one bounded provider session and bind its lifetime to the ZN host session.
3. `allocateRegion(sessionID, request)`: return an opaque region handle, exact byte length, and transport metadata. The host validates all returned fields before mapping.
4. `releaseRegion(sessionID, regionID)`: idempotently release one region after all host/guest mappings are unmapped.
5. `closeSession(sessionID)`: release remaining owned resources and detach callbacks.

The adapter must not expose raw provider internals to NxNative or the UI. ZN owns policy and accounting; the provider owns only its own transport resources.

## MeloNX-specific compatibility rules

- Treat the MeloNX bridge as a reference for process/session lifecycle and transport behavior, not as a drop-in allocator.
- Do not copy IPA patching or weak-dylib injection into ZN's production packaging path.
- Do not assume a purgable allocation is durable backing for guest heap pages.
- Do not assume a macOS harness result demonstrates iOS behavior or a particular iPhone capacity.
- Require a version handshake before any region request. Unknown or mismatched versions fail closed.
- If MeloNX cannot satisfy the ZN contract without private APIs or an unsafe ownership transfer, report the provider as unsupported rather than weakening the ZN contract.

## Validation sequence

### Gate A — static compatibility
- Record the exact MeloNX protocol/version and source commit.
- Map every MeloNX operation to the five logical operations above.
- Document ownership of each XPC/shared-memory object and who unmaps each view.
- Identify all private APIs, injected code, and build-time patching. Any required private dependency blocks runtime enablement.

### Gate B — host/provider transport
- Build the adapter behind a compile-time feature flag, disabled by default.
- Verify provider identity and protocol negotiation.
- Verify helper PID differs from host PID where a separate process is required.
- Verify returned object type, region size, marker, and bidirectional nonce.
- Exercise repeated allocate/release, disconnect, interruption, helper termination, and relaunch.
- Confirm no stale session, mapping, or accounting remains after every failure path.

### Gate C — iPhone device proof
- Run on-device with small diagnostic regions first (16, 32, 64, then 128 MiB).
- Record host PID, provider PID, available memory, process footprint, pressure state, mapping size, and release result.
- Stop increasing size when memory pressure, jetsam risk, or failed cleanup appears.
- A successful transport test proves shared mapping only; it does not prove guest heap integration.

### Gate D — isolated consumer adapter
- Only after Gates A–C pass, create a separate isolated allocator pool for one explicitly supported consumer.
- Keep the pool separate from the normal game heap and graphics allocations.
- Test allocation, bounds, zeroing, release, crash recovery, and pressure behavior independently.
- Do not enable production use based solely on a compile or CI pass.

## Current known ZN port limitation

The existing `ZNMemoryDonorClient` is an opt-in 128 MiB helper-to-host diagnostic. It discovers an ExtensionFoundation helper, performs identify/allocate/verify/release, maps the XPC shared-memory object, and checks a bidirectional marker/nonce. It is not a MeloNX provider adapter, does not map memory into a guest process, and does not redirect game allocations.

The helper currently binds its extension point to a build-time host identifier placeholder. The build workflow must continue to prove that the final host bundle identifier and the helper's compiled host identifier match. A post-signing or post-install rewrite is not sufficient for a compile-time `StaticString`.

## Definition of done for this design stage

- This document exists on a dedicated feature branch.
- No protected ABI/mock/main/stable files are changed.
- No runtime feature is enabled.
- The next implementation commit must include a source-level compatibility table and tests before any provider code is wired into the host.
