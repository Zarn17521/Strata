# Zn Self-Hosted RAM Donor Migration

Status: design/audit plan only. This document does not claim implementation, compilation, IPA packaging, or device validation.

## Decision

Remove SideStore as the RAM Donor Provider. Zn's Library becomes the sole owner of the donor service, region quota, region lifecycle, broker, and allocator coordination. SideStore may remain an installation/signing workflow only; it is not part of the runtime RAM path.

Target runtime topology:

```
Zn's Library process
  ├─ Self-hosted Donor Provider / quota authority
  ├─ Region manager (create, map, quarantine, release)
  ├─ Broker / session identity
  └─ Guest XPC endpoint
          │
          └── NxNative guest runtime
                └─ Engine-specific allocator adapters
```

This removes the current SideStore Provider -> Library broker hop. It does not remove the Library -> NxNative guest XPC boundary. The guest must still receive a bounded region through a supported, authenticated transport.

## Findings from current branches

### Strata: `codex/sidestore-donor-provider-v1`

- `LiveProcess/ZNDonorProvider.m` implements `ZNDonorProviderV1` as a SideStore LiveProcess service. It restricts incoming connections to an expected Library PID.
- Provider quota is computed from a configured cap, physical-memory ceiling, and process-available-memory reserve. The quota is not a promise of physical residency.
- Regions are file-backed in the App Group container and mapped with `mmap(MAP_SHARED)`.
- `LiveProcess/StrataRAMDonorTest.h` separates the Provider contract (`ZNDonorProviderV1`) from the guest-facing diagnostic contract (`ZNDonorGuestBridgeV1`).
- The current guest-facing diagnostic API still returns an App Group relative path and byte count. It is not the planned XPC shared-memory envelope transport.
- The current implementation must be audited for the exact Library-side broker listener and endpoint export before changing process ownership.

### NxNative: `codex/zn-universal-ram-donor-adapter`

- `dm/ios/Sources/zn_donor_bridge.m` currently connects to the Guest Bridge, requests a region, opens the App Group backing file, maps it, and reports a guest mapping acknowledgement.
- The current bridge is still file-backed v1; it is not yet wired to the isolated `DMZNXPCShmemEnvelope` prototype.
- `dm/ios/project.yml` already obtains `PRODUCT_BUNDLE_IDENTIFIER` and `bundleIdPrefix` from `${DM_BUNDLE_ID}`; preserve this build-time configurability and validate it rather than hard-coding a new identifier.

## Required migration

1. Identify the actual Library-side broker implementation, endpoint ownership, process identity checks, and current App Group configuration.
2. Move Provider ownership into the Zn's Library host process. The Library process must create and own the region and quota state; do not merely relabel the existing SideStore process.
3. Preserve session tokens, connection ownership, region UUID/generation, lifecycle quarantine, and safe-release rules. A guest acknowledgement alone is not independent proof of mapping or heap attachment.
4. Keep the existing v1 file-backed path as a compatibility fallback while designing a versioned v2 XPC shared-memory transfer.
5. Integrate the XPC shmem envelope only after secure class allowlisting and an on-device two-process round-trip test pass. Do not use a broad private NSXPCDecoder validation bypass.
6. Keep NxNative allocator integration bounded and engine-specific. Do not claim arbitrary game IPAs or every engine automatically use donor memory.
7. Retain runtime evidence stages separately: region transferred, region mapped, heap attached, allocator active, game path confirmed, residency observed, and stability validated.
8. Keep build, signing, and IPA packaging in Codemagic. No build or runtime PASS is implied by this document.

## Custom Bundle ID and signing configuration

- Do not hard-code a personal/team-specific Bundle ID in source files.
- Make the Zn's Library app Bundle ID a required build-time setting (for example, `ZN_LIBRARY_BUNDLE_ID`) and validate it as a reverse-DNS identifier before generating the Xcode project or Info.plist.
- Do not leave `CFBundleIdentifier` empty in a signed IPA. iOS installation and signing require a concrete Bundle ID at build/sign time.
- Treat the App Group identifier as a separate required signing setting (for example, `ZN_APP_GROUP_ID`). It must be authorized by the provisioning profile and match across every process that accesses the shared container.
- Keep extension bundle identifiers derived from the configured host Bundle ID using explicit suffixes; validate that each extension ID is unique and consistent with the embedded appex and provisioning profile.
- Do not infer or silently reuse the previous Team ID, Bundle ID, or App Group. The build should fail clearly when required signing settings are absent or inconsistent.

## Acceptance gates

- Static audit: no runtime dependency on SideStore Provider endpoint, Provider PID, or SideStore-only rendezvous remains in the Zn's Library RAM path.
- Build audit: generated app and extension bundle IDs, App Group entitlements, and embedded provisioning profiles agree.
- XPC transport: authenticated Library-to-NxNative round-trip passes in both directions with exact size/type checks.
- Allocator: bounded allocator tests pass against the actual mapped donor region, not only a heap allocated by the unit-test process.
- Runtime: report heap attachment and allocator activity separately from mapping acknowledgement.
- Stability: repeated launch/close/reconnect tests complete without premature region release, leaks, or process termination.

Until each gate has corresponding evidence, mark it NOT VERIFIED or BLOCKED rather than PASS.
