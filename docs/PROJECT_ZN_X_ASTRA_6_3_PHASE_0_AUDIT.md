# Project Zn X Astra 6.3 — Phase 0 Audit

**Audit date:** 2026-12-21  
**Repository:** `Zarn17521/Strata`  
**Audited branch:** `codex/sidestore-donor-provider-v1`  
**Audited source commit:** `fec64cb25293027e9aadc87c89423c23da034667`  
**Build:** GitHub Actions run #1219 (`50673564614`) — completed successfully

## Phase 0 result

**PASS — Architecture and source/build baseline audit completed.**

This PASS is limited to Phase 0 audit scope. It does **not** certify production RAM donation, actual Game Heap backing, or device runtime behavior. Those are explicit implementation and runtime gates for later phases.

## Scope and branch guard

- Read-only source inspection was performed on `codex/sidestore-donor-provider-v1`.
- No source implementation, ABI, runtime contract, or protected baseline was changed as part of this audit.
- All implementation work for this project remains restricted to this branch.
- Protected reference labels retained: Donor ABI `8a63e8b`, donor-abi CI `5094b7f`, Runtime Contract Mock `19f097d`. Their contents were not rewritten or re-baselined in Phase 0.

## Architecture inventory

| Layer | Source evidence | Audit finding |
|---|---|---|
| SideStore Provider rendezvous | `SideStoreSupport/SideStore.swift`, `SideStoreSupport/XPCServer.m` | One-shot session/nonce rendezvous and endpoint handoff are implemented. |
| Provider service | `LiveProcess/ZNDonorProvider.m` | Versioned XPC provider, connection-owned sessions, capacity checks, App Group region files, `ftruncate`, `MAP_SHARED`, map acknowledgement, and release cleanup are present. |
| Library Host bridge | `MultitaskSupport/AppSceneViewController.m` | Guest identity check, Provider connection, region request/forwarding, map acknowledgement, release, and connection-scoped cleanup are present. |
| Guest bootstrap | `LiveProcess/main.m`, `LiveProcess/ZNDonorBootstrap.h` | Exports `ZNLiveProcessCopyDonorBootstrap()` and constructs endpoint/group/guest/protocol metadata when enabled. |
| Guest memory diagnostics | `LiveProcess/StrataGuestMemory.m`, `LiveContainer/StrataProcessMemory.m` | Process memory diagnostics exist; they are not evidence that the Game allocator uses the Donor region. |
| HUD | `LiveContainerSwiftUI/Views/StrataMemoryOverlay.swift` | Separates Provider connection, mapped bytes, and dirty-byte usage; missing/stale samples are displayed as unavailable. |
| Source regression | `.github/scripts/verify_ram_donor_harness.py` | Source-structure assertions pass; these are not equivalent to an end-to-end game allocator runtime test. |

## Confirmed findings

1. Provider registration, session ownership, App Group file-backed shared-region allocation, mapping acknowledgement, and lifecycle cleanup are represented in source.
2. Provider registration and Guest Bridge mapping are distinct states. Provider CONNECTED must not be presented as proof that a game heap is backed by Donor memory.
3. Host runtime status writes `guestAllocationTelemetryAvailable = false`. It labels a mapped region as guest heap backing only when the acknowledged region purpose and byte count match the expected NxNative heap-backing request.
4. The host's matching purpose/size/map-ack check is a protocol assertion, not independent proof that the game's allocator routes allocations into that region.
5. The HUD reads `donor-guest-memory.json` and its `dirtyBytes` field, but no authoritative writer for that Donor dirty-page report was identified in the inspected guest diagnostics source.
6. The exported Guest bootstrap C entry point is present in Strata. A verified NxNative call-site and allocator integration were not established by this audit. This remains an explicit downstream gate.
7. The RAM Donor source harness includes shared-memory/lifecycle checks and clearly distinguishes virtual mapping probes from physical RAM donation. A successful source harness does not prove device-level physical page residency or game allocator use.
8. In-process jetsam behavior is explicitly not verifiable by the current harness.

## Build and signing evidence

GitHub Actions run #1219 (`50673564614`) completed with success. The job reported success for:
- Strata source regression checks
- RAM Donor runtime harness source checks
- Xcode Archive
- iOS entitlement signing handoff audit
- IPA creation
- Signed entitlement audit for archive and packaged IPAs
- Artifact uploads

Artifacts present:
- `ZN-Library-v1.0.0-Beta.ipa`
- `ZN-Library-v1.0.0-Beta+SideStore.ipa`
- `ZN-iOS-Entitlements-Audit`
- `ZN-Signed-Entitlements-Audit`
- `archive.xcarchive.tar`

The workflow log confirms the signed Host identity:
- Team ID: `83K37AS24C`
- Bundle ID: `com.kdt.livecontainer.83K37AS24C`
- App Group: `group.com.SideStore.SideStore.8U62H4VW84.83K37AS24C`
- `com.apple.developer.kernel.increased-memory-limit = true`
- Host/LiveProcess App Group IDs are identical; codesign verification passed.

**Signing limitation:** The workflow audit notes that the Guest source executable is not embedded in the Host IPA, so its independent signature is not covered by this artifact. It also notes that profile authorization cannot be established from an absent embedded provisioning profile; the final SideStore-installed signing state must be checked separately.

A non-fatal archive warning reported that an app extension CFBundleVersion of `1` differs from its containing app's `3.8.13`. It did not fail this build, but should be reviewed before release hardening.

## Phase 0 exit decision

**Phase 0: COMPLETE.** The current architecture, source responsibilities, baseline branch, build pipeline, signing identity, and unresolved technical risks have been documented.

**Project production readiness: NOT YET VERIFIED.** The following are carried forward as mandatory gates:

- Phase 3: prove the actual NxNative Guest bootstrap call-site and runtime adapter handshake.
- Phase 4: prove the real Game Heap allocator uses the mapped Donor region; do not accept a scratch mapping or purpose-string claim.
- Phase 5: implement/verify authoritative Donor dirty-page or allocator telemetry, with measured values and clear semantics.
- Phase 8: run device-level lifecycle, pressure, background/foreground, disconnect, and cleanup tests.
- Phase 9: verify final SideStore-installed Guest and Host signing/profile authorization on device.

## Next phase

Proceed to **Phase 1 — Provider Foundation**, preserving the current Provider ABI and runtime contract unless a demonstrated defect requires a reviewed change.
