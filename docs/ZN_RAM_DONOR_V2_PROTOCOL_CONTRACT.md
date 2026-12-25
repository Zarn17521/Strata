# ZN RAM Donor Provider v2 — XPC shmem contract

Status: contract/specification only. This file does not claim that the v2 selectors are implemented, compiled, or runtime-tested.

## Compatibility

- Keep `ZNDonorProviderV1` and `ZNDonorGuestBridgeV1` unchanged.
- Negotiate v2 as an optional capability. If either side lacks it, use the existing App Group file + `mmap(MAP_SHARED)` v1 path.
- Never silently reinterpret a v1 path response as an XPC shmem transfer.
- Keep Provider ownership checks: only the authenticated Library broker PID may connect to the Provider endpoint. Guest processes communicate through the Library broker.

## Transport object

Use a dedicated `ZNDonorShmemEnvelope : NSObject <NSSecureCoding>` in both participating targets, with identical wire semantics:

- Holds only an `XPC_TYPE_SHMEM` object and a declared byte length.
- `initWithCoder:` accepts only `NSXPCCoder`, decodes only `XPC_TYPE_SHMEM`, and rejects zero or non-representable lengths.
- `encodeWithCoder:` accepts only `NSXPCCoder` and emits the shmem object plus declared length.
- Receiver maps with `xpc_shmem_map`, requires exact equality between mapped and declared lengths, and unmaps immediately on mismatch.
- No arbitrary Objective-C object graph, file path, raw pointer, or decoder bypass is part of this envelope.
- The Provider creates the shmem object from its existing `MAP_SHARED` region mapping. Keep the Provider mapping and backing fd alive until the Guest has unmapped and Provider has accepted the release transition.

## Versioned Provider API

Add a separate `ZNDonorProviderV2` protocol; do not mutate v1 selectors:

- `openDonorSessionV2ForGuestBundleID:requestedFeatures:reply:` negotiates protocol version 2 and advertises `xpc-shmem-v1` only when the runtime capability is available.
- `requestDonorShmemRegionForSession:minimumBytes:preferredBytes:alignment:purpose:reply:` returns acceptance, region ID, exact region length, a `ZNDonorShmemEnvelope`, and an optional error.
- `confirmDonorShmemRegionMappedForSession:regionID:guestMappedBytes:reply:` records the Guest's mapping acknowledgement, but must not claim heap attachment or physical residency.
- Existing release and close lifecycle rules remain in force. Release only after a valid unmap acknowledgement or independently verified exact-process exit.

The method signature must be mirrored exactly in the Provider and broker interfaces. Add a narrowly scoped secure class allowlist for `ZNDonorShmemEnvelope` on the envelope argument/reply slot only. Do not add it to unrelated selectors or collection allowlists.

## Region lifecycle and ownership

- Region ID, session token, owner connection identity, and exact length must all match before transfer, map acknowledgement, or release.
- A failed or interrupted transfer leaves the region owned/quarantined; do not eagerly unlink or reuse it.
- An XPC invalidation is not proof that the Guest unmapped the shmem object.
- The receiver owns its returned `xpc_shmem_map` mapping and must `munmap` it exactly once.
- Keep v1 file mapping available until v2 passes the full device test matrix.

## Required tests before production enablement

1. Build both Provider and Guest targets with v2 disabled by default.
2. Two-process NSXPC round trip on supported iOS: transfer a small region and verify object type and exact length.
3. Bidirectional write/read across processes, including first/last page and page-boundary offsets.
4. Reject wrong object type, zero length, truncated/mismatched length, wrong session, wrong owner, and duplicate release.
5. Interruption/disconnect test: Provider retains/quarantines region until safe release evidence exists.
6. Repeat with a production-sized grant only after the small-region tests pass.
7. Verify actual allocator attachment separately; successful shmem mapping is not allocator-active evidence.
8. Record build, device/iOS version, process IDs, mapped bytes, heap-attachment evidence, and release outcome.

## Evidence vocabulary

Keep these states distinct: `REGION_GRANTED`, `SHMEM_TRANSFERRED`, `REGION_MAPPED`, `HEAP_ATTACHED`, `ALLOCATOR_ACTIVE`, `GAME_PATH_CONFIRMED`, `RESIDENCY_OBSERVED`, and `STABILITY_VALIDATED`.

A successful XPC round trip proves transport only. It does not prove that game allocations use the region, that pages are physically resident, or that Jetsam risk is eliminated.
