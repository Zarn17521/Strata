# XPC Shmem two-process probe (Test A)

Status: **prototype source only**. It has not been added to an Xcode target, compiled, run on a device, or accepted as a transport PASS.

## What this probe checks

- A sender creates a 16 MiB file-backed `mmap(MAP_SHARED)` region.
- The sender wraps that mapping with `xpc_shmem_create`.
- A narrowly scoped `NSSecureCoding` envelope carries only an `XPC_TYPE_SHMEM` object plus region/generation UUIDs and the exact length.
- A separate receiver process maps it with `xpc_shmem_map`, validates the sender's marker, writes a reply marker, and calls `munmap` before acknowledging.
- The sender checks the returned length, both UUIDs, status, and the reply marker in its original mapping.

This tests transport and lifecycle ordering only. It does not test an allocator, physical residency, Jetsam behavior, or game heap routing.

## Files

- `ZNXPCShmemEnvelope.h/.m`: strict secure-coding carrier. It rejects non-NSXPCCoder coders, non-shmem XPC objects, zero/oversized lengths, and non-page-aligned lengths.
- `ZNXPCShmemProbeProtocol.h`: the isolated probe RPC contract and exact argument class allowlist.
- `ZNXPCShmemProbeService.m`: receiver-side map/read/write/unmap operation.

## Integration gate

1. Add these files to a dedicated test-only host/extension target pair; do not add them to the production Donor interfaces.
2. Create a temporary file in the test host's container, `ftruncate` it to exactly 16 MiB, and map it with `PROT_READ | PROT_WRITE, MAP_SHARED`.
3. Write `ZNSHMEM1` at offset zero, create the XPC shmem object, and construct an envelope with fresh region and generation UUIDs.
4. Connect the host to the test extension using an anonymous `NSXPCListenerEndpoint`. Set `remoteObjectInterface` to `ZNXPCShmemProbeInterface()`; export `ZNXPCShmemProbeService` from the receiver.
5. Call `ZNRunXPCShmemProbe(endpoint, &error)` from a background thread. It creates the MAP_SHARED file, transfers the envelope, waits up to 20 seconds, validates the receiver reply and checks `ZNACK001` at the final eight bytes of the sender mapping.
6. The client unlinks the backing file only after an explicit receiver-unmap acknowledgement. On timeout or ambiguous cleanup it leaves the file quarantined for later process-exit reconciliation.

The `NSXPCInterface` class allowlist is deliberately limited to the envelope argument. The envelope itself decodes its UUIDs with `decodeObjectOfClass:` and its shmem object with `decodeXPCObjectOfType:XPC_TYPE_SHMEM`. Do not add broad decoder bypasses or allow arbitrary classes.

## Negative tests still required

- Wrong XPC object type.
- Zero, oversized, non-page-aligned, or truncated mapping.
- Mismatched region/generation UUID.
- Corrupt input marker.
- Duplicate or stale reply.
- Receiver disconnect before unmap acknowledgement.
- Sender cleanup attempted before the receiver acknowledgement.

## Important limitations

- The receiver and sender implementations are source prototypes; they are not yet wired to a real second process.
- The test target must use the project's supported iOS XPC endpoint mechanism and matching entitlements. A same-process unit test is not an acceptable substitute.
- Do not infer that `xpc_shmem` creates extra physical RAM or removes the device's global memory-pressure/Jetsam limits.
- Keep Provider v1 file-backed App Group mmap unchanged until this test passes on the user's iPhone.
