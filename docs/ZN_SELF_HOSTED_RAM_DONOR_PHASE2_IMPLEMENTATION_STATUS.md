# ZN Self-Hosted RAM Donor — Phase 2 Manager Extraction Status

Branch: `codex/sidestore-donor-provider-v1`

Status: partial implementation committed; static source assertions updated; build and device verification pending.

## Implemented in this phase

- Added `MultitaskSupport/ZNDonorManager.h/.m` as a process-lifetime singleton.
- Serialized Manager state changes on a dedicated serial dispatch queue.
- Added immutable random scene-owner IDs and one process-wide generation ID.
- Moved Provider XPC connection ownership out of the scene Host and into the Manager, keyed by scene owner plus authenticated Guest connection owner.
- Moved Host-side region metadata and lifecycle state into the Manager.
- Added per-connection invalidation handling and per-scene interruption handling. Scene A cleanup targets only Scene A records and Provider connections.
- Provider XPC interruption now quarantines only that Guest connection's regions while preserving the scene's ability to establish a replacement connection.
- The asynchronous map-acknowledgement callback captures the authenticated Guest connection key before leaving the NSXPC callback context.
- Added App Group metadata persistence at `Library/StrataDonor/Manager/region-ownership.json`.
- On Manager restart, recovered records are changed to `Unknown` using the existing fail-closed lifecycle contract. Metadata is preserved; uncertain backing files are not automatically deleted.
- Changed `ZNRAMDonorHost` into a scene-scoped Guest Bridge frontend for the Manager-owned connection and region records.
- Updated `Tests/donor-lifecycle-tests/verify-production-source.py` with source invariants for Manager ownership and scene isolation.
- The new Objective-C files are under the existing `MultitaskSupport` filesystem-synchronized Xcode group. The current Xcode project group excludes selected files from the SwiftUI Headers phase, not from the LiveContainer Sources phase.

## Not implemented yet

- SideStore Provider quota/session authority has **not** been fully ported into the Manager.
- Region file creation, `ftruncate`, `mmap(MAP_SHARED)`, backing file descriptors and mappings are still owned by the SideStore Provider.
- SideStore rendezvous and the Guest Bridge's upstream Provider connection are still present. SideStore remains a runtime dependency at this point.
- Process-restart recovery has not yet independently reconciled Manager metadata with live Provider state or exact Guest process identity.
- No `xpc_shmem` transport has been wired.
- No private decoder bypass has been added.

## Verification status

- Source changes: committed.
- Static verifier: updated, but not executed in this environment. A separate source-level sanity pass checked Manager integration, owner scoping, restart quarantine, and Codemagic verifier wiring; those checks passed.
- Codemagic build/test: not run.
- iPhone on-device tests: not run.
- Guest heap attachment, allocator activity, physical residency and Jetsam stability: NOT VERIFIED.

## Next gates

1. Run the Codemagic source verifier and compile the LiveContainer target.
2. Fix any compiler or static-check failures before extending the migration.
3. Add explicit two-scene ownership regression tests and verify one scene's interruption cannot mutate the other.
4. Port Provider quota/session/region authority into the Manager while preserving the v1 file-backed mapping backend.
5. Only after parity and recovery tests pass, remove SideStore Provider rendezvous and runtime dependency.
