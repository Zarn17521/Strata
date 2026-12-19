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


## Consolidation audit update — 2026-12-19

This section records a source-level audit of the older implementation branches. It is deliberately not an implementation-complete claim.

### Reuse decisions

- `codex/zn-ram-donor-hyperprocess-integration` is the direct parent of this plan branch: this branch is one commit ahead of it. Keep this plan branch as the integration base.
- `codex/sidestore-donor-provider-v1` is not safe to merge wholesale. Compared with this branch it is diverged (639 commits ahead / 62 behind, common ancestor `5cb5268f21aad0b6014e4e9113fdc8032febaa38`) and changes many UI, project, workflow, entitlement, and resource files. Select individual provider/protocol files only after reviewing their call sites.
- `codex/zn-donor-adapter-no-launcher-v1` is also diverged (297 ahead / 62 behind, same common ancestor). Do not merge it wholesale.
- Prior successful CI runs on XPC allocation, shared-memory read/write, hyperprocess integration, and adapter branches are historical compile/test evidence only. They do not prove Main-App PID execution or real BOTW allocator adoption.

### Important provider ownership finding

The old SideStore-provider branch contains a `ZNDonorProvider` implementation file and a provider rendezvous endpoint, but its current source wiring does not yet satisfy the intended ownership topology:

- `MultitaskSupport/AppSceneViewController.m` still defines and instantiates `ZNRAMDonorHost` for the selected guest. That is the guest bridge hosted by the Library's scene/host path.
- The same file's bridge connects upstream to `ZNDonorProviderV1` using `ZNGetDonorProviderEndpoint()`.
- `LiveProcess/main.m` imports `ZNDonorProvider.h`, but the audited file has no provider-service startup call or provider-service construction. It still exposes `ZNLiveProcessCopyDonorBootstrap` for a guest-extension runtime and labels that execution mode `guestExtension`.
- Therefore, the branch's provider class and auto-connect code are not evidence that the Provider is actually running inside the SideStore LiveProcess. The old host bridge is still present, and the provider launch/lifecycle wiring remains an implementation gate.

Do not remove the host bridge until the SideStore LiveProcess provider is actually started, authenticated rendezvous is verified, and the Main-App client path has passed an end-to-end test.

### NxNative embedding status

The open NxNative PR #3 branch `codex/nxnative-embeddable-runtime-v1` adds a host-facing runtime API and a compile mode that omits the standalone `UIApplicationMain` lifecycle. This is the correct first extraction direction, but it is not yet integrated into the Strata Xcode target and does not prove runtime execution inside the ZN Main App PID. Its latest test run at audit time (`50370986187`, commit `7b040f1bbeda04dc27af2116bbc23416ebbdc5bc`) was queued, not passed.

### Required next implementation order

1. Finish and verify the NxNative embeddable-runtime PR independently; do not copy its files into Strata until its CI result is green and its API/source list is stable.
2. Add NxNative source files to a dedicated Strata Main-App runtime target/group, with the standalone app entry point excluded. Keep the Main App as the only UIApplication/scene/window owner.
3. Implement and start the SideStore LiveProcess Provider service from the actual LiveProcess lifecycle. The provider must own listener, session, region files, quotas, and cleanup. Keep Refresh XPC separate.
4. Add a Main-App-only Donor client/coordinator and bounded mapping test. Confirm the mapping test PID equals the SwiftUI Main App PID; do not route this mode through `LiveProcess` guest bootstrap.
5. Only after the above, implement the single Main-App Donor pool API and route a specific NxNative allocation boundary through it. Keep ordinary BOTW heap allocation adoption as a separate acceptance gate until allocation/free/realloc ownership is proven.

### Protected invariants

- Do not modify the Donor ABI baseline `8a63e8b`, donor-abi CI baseline `5094b7f`, or Runtime Contract Mock baseline `19f097d` as part of this consolidation.
- Do not change BOTW ROMFS/ExeFS/game data or require the user to rebuild/rebundle it.
- Do not claim that a successful shared mapping means BOTW allocations use Donor memory.
- Do not claim Main-App execution until the runtime's `getpid()` is verified against the SwiftUI Main App PID and no LiveProcess guest is launched for that run.


### Follow-up source check: embedded NxNative Donor path is still guest-bridge based

A source review of NxNative PR #3 found that `dm/ios/Sources/zn_donor_transport.m` still resolves `ZNLiveProcessCopyDonorBootstrap` with `dlsym(RTLD_DEFAULT, ...)`, expects the guest bootstrap dictionary (`endpoint`, `group`, `guest`), and connects to `DMZNDonorGuestBridgeV1`. Its current smoke test explicitly leaves the native allocator unchanged. Consequently, the embeddable runtime API can run the emulator code in the caller's PID, but the Donor transport code in that PR is still coupled to the old LiveProcess guest-extension bootstrap. It is not yet the required Main-App client path.

Required correction before declaring Donor integration complete: introduce a distinct Main-App Donor client API that connects to the authenticated SideStore Provider rendezvous directly (or to a Main-App coordinator backed by it), with no `ZNLiveProcessCopyDonorBootstrap` dependency in Main-App mode. Keep guest-extension compatibility isolated behind a separately selected transport. Add a test asserting Main-App mode refuses the guest bootstrap path and reports the actual `getpid()`.


### Follow-up integration gate — 2026-12-19 (NxNative PR #3 CI and Xcode target audit)

- NxNative PR #3 head `1f58aea729f3be898bd578270cf2300c36fd976d` completed workflow run `50415564780`. The unsigned iOS source build, Mac host/gfx build, sanitizer job, host/CPU gfx tests, and coverage job passed. The Tool tests job failed in two existing repository policy tests: `dm/tools/tests/test_env_switches.py` (environment-switch documentation/table mismatch) and `dm/tools/tests/test_game_profile.py` (repository profile lists generated shader tables/plain manifests). These files are not among PR #3's changed files, so the failures are not shown to be caused by the embedding API change. The PR remains draft; do not describe the full workflow as green.
- The current NxNative `dm/ios/project.yml` defines only the `DmIOS` application target. Its generated build pipeline compiles game-specific sources/modules and stages large game resources into an app bundle. PR #3 exposes C entry points but does not produce a reusable framework/static library target or a host-consumable binary artifact. Therefore Strata cannot yet link the runtime by importing the header alone.
- The Strata `LiveContainer.xcodeproj/project.pbxproj` currently has no NxNative runtime framework/library target or NxNative source/resource integration. The SwiftUI Main App entry point remains the sole host lifecycle owner, while `LCAppModel.runApp` continues to select guest/multitask execution for ordinary library apps. No Main-App emulator route has been added.
- Next code milestone is now explicitly two-sided: (a) NxNative must expose a distributable embeddable runtime product with the generated game modules and runtime resources separated from its standalone app target; (b) Strata must link that product into the Main App target and present its controller without calling `runApp`, opening a `MultitaskAppWindow`, or invoking the LiveProcess extension. Only then can a same-PID runtime test be built.
- Do not copy the NxNative application target wholesale into Strata or stage BOTW ROMFS/ExeFS into a new IPA as a shortcut. Keep the user's existing BOTW data untouched. The current PR is an API/lifecycle extraction step only, not a completed embedding deliverable.
