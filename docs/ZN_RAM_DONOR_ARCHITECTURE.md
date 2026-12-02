# ZN RAM Donor — Architecture & Permission Plan

Status: Part 1 design baseline (no runtime donor code enabled yet)
Target branch: beta/v1.0.0

## Goals

Build an experimental, opt-in memory-donor subsystem that can be launched and measured independently from the existing guest process. The first implementation must prove process discovery, signing, App Group access, and XPC health before attempting any guest-memory integration.

This feature does not add physical RAM to the device, change the device-wide memory budget, or guarantee that iOS will retain helper allocations. Moving allocations to another process can change per-process footprint accounting, but the helper still consumes device memory and remains subject to system memory pressure and jetsam.

## Existing repository findings

- The host app already signs with `entitlements.xml`, which contains the increased-memory entitlement and the SideStore/AltStore App Group placeholders.
- `LiveProcess/LiveProcess.entitlements` also includes the increased-memory entitlement and the same App Group placeholders.
- `ShareExtension/ShareExtension.entitlements` has the same App Group placeholders but is a different, existing share extension. It must not be repurposed as the donor.
- `LaunchAppExtension/Info.plist` contains App Intents / Share Extension metadata. It is not a RAM-helper registration file and must not be edited to impersonate the donor.
- `xcconfigs/Global.xcconfig` derives the host bundle identifier and App Group identifiers from signing configuration. The donor must use the same resolved App Group as the host at signing time; do not hardcode a personal Team ID or a device-specific bundle identifier.
- There is currently no dedicated `MemoryHelperExtension` target in `LiveContainer.xcodeproj/project.pbxproj`.

## Architecture decision

1. Keep the existing host app as the coordinator and owner of guest lifecycle.
2. Add a separate, non-UI Memory Helper app-extension target in Part 2. Do not reuse LaunchAppExtension or ShareExtension.
3. On iOS 26 and later, declare a host-owned custom extension point using ExtensionFoundation's `AppExtensionPoint.Definition`. Generate the host's extension-point metadata using `EX_ENABLE_EXTENSION_POINT_GENERATION = YES`.
4. Bind the helper to that exact extension point using ExtensionFoundation's supported binding API. Do not invent a system extension-point identifier or put an unsupported identifier in an unrelated plist.
5. Launch the helper with `AppExtensionProcess`, keep a strong reference to the process for the full session, establish XPC, and invalidate it during orderly teardown.
6. Use the existing signed App Group entitlement only after verifying that the host and helper resolve to the same actual group identifier in the built IPA. Use the App Group container / supported IPC for shared data and synchronization.
7. Do not assume that `com.apple.developer.kernel.increased-memory-limit` grants permission to donate memory or bypass jetsam. Preserve existing entitlement handling; request no new private entitlement.
8. Gate the donor behind explicit opt-in and runtime availability checks. On unsupported iOS versions or failed helper discovery, leave guest launch and existing memory policy unchanged.

## Permission and identity rules

- Host and helper must be signed by the same development team.
- Host and helper bundle identifiers must be distinct, deterministic, and derived from the existing `LIVECONTAINER_BUNDLE_IDENTIFIER` build setting.
- Both targets must carry the same valid App Group identifier selected by the existing signing configuration.
- Never hardcode the user's Team ID, App Group ID, UDID, Apple ID, or provisioning profile.
- Do not copy the existing Share Extension's NSExtension metadata into the donor target.
- Verify the final signed entitlements and embedded extension metadata from the IPA; source plist inspection alone is not sufficient.

## Compatibility

- Existing app deployment target remains unchanged.
- The donor feature is available only where Apple's required ExtensionFoundation APIs are available (iOS 26+); older iOS versions continue with the current guest memory behavior.
- If extension discovery, signing, XPC, or App Group validation fails, disable donation and report a specific diagnostic. Never block normal game launch.

## Part 1 acceptance checklist

- [x] Existing host and process entitlements inspected.
- [x] Existing App Group build-setting scheme inspected.
- [x] Existing extension targets and metadata inspected.
- [x] Confirmed there is no dedicated MemoryHelperExtension target.
- [x] Chosen supported ExtensionFoundation + XPC architecture for iOS 26+.
- [x] Defined compatibility fallback and fail-safe behavior.
- [ ] Part 2: add dedicated helper target and extension-point binding.
- [ ] Part 3: verify generated metadata and helper discovery on a signed device build.
- [ ] Part 4: establish XPC health before any shared-memory allocation.

## Important limitation

A helper process is not extra physical memory. Any donor design must be validated against total device memory pressure, helper and host footprints, and jetsam behavior. Do not advertise donated bytes as additional usable RAM until the guest demonstrably maps and uses the shared region.
