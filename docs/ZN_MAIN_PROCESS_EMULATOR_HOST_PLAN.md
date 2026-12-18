# ZN Main-App-Process Emulator Host Plan

Status: architecture audit and implementation gates
Branch: `codex/zn-main-process-emulator-host-v1`
Base: `codex/zn-ram-donor-hyperprocess-integration`

## User-approved target

Run emulator runtimes and their games inside the ZN's Library SwiftUI **Main App Process**. Do not launch those runtimes in the LiveProcess guest-extension process. SideStore remains the external Donor provider. The Main App Process owns the Donor coordinator and one shared pool.

This plan does not claim that the implementation is complete or that SideStore can increase the device's physical RAM.

## Source audit: current execution model

### ZN's Library / Strata

- The app entry point is `LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift`, an `@main` SwiftUI App with its own UIApplication delegate and scenes.
- The existing library launch action `LCAppModel.launchFromLibrary(...)` calls `runApp(...)`. That is the existing guest-launch path, not an in-process emulator-host API.
- The project has a distinct `LiveProcess` app-extension target. `LiveProcess/main.m` receives extension launch metadata and calls `LCRunGuestExtension(...)` when `LCGuestExtension` is supplied.
- The existing host/LiveProcess auxiliary NSXPC channel and Donor ping are control-plane mechanisms. They do not put the emulator into the SwiftUI Main App Process and do not themselves make Donor memory available to allocations.
- The existing `ZNMemoryDonorClient` is an opt-in diagnostic client for a separate ExtensionKit helper and a bounded shared-mapping proof. It is not the final SideStore provider-to-Main-App Donor pool.

### NxNative / BOTW

- `dm/ios/Sources/main.m` is currently a standalone iOS application entry point. It calls `UIApplicationMain`, declares its own UIApplicationDelegate and SceneDelegate, creates its own UIWindow/root controller, prepares game paths/environment, and starts `dm_main` on a dedicated 64 MiB stack thread.
- Linking this executable entry point into the SwiftUI Main App would create a second application lifecycle. It cannot simply be loaded as-is into the existing app process.
- NxNative has a bounded Donor transport smoke-test entry point, but its current bootstrap lookup is designed around the LiveProcess guest path. The smoke test does not route BOTW allocations to Donor memory.
- BOTW's exact allocator ownership and safe allocation/free/reallocation interception remain a separate gate. A mapped Donor region is not proof that BOTW heap allocations use it.

## Required architecture

```
SideStore LiveProcess (provider)
          |
          | authenticated, versioned provider protocol
          v
ZN's Library SwiftUI Main App Process
  - Donor coordinator / session owner
  - one bounded shared Donor pool
  - emulator runtime registry
  - embedded NxNative runtime + BOTW
  - later: embedded MeloVertex runtime + games
```

There must be no LiveProcess guest-extension hop for a runtime explicitly selected for Main-App execution. The app may retain the existing guest-extension launch route as a compatibility fallback during development, but the Main-App mode itself must be proven to run in the Main App PID.

## Implementation strategy

1. **Extract NxNative from an app executable into an embeddable runtime.**
   - Separate the emulator/game core and iOS rendering/input front end from the standalone `main()` / `UIApplicationMain` lifecycle.
   - Expose a narrow host API that accepts a host-owned container/controller and runtime configuration.
   - Preserve the existing game-data lookup rules, save paths, rendering, input, orientation, JIT requirements, and teardown behavior.
   - Do not rebuild, rewrite, or repackage BOTW ROMFS/ExeFS/game data. Only the host/runtime integration code may change.
2. **Embed the runtime in the ZN Main App UI.**
   - Host the NxNative rendering controller inside a SwiftUI-owned UIKit presentation.
   - Keep runtime start/stop, foreground/background, audio, Metal, and orientation lifecycle owned by the Main App.
   - Verify `getpid()` from the runtime equals the SwiftUI Main App PID; verify no LiveProcess guest is launched.
3. **Connect SideStore provider to the Main-App Donor coordinator.**
   - Reuse the already-established provider relationship only after verifying the exact installed identities, protocol, authorization, and lifecycle.
   - Establish a bounded region request/map/nonce read-write test from the Main App Process itself.
   - Keep ownership, release acknowledgements, interruption handling, and memory-pressure cleanup explicit.
4. **Expose a shared allocator service.**
   - Provide one Main-App-owned Donor pool and stable allocation/release API.
   - Emulator-specific adapters are avoidable only where the runtime can route allocations through this common API or a proven allocator boundary. Merely loading an emulator into the same process does not make its existing malloc/new/guest heap allocations use the pool automatically.
   - Do not globally interpose malloc/new or return Donor pointers to BOTW until alignment, realloc, free, pointer-range, GPU sharing, and shutdown semantics are proven.
5. **Prove real BOTW heap use.**
   - Trace the exact BOTW 1.9.0 allocator interface and ownership paths.
   - Demonstrate a BOTW-owned allocation backed by the mapped Donor pool, then verify read/write, free/realloc, teardown, and memory pressure.
   - Until then, keep Donor-backed BOTW allocation disabled and preserve native allocation fallback.

## Hard constraints

- Preserve Donor ABI `8a63e8b`, donor-abi CI baseline `5094b7f`, and Runtime Contract Mock `19f097d`.
- Do not modify protected baselines without separate validation.
- Do not alter the user's existing BOTW IPA, ROMFS, ExeFS, NSP, or game data.
- Do not claim Donor memory is extra physical RAM or bypasses iOS memory accounting / jetsam.
- Do not report a stage as PASS unless the exact Main-App-process runtime evidence exists.
- Keep the existing guest path available until Main-App runtime startup and cleanup pass on a signed device build.

## Acceptance gates

- [ ] NxNative core/front-end can be built as an embeddable component without its own `UIApplicationMain`.
- [ ] ZN Main App can present and stop NxNative without launching LiveProcess.
- [ ] Runtime PID equals Main App PID; no guest-extension process is involved.
- [ ] SideStore provider session is authenticated from the Main App Process.
- [ ] Main App maps and verifies a bounded shared region and releases it cleanly.
- [ ] Shared allocator API is exercised by a test runtime allocation.
- [ ] BOTW-specific allocator ownership and free/realloc/GPU semantics are proven before enabling BOTW Donor allocations.
- [ ] Existing BOTW game data and protected Donor baselines remain unchanged.

## Current conclusion

The requested architecture is a substantial runtime refactor, not a launch-setting change. The first code milestone is to split NxNative's standalone iOS app lifecycle from its emulator runtime and embed that runtime as a controller/library in ZN's SwiftUI Main App. Donor allocator integration follows only after Main-App PID and provider mapping are proven.
