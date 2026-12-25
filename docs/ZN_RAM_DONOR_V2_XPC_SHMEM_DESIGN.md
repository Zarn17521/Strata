# RAM Donor v2: XPC shared-memory transport design

Status: DESIGN ONLY — no runtime implementation or PASS claim.

Base branch: `codex/sidestore-donor-provider-v1`
Base commit inspected: `9bf3f5f4ed7cc0cff75d37933a63278932c41d43`

## Goals

- Preserve the existing Provider v1 file-backed App Group mmap transport as the compatibility fallback.
- Add an independently negotiated v2 transport using the public XPC shared-memory object API.
- Keep SideStore as region owner/quota authority and Zn's Library as broker.
- Separate transport mapping evidence from allocator attachment and real allocation evidence.
- Fail closed on disconnect, ambiguous ownership, failed unmap, or missing release acknowledgement.

## Public API facts

Apple documents `xpc_shmem_create(region, length)` as boxing an already shared `mmap(MAP_SHARED)` region; it does not make malloc memory shareable. The receiver maps it with `xpc_shmem_map`, checks the returned length, and releases the mapping with `munmap`.

Apple also documents `NSXPCCoder.encodeXPCObject(_:forKey:)` and `decodeXPCObject(ofType:forKey:)` for carrying an XPC object through an NSXPCConnection custom coding path. This supports a prototype design using a narrowly scoped `NSSecureCoding` wrapper that checks for `NSXPCCoder` before encoding or decoding the `XPC_TYPE_SHMEM` object.

This is a design inference from public API documentation, not yet a verified iOS runtime result. The first implementation milestone must be a tiny two-process transport test, not a production allocator change.

## Version negotiation

Provider v1 remains unchanged. Add a separate Guest Bridge v2 capability set:

- `shared-region-v1`: existing App Group file-backed mmap fallback.
- `xpc-shmem-v2`: XPC shmem object transport.
- `explicit-map-ack-v2`: receiver reports mapping length and region generation.
- `explicit-release-ack-v2`: receiver confirms unmap before Provider release.

Negotiate the highest mutually supported version. If v2 wrapper encoding, decoding, mapping, or validation fails, fall back to v1 only when the session policy permits it. Never silently reinterpret a v1 path string as a v2 shared-memory object.

## Proposed v2 message contract

1. `openSession`: guest bundle ID, protocol version range, requested capabilities, session nonce.
2. `requestRegion`: session token, region purpose, minimum/preferred bytes, alignment, quota class.
3. `transferRegion`: region UUID, generation UUID, exact byte length, XPC shmem wrapper.
4. `mappingResult`: region UUID + generation UUID, mapped byte length, receiver PID, mapping status.
5. `heapAttached`: allocator adapter ID/version, region UUID + generation UUID, usable arena bounds, attach result.
6. `allocatorActive`: adapter ID/version, successful test-allocation/free counters, current live bytes.
7. `releaseRequest`: stop new allocations, drain outstanding allocations, detach allocator.
8. `unmapAck`: receiver confirms allocator detached and mapping unmapped.
9. `releaseAck`: Provider confirms backing region retired and quota returned.

All sizes must be overflow-checked, page-aligned where required, and bounded by the live Provider grant. Region UUID and generation UUID prevent stale acknowledgements from releasing a newer mapping.

## Evidence levels (never collapse these)

- `REGION_TRANSFERRED`: the XPC shmem object crossed the IPC boundary.
- `REGION_MAPPED`: receiver mapped the object and returned the exact mapped length.
- `HEAP_ATTACHED`: a named allocator adapter initialized against a bounded arena.
- `ALLOCATOR_ACTIVE`: test allocations were written/read/freed through that adapter.
- `GAME_PATH_CONFIRMED`: a supported game's actual allocation call path reached the adapter.
- `RESIDENCY_OBSERVED`: memory and process telemetry corroborate physical residency/dirty pages.
- `STABILITY_VALIDATED`: repeated workload and memory-pressure/Jetsam observation completed.

A guest-provided acknowledgement is protocol evidence, not independent proof of physical residency or that every game allocation uses the arena. Report the evidence source and confidence for each stage.

## Lifecycle and safety

- Provider remains sole authority for quota, region identity, and backing-resource release.
- Library broker validates the Provider session, guest identity, protocol version, and region generation.
- Do not release on XPC disconnect alone. Mark the region orphaned/quarantined until explicit unmap acknowledgement or independently verified exact-process exit.
- Never reclaim a region while the guest may still hold pointers into it.
- Do not use a broad private NSXPCDecoder validation bypass. The v2 wrapper must use public NSXPCCoder APIs and strict type checking.
- Do not replace arbitrary game heaps, GPU heaps, VM reservations, or BOTW `g_heap`/`g_alias` boundaries.
- The donor arena is only consumed by an allocator adapter that explicitly opts in; unsupported engines retain their native allocator.

## Implementation milestones

1. Add a minimal iOS two-process XPC shmem round-trip test using a small MAP_SHARED region and a custom NSXPCCoder wrapper.
2. Verify receiver sees the exact byte length, can read/write a nonce pattern, and can unmap; verify Provider does not release before the acknowledgement.
3. Add v2 negotiation and transfer methods alongside v1, without changing v1 behavior.
4. Add allocator attach/active evidence to the NxNative adapter. Start with existing supported UE allocator paths.
5. Add adapters for other engines only after each engine's allocation/free/realloc contract is identified and tested.
6. Add runtime telemetry and memory-pressure/Jetsam validation on device.
7. Build and package via Codemagic only; do not use GitHub Actions as a build runner.

## Acceptance criteria

- Unit tests: message validation, size overflow, alignment, stale generation, lifecycle state transitions.
- IPC test: transfer/map/read/write/unmap/release succeeds across two real processes.
- Negative tests: wrong XPC object type, truncated/oversized region, stale generation, disconnect-before-unmap, duplicate release, and invalid guest identity all fail closed.
- Allocator test: allocation, alignment, ownership, realloc, free, coalescing, and zero-live-allocation shutdown.
- Runtime test: real supported game allocation path uses the donor arena; source/build-only evidence is insufficient.
- Memory test: physical residency/dirty pages and Jetsam/stability are observed separately from `phys_footprint` changes.

## Current implementation status

No v2 source implementation, IPA build, Codemagic run, or device runtime test is included in this design commit. Provider v1 and the current NxNative file-backed mmap bridge remain the only implementation baseline.


## Source audit addendum (2026-12-26)

The current source confirms that the transport has two distinct XPC hops; v2 must be designed for both rather than adding an envelope only to NxNative:

1. **SideStore Provider endpoint → Library broker.** `LiveProcess/ZNDonorProvider.m` exports `ZNDonorProviderV1` from `listener:shouldAcceptNewConnection:`. It restricts the connecting process to the expected Library host PID. The current Provider API returns an App Group relative file path and byte count; it does not transfer an `xpc_shmem` object.
2. **Library broker / LiveProcess guest endpoint → NxNative guest.** `LiveProcess/StrataRAMDonorTest.h` defines `ZNDonorGuestBridgeV1`; `LiveProcess/StrataRAMDonorTest.m` connects with `interfaceWithProtocol:@protocol(ZNDonorGuestBridgeV1)`. The current guest-facing contract likewise returns an App Group relative path. The diagnostic bridge is not itself a production allocator transport.
3. **NxNative consumer.** `dm/ios/Sources/zn_donor_bridge.m` connects to the bootstrap listener endpoint with `DMZNRAMDonorGuestBridgeV1`, then opens a session, requests a region, opens the App Group file, maps it with `mmap(MAP_SHARED)`, and sends a byte-count mapping acknowledgement. This remains v1 file-backed transport.

### Required v2 boundary work

- Define one versioned, typed transfer envelope and a narrow v2 method at each hop that actually carries the region. Do not add the envelope to unrelated rendezvous methods.
- Add the secure-coding class allowlist to the exact interface selector and argument/reply direction on each receiving NSXPCInterface. Verify the concrete wrapper class and XPC object type; reject all other classes/types.
- Keep the v1 selectors and path-based behavior intact. Negotiate v2 explicitly and use v1 only as an explicit fallback.
- Treat the Library broker as a security boundary: validate Provider grant/session, guest identity, byte length, region ID/generation, and lifecycle before forwarding the object. Never trust a Guest-reported PID or mapping acknowledgement as independent proof.
- A successful Provider→Library transfer does not prove Library→Guest transfer. Record separate transfer/mapping evidence for both hops, then separately record allocator attachment and game-path use.

### Current source-audit result

- Confirmed: both current XPC contracts are v1 and path-based; NxNative maps the shared App Group file.
- Confirmed: the Provider endpoint is PID-restricted to the Library host.
- Not implemented: v2 methods, per-hop secure class allowlists, shmem forwarding, or production integration.
- Not verified: Xcode compilation, Codemagic build, real two-hop XPC shmem round-trip, iPhone runtime behavior, physical residency, or Jetsam stability.

This addendum is a source audit only. It does not change runtime code or claim a build/test pass.
