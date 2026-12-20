# Project Zn X Astra 6.3 — Phase 0 Audit

**Audit date:** 2026-12-21  
**Repository:** `Zarn17521/Strata`  
**Audited branch:** `codex/sidestore-donor-provider-v1`  
**Build evidence:** GitHub Actions run #1219 (`50673564614`), commit `fec64cb25293027e9aadc87c89423c23da034667`

## Phase 0 result

**PARTIAL PASS — Architecture, source inventory, automated source checks, archive, and signed Host entitlement audit passed. Phase 0 exit remains BLOCKED pending device/runtime evidence.**

Do not interpret the successful source harness or IPA build as proof of physical RAM donation, actual game allocator backing, or device stability. The user requires each phase to be evidence-verified before proceeding. Phase 1 must not be marked started/completed until the outstanding Phase 0 exit gates below are resolved.

## Scope and branch guard

- Inspection and documentation target: `codex/sidestore-donor-provider-v1`.
- No implementation source, ABI, runtime contract, or protected baseline was changed by this audit update.
- All project implementation remains restricted to this branch.
- Protected references retained without modification: Donor ABI `8a63e8b`, donor-abi CI `5094b7f`, Runtime Contract Mock `19f097d`.

## Architecture inventory

| Layer | Source evidence | Audit finding |
|---|---|---|
| SideStore Provider rendezvous | `SideStoreSupport/SideStore.swift`, `SideStoreSupport/XPCServer.m` | One-shot session/nonce rendezvous and endpoint handoff are implemented. |
| Provider service | `LiveProcess/ZNDonorProvider.m` | Versioned XPC provider, connection-owned sessions, capacity checks, App Group region files, `ftruncate`, `MAP_SHARED`, map acknowledgement, and release cleanup are present. |
| Library Host bridge | `MultitaskSupport/AppSceneViewController.m` | Guest identity check, Provider connection, region request/forwarding, map acknowledgement, release, and connection-scoped cleanup are present. |
| Guest bootstrap | `LiveProcess/main.m`, `LiveProcess/ZNDonorBootstrap.h` | Exports `ZNLiveProcessCopyDonorBootstrap()` and constructs endpoint/group/guest/protocol metadata when enabled. |
| Guest memory diagnostics | `LiveProcess/StrataGuestMemory.m`, `LiveContainer/StrataProcessMemory.m` | Process memory diagnostics exist; they do not prove the Game allocator uses the Donor region. |
| HUD | `LiveContainerSwiftUI/Views/StrataMemoryOverlay.swift` | Separates Provider connection, mapped bytes, and dirty-byte usage; missing/stale samples are displayed as unavailable. |
| Source regression | `.github/scripts/verify_ram_donor_harness.py` | Source-structure assertions pass; they do not execute the device runtime harness or prove allocator integration. |

## Confirmed findings

1. Provider registration, session ownership, App Group file-backed shared-region allocation, mapping acknowledgement, and lifecycle cleanup are represented in source.
2. Provider registration and Guest Bridge mapping are distinct states. Provider CONNECTED is not proof that a game heap is backed by Donor memory.
3. Host runtime status writes `guestAllocationTelemetryAvailable = false`. It labels a mapped region as guest heap backing only when the acknowledged region purpose and byte count match the expected NxNative heap-backing request.
4. The host's matching purpose/size/map-ack check is a protocol assertion, not independent proof that the game's allocator routes allocations into that region.
5. The HUD reads `donor-guest-memory.json` and its `dirtyBytes` field, but no authoritative writer for that Donor dirty-page report was identified in the inspected guest diagnostics source.
6. The exported Guest bootstrap C entry point is present in Strata. A verified NxNative call-site and allocator integration were not established by this audit. This remains an explicit downstream gate.
7. The runtime harness source includes XPC ping, shared-memory read/write, lifecycle, isolation, Donor manager quota, disconnect cleanup, and sparse virtual-mapping probes. Sparse virtual mapping is explicitly not physical RAM donation.
8. The opt-in runtime test is launched from `LiveProcess/main.m` only when `znRAMDonorTest` is armed and a runtime endpoint/group are supplied. Its report is written to the App Group path `Library/StrataDiagnostics/ram-donor-test.json`. No device-generated report from the current installed build was attached to or independently verified in the GitHub Actions run.
9. The test's `allocator-smoke-test` path requests/maps a Donor region and writes to it, but this is a diagnostic mapping test—not proof that NxNative's real game allocator uses the region.
10. In-process jetsam behavior is explicitly not verifiable by the current harness.

## Build and signing evidence

GitHub Actions run #1219 (`50673564614`) was freshly re-queried on 2026-12-21 and returned **completed / success** for branch `codex/sidestore-donor-provider-v1`, commit `fec64cb25293027e9aadc87c89423c23da034667`.

The job's steps reported success for:
- Strata source regression checks
- RAM Donor runtime harness source checks
- Xcode Archive
- iOS entitlement signing handoff audit
- IPA creation
- Signed entitlement audit for archive and packaged IPAs
- Artifact uploads

The run's artifact listing was freshly verified:
- `ZN-Library-v1.0.0-Beta.ipa` — artifact `17385252830`
- `ZN-Library-v1.0.0-Beta+SideStore.ipa` — artifact `17385900707`
- `ZN-iOS-Entitlements-Audit` — artifact `17385362167`
- `ZN-Signed-Entitlements-Audit` — artifact `17385129189`
- `archive.xcarchive.tar` — artifact `17385292679`

The workflow audit reports the signed Host identity:
- Team ID: `83K37AS24C`
- Bundle ID: `com.kdt.livecontainer.83K37AS24C`
- App Group: `group.com.SideStore.SideStore.8U62H4VW84.83K37AS24C`
- `com.apple.developer.kernel.increased-memory-limit = true`
- Host/LiveProcess App Group IDs are identical; codesign verification passed.

**Signing limitation:** The Guest source executable is not embedded in the Host IPA, so its independent signature is not covered by this artifact. The workflow also notes that profile authorization cannot be established from an absent embedded provisioning profile; the final SideStore-installed signing state must be checked separately.

A non-fatal archive warning reported that an app extension CFBundleVersion of `1` differs from its containing app's `3.8.13`. It did not fail this build, but should be reviewed before release hardening.

## Phase 0 verification matrix

| Verification area | Result | Evidence / limitation |
|---|---|---|
| Architecture inventory | PASS | Source responsibilities and protocol boundaries inspected. |
| Source audit | PASS (limited scope) | Relevant Provider, Host bridge, bootstrap, memory diagnostics, HUD, and harness source inspected. |
| Automated source checks | PASS | Run #1219 source regression and harness-source steps passed. |
| Xcode archive / IPA | PASS | Run #1219 completed successfully; both IPA artifacts exist. |
| Signed Host entitlements | PASS (artifact scope only) | Workflow signed-entitlement audit passed. |
| Guest installed signature/profile | NOT VERIFIED | Guest executable signature and final installed profile authorization not established. |
| Device runtime harness report | NOT VERIFIED | Need the actual `ram-donor-test.json` from the target iPhone/build. |
| Cross-process shared mapping under installed signing | NOT VERIFIED | No device-generated evidence attached. |
| Actual NxNative Game Heap Donor backing | NOT VERIFIED | No confirmed NxNative allocator call-site/integration evidence. |
| Physical page residency / memory-pressure behavior | NOT VERIFIED | Sparse map probes do not establish committed physical pages or safe device behavior. |
| Jetsam / lifecycle stress on device | NOT VERIFIED | In-process harness cannot verify jetsam; device diagnostics required. |

## Phase 0 exit gates — must close before Phase 1

1. Install the exact SideStore IPA from the verified build on the iPhone and capture the installed Host/LiveProcess identity, App Group entitlement, and profile authorization.
2. Run the opt-in RAM Donor runtime test on-device and retrieve `Library/StrataDiagnostics/ram-donor-test.json`. Review every required boolean and stage; a report file existing is not itself a PASS.
3. Verify Provider registration, Guest bridge connection, cross-process mapping, map ACK, release ACK, disconnect cleanup, and repeated lifecycle results from the device report and logs.
4. Capture device evidence for memory headroom/pressure and inspect system diagnostics for jetsam or termination behavior. Do not label virtual address-space size as donated physical RAM.
5. Keep the actual Game Heap allocator integration as a separate mandatory downstream proof: identify the NxNative allocator call-site and prove allocations use the mapped Donor region. A scratch mapping, a test purpose string, or `guestHeapBackingAttached` alone is insufficient.

**Exit decision: BLOCKED / PARTIAL PASS.** Phase 0 architecture/source/build audit work is complete, but Phase 0 is not fully verified under the project's evidence gate. Do not proceed to Phase 1 until the applicable device/runtime and installed-signing evidence above is reviewed and accepted.

