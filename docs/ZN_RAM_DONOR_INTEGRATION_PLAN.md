# ZN RAM Donor + Hyper Process Integration Plan

Target branch: `codex/zn-ram-donor-hyperprocess-integration`
Base branch: `beta/v1.0.0`

## Goal

Integrate the existing ZN RAM Donor, Memory Lab, and XPC experiments into the v1.0.0 beta without changing the stable branch or unrelated JIT, Game Mode, graphics, or FPS behavior.

The goal is a supported, testable helper-process architecture. It must not claim to add physical RAM or let one process directly own another process's private memory.

## Work sequence

1. Audit the existing RAM Donor port, SideStore/ExtensionKit binding fix, XPC diagnostics, and shared-memory experiments. Reuse code only after checking its current source and target configuration.
2. Establish a dedicated helper target and its extension-point configuration using documented Apple APIs supported by the deployment target.
3. Verify host-to-helper launch and XPC connection independently of memory allocation.
4. Add a bounded shared-memory allocation/release protocol with explicit ownership, validation, and cleanup.
5. Add memory-pressure handling and conservative limits; release donor allocations under pressure.
6. Verify signing, embedded extension metadata, and SideStore-resigned bundle identifiers.
7. Build and run on-device tests before describing the feature as working.

## Safety and compatibility constraints

- Do not modify the stable branch.
- Keep the work isolated to this integration branch until tests pass.
- Do not reuse Share, Launch, JIT, or LiveProcess extensions as a memory helper.
- Do not use private APIs, jailbreak-only mechanisms, task ports, or unsupported cross-process memory access.
- Treat shared memory as explicitly shared IPC storage, not as extra physical RAM.
- A successful build is not proof of a successful on-device helper launch or XPC session.
- Keep existing JIT, Game Mode, graphics, and FPS behavior unchanged.

## Acceptance checks

- [x] Dedicated helper target is present in the Xcode project.
- [ ] Host can launch the helper using a supported public API (source added; build/runtime not yet verified).
- [ ] XPC connection completes and a versioned ping/pong succeeds (diagnostic client source added; no build/runtime result yet).
- [ ] Shared-memory region can be created, mapped by both parties, validated, and released (128 MiB proof source added; no build/runtime result yet).
- [ ] Memory-pressure events trigger safe release and do not destabilize the host.
- [ ] Resigned IPA contains correctly nested extension bundle identifiers and matching executable names.
- [ ] Device tests pass on the target iPhone before feature claims or merge.

## Current status

This document records the integration plan only. It does not claim that helper launch, XPC, shared memory, or RAM Donor runtime is implemented or working yet.


## Source audit findings (2026-12-03)

Reviewed the existing `codex/zn-ram-donor-port-v1` and `codex/zn-ram-donor-sideStore-binding-fix` implementations.

- The port branch contains a dedicated ExtensionKit helper source at `MemoryHelperExtension/MemoryHelper.swift`, a host XPC client at `LiveContainer/ZNMemoryDonorClient.swift`, and a custom extension-point definition at `LiveContainer/ZNMemoryHelperExtensionPoint.swift`.
- The helper/client proof uses a 128 MiB shared mapping, sends an identify request, maps the XPC shared-memory object in the host, verifies a host-written nonce, and explicitly releases both mappings.
- This is a transport and shared-mapping proof, not a production RAM donor. It does not demonstrate that a guest process can consume the region as usable heap or that moving allocations reduces total device memory pressure.
- The port branch workflow rewrites the ExtensionKit host binding to a `com.kdt.livecontainer.znlibrary.<TEAM_ID>` identity. That does not match the user's observed SideStore-installed identity pattern `com.kdt.livecontainer.<TEAM_ID>`.
- The SideStore binding-fix branch instead supports passing the exact final installed host bundle identifier to the workflow and uses it for both the helper binding and host archive build. This is the safer starting point for this user's SideStore signing flow, subject to validating the current project settings and archive metadata.
- The helper implementation requires iOS 26.0 or later. Older systems need a disabled-feature fallback.
- The helper currently uses a temporary file-backed `MAP_SHARED` mapping and XPC shared memory. This needs lifecycle, file-descriptor, interruption, and total-footprint review before it can be promoted beyond diagnostics.

## Integration decision

Use the SideStore binding-fix branch's exact-host-ID workflow approach. Port the helper target and diagnostic client only after reconciling the project-file changes with the current `beta/v1.0.0` base. Keep the 128 MiB allocation as a diagnostic cap, not as a user-facing RAM donation amount.


## Implementation checkpoint (2026-12-03)

Added to `codex/zn-ram-donor-hyperprocess-integration`:

- A dedicated `MemoryHelperExtension` ExtensionKit target in `LiveContainer.xcodeproj/project.pbxproj`, embedded as an ExtensionKit extension and linked as a dependency of the host target.
- Helper source, Info.plist, empty entitlements, and a narrow XPC shared-memory bridging header.
- Host-side `ZNMemoryDonorClient` diagnostic source and the `ZNMemoryHelper` extension-point definition.
- Build workflow support for an exact `installed_host_bundle_id` input. The workflow validates the expected SideStore-style bundle ID, rewrites the helper's host binding for that build, passes the same ID into the host archive build, and checks the archived host/helper identity and ExtensionKit registration.
- The integration branch is included in the workflow's push filter and job condition.

Important: these are source/project/workflow changes only. No Xcode build, archive inspection from a real runner, IPA installation, helper launch, or device XPC test has passed yet. The host diagnostic client is not yet exposed through a production UI action. The current shared-memory proof is still capped at 128 MiB and must not be presented as extra physical RAM or a production donor.

For a SideStore-specific manual workflow dispatch, supply the exact final installed host bundle ID for the installed ZN's Library app. Do not reuse a different installation's Team ID or hardcode it in source.

## Guest-process bridge audit (2026-12-06)

A follow-up source audit inspected the current integration branch's LiveContainer/LCBootstrap.m, LiveProcess/main.m, LiveProcess/Info.plist, LiveProcess/LiveProcess.entitlements, LiveContainer.xcodeproj/project.pbxproj, and the NxNative donor bridge.

### Confirmed execution path

- The LiveProcess target is a distinct embedded app-extension target (com.apple.product-type.app-extension) in the Strata Xcode project.
- LiveProcessMain receives host-provided appInfo through its NSExtensionContext. When appInfo[LCGuestExtension] exists, it calls LCRunGuestExtension(...).
- LCPrepareGuestExtension runs inside that LiveProcess process, marks isLiveProcess = true, prepares the guest environment, and dlopen's the selected guest extension executable with RTLD_GLOBAL.
- Therefore, when NxNative is launched through this guest-extension route, its loaded code executes in the LiveProcess process. This is a concrete guest-side integration point; it is not the standalone LiveContainer app process.
- LiveProcess.entitlements already carries the existing SideStore/AltStore App Group placeholders and increased-memory entitlement. This does not itself grant permission to communicate with the Memory Helper or add physical memory.
- The current NxNative adapter expects NSXPCListenerEndpoint in bootstrap[endpoint], plus guest and group. It discovers a class named ZNLiveProcessDonorBootstrap and calls copyBootstrap.
- No implementation of ZNLiveProcessDonorBootstrap was found in the inspected Strata or NxNative source. The existing ZNMemoryDonorClient is compiled into the LiveContainer host target, not the LiveProcess target, and it uses ExtensionKit XPCSession/xpc_shmem, not the NxNative adapter's NSXPC endpoint contract.

### Integration implication

The earlier statement that NxNative is a separate Guest App process needs precision: under Strata's guest-extension launch path, NxNative code is loaded into the dedicated LiveProcess extension process. It is still separate from the main LiveContainer host app process, but there is a real, identifiable guest-side integration point in the LiveProcess target.

The next implementation must bridge from that LiveProcess process to the host-owned donor coordinator without inventing an endpoint. Two transport choices need a compatibility proof before selecting one:

1. Put a guest-side ExtensionKit client/provider in the LiveProcess target and prove that the helper's host binding and extension-point discovery work from that process under the final SideStore-signed identity; or
2. Add a narrow, versioned host-mediated IPC path that the LiveProcess process can reach through an explicitly supported endpoint supplied by the host at guest launch.

The current donor adapter's NSXPCListenerEndpoint contract cannot be wired directly to the existing XPCSession client by simply returning a dictionary. They are different transport APIs and need an explicit adapter or a deliberate protocol migration.

### Next acceptance gate

Before adding any allocator changes, prove on a signed build that the LiveProcess guest can:
- identify the exact installed Host and Guest bundle identities;
- establish a versioned control-channel handshake with the host/helper;
- obtain and map one bounded test region in both processes;
- verify bidirectional writes using a nonce and sequence number;
- acknowledge unmap and release cleanly on normal shutdown and interruption.

Until those checks pass, NxNative must retain its native allocator fallback and the Donor pool must remain unpublished to production allocations.

## Existing LiveProcess host-control channel discovery (2026-12-06, follow-up)

Inspected LiveContainer/Tweaks/NSExtension+GuestHooks.m and confirmed an existing, supported-by-this-project NSXPC auxiliary control channel between the LiveContainer host and each LiveProcess guest-extension request:

- The host creates an anonymous NSXPC listener and embeds its NSXPCListenerEndpoint in the LiveProcess request as LCGuestExtension.auxiliaryEndpoint.
- LiveProcess receives the request through NSExtensionContext.inputItems in LiveProcess/main.m.
- LCPrepareGuestExtension passes the request into the guest-extension bootstrap.
- LCConnectGuestContext in NSExtension+GuestHooks.m consumes auxiliaryEndpoint. In handshake mode it creates a vendor NSXPC listener in LiveProcess and calls the host's lcConnectWithEndpoint:completion: method with that listener endpoint.
- LCGuestExtensionContextState retains the listener and both NSXPC connections for the request lifetime and invalidates them during teardown.
- The host-side LCGuestExtension proxy also retains per-request context state and connections, so the channel is scoped to a specific guest extension request.

This is a concrete Host <-> LiveProcess transport already present in the project. It is distinct from the MemoryHelper ExtensionKit XPCSession and does not by itself provide a donor region.

### Revised integration direction

Prefer reusing this existing per-guest auxiliary NSXPC control channel as the LiveProcess-to-host control plane. Do not create a second unrelated discovery path from LiveProcess to the Host-bound MemoryHelper. The host can own the MemoryHelper ExtensionKit XPCSession and expose a narrow, versioned donor broker protocol over the already-established auxiliary NSXPC channel.

Before implementing the broker, verify how the current host creates the auxiliary endpoint and whether the selected NxNative guest extension declares the expected NSExtensionContextHostClass / vendor protocol metadata. Preserve existing guest-extension vendor interfaces and add only a separately versioned donor interface or a narrowly scoped method set.

The NxNative adapter currently expects a donor endpoint that implements DMZNRAMDonorGuestBridgeV1. A host broker could expose that same protocol over an NSXPC listener endpoint to NxNative, while internally forwarding validated operations to the ExtensionKit MemoryHelper client. The host must own session state and region lifecycle; no endpoint or bootstrap dictionary may be fabricated.

### Revised next acceptance gate

1. Trace the exact host-side creation of auxiliaryEndpoint and the selected guest extension's context-class metadata.
2. Define and compile a versioned host broker protocol with identity checks and bounded request sizes.
3. Prove a ping/pong over the existing host <-> LiveProcess auxiliary channel without allocating memory.
4. Only then connect the broker to the existing 128 MiB diagnostic helper and test mapping/nonce/release.
5. Keep production allocation publication disabled until both process mappings and teardown are verified on a signed device build.

## Correction: auxiliary endpoint is not the main guest-to-host donor channel (2026-12-06)

Further trace of `NSExtension+GuestHooks.m` shows that its `auxiliaryEndpoint` is created for a guest app's own embedded app-extension request. `LCGuestExtension.prepareRequest` packages it into the `LCGuestExtension` envelope, and `LiveProcess.main` consumes that envelope when servicing the app-extension request. It is request-scoped and must not be treated as a persistent control channel for the primary NxNative game process.

Therefore the previously suggested direct reuse of that endpoint as the primary NxNative donor broker is not accepted. No donor protocol should be layered onto it without a separate proof that the primary LiveProcess launch receives and retains the required endpoint.

### Confirmed current process and helper facts

- The primary guest launch runs through `LiveProcessMain` and `LCBootstrap`; `LCPrepareGuestExtension` is used for the separate guest-app-extension route.
- The `MemoryHelperExtension` is an ExtensionKit target embedded in the LiveContainer app. Its binding identifier is currently hard-coded to host `com.kdt.livecontainer`, extension point `ZNMemoryHelper`.
- `ZNMemoryDonorClient` currently lives in the LiveContainer host target and discovers/starts the helper through `AppExtensionPoint.Monitor`, `AppExtensionProcess`, and `XPCSession`.
- The helper currently creates a temporary diagnostic shared-memory object with `xpc_shmem`; it does not create the production App Group region file expected by the NxNative bridge.
- `LiveProcess.entitlements` contains the `APP_GROUP_SIDESTORE` and `APP_GROUP_ALTSTORE` placeholders, but this does not prove that the exact active group used by the installed host is present in the final signed LiveProcess extension.
- NxNative's `DMZNRAMDonorGuestBridgeV1` expects an `NSXPCListenerEndpoint` plus a `guest` identity and `group` identifier. The `ZNLiveProcessDonorBootstrap.copyBootstrap` provider is still absent.

### Integration gate before implementation

Do not assume the host's ExtensionKit XPCSession can be shared with LiveProcess, and do not treat a shared file path as a substitute for an authenticated control plane. Next inspect the actual primary LiveProcess launch mechanism and final signing-derived App Group entitlements. Then choose and test one supported transport end-to-end: (a) a host-created NSXPC endpoint explicitly transferred in the primary LiveProcess launch request, or (b) an App Group-backed, authenticated manifest/acknowledgement protocol with strict file ownership, nonce, size, timeout, and cleanup rules. The second option requires verifying that both signed processes have the same active App Group entitlement and that the guest can safely map the host-created region.

Until that gate passes, keep `ZNLiveProcessDonorBootstrap` absent, keep the NxNative donor adapter on native allocator fallback, and do not advertise RAM donation as functional.


## Primary LiveProcess launch and signing audit (2026-12-06, follow-up)

Inspected the current branch's `LiveProcess/main.m`, `LiveProcess/LiveProcess.entitlements`, `MemoryHelperExtension/Info.plist`, `MemoryHelperExtension/MemoryHelper.swift`, `MemoryHelperExtension/MemoryHelperExtension.entitlements`, `LiveContainer/ZNMemoryDonorClient.swift`, `LaunchAppExtension/LaunchAppExtension.swift`, `LiveContainer/LCSharedUtils.m`, `xcconfigs/Global.xcconfig`, `xcconfigs/LiveProcess.xcconfig`, and the relevant Xcode project target settings.

### What is confirmed

- `LiveProcessHandler.beginRequestWithExtensionContext:` stores the first input item's `userInfo` as `retrievedAppInfo`; `LiveProcessMain` then reads that dictionary as `appInfo`.
- `LiveProcess/main.m` already reads `appInfo[@"endpoint"]` and creates an `NSXPCConnection` from it for the `builtinSideStore` case. This proves that an `NSXPCListenerEndpoint` can be carried in the LiveProcess request dictionary for that existing SideStore use case.
- This does **not** prove that the primary NxNative guest-launch path currently creates or passes a donor endpoint. The observed endpoint consumer is guarded by `selected == builtinSideStore`; no donor endpoint producer or `ZNLiveProcessDonorBootstrap` provider was found in the inspected files.
- `LaunchAppExtension.swift` sends launch options to the ShareExtension through `NSExtensionItem.userInfo`, while the ordinary launch path stores selection metadata in App Group defaults and opens the selected LiveContainer URL scheme. This file does not itself create a donor endpoint.
- `LiveProcess.xcconfig` derives its bundle identifier from `$(LIVECONTAINER_BUNDLE_IDENTIFIER).LiveProcess`. The shared global config defines SideStore and AltStore App Group identifiers with the development-team suffix.
- `LiveProcess.entitlements` declares both `$(APP_GROUP_SIDESTORE)` and `$(APP_GROUP_ALTSTORE)`. The exact active group still depends on the final signed build and must be inspected in the produced IPA.
- The MemoryHelper ExtensionKit target uses `MemoryHelperExtension/MemoryHelperExtension.entitlements`, which is currently an empty dictionary. Its Info.plist declares extension point `ZNMemoryHelper`, and the source binds to host `com.kdt.livecontainer`. The host-side diagnostic client remains in the LiveContainer target and uses ExtensionKit `XPCSession`.
- The Xcode project sets the helper target's `CODE_SIGN_ENTITLEMENTS` to that empty entitlements file. Therefore the current helper target has no declared App Group entitlement in source configuration.

### Integration consequence

The existing `appInfo[@"endpoint"]` code path is a promising *mechanism precedent*, not proof that the primary guest launch already transports an endpoint. The next audit must trace the exact host code that constructs the primary LiveProcess extension request and determine whether it can safely include a host-created `NSXPCListenerEndpoint` without changing unrelated launch behavior.

Separately, the helper's App Group entitlement and final signed identity must be resolved before any App Group-backed region design can be considered. Do not add a guessed group identifier or claim the helper and LiveProcess share a group based only on LiveProcess's entitlement placeholders.

No runtime source was changed in this follow-up. No build, archive, IPA signature inspection, helper launch, XPC handshake, mapping, or device test was performed. Keep the NxNative donor provider absent and native allocator fallback active until the primary launch transport and signed entitlements are proven.


## Primary guest launch endpoint insertion point (2026-12-06, verified)

The primary guest-launch path has now been traced to `MultitaskSupport/AppSceneViewController.m`, not the guest-app-extension hook:

1. `LCUtils.launchMultitaskGuestApp(...)` creates an `AppSceneViewController` for the selected guest.
2. `AppSceneViewController.initWithBundleId:dataUUID:delegate:jitToken:` obtains the real `LiveProcess` `NSExtension` object using `LCUtils.liveProcessBundleIdentifier`.
3. It builds the primary launch `NSExtensionItem` and a mutable `userInfo` dictionary containing `hostUrlScheme`, `selected`, `selectedContainer`, bookmarks, `lcHomePath`, and the diagnostics App Group.
4. It assigns `item.userInfo = userInfo` and starts the primary LiveProcess request using `[_extension beginExtensionRequestWithInputItems:@[item] completion:...]`.
5. `LiveProcess/main.m` receives that exact first input item's `userInfo` as `appInfo`.

This is the actual primary-launch endpoint insertion point. A host-created `NSXPCListenerEndpoint` could technically be added to this request dictionary, and the LiveProcess process can receive it as part of `appInfo`. The earlier SideStore-only `appInfo[@"endpoint"]` consumer is a separate feature and should not be reused or overloaded.

### Implementation shape (not yet implemented)

- Host side: create a dedicated anonymous `NSXPCListener` for the lifetime of the `AppSceneViewController` request; export a narrow versioned donor-broker protocol; add its endpoint under a new key such as `znDonorEndpointV1` to the primary launch `userInfo`; retain listener/delegate/session state until request completion, cancellation, interruption, or teardown.
- Guest side: add a LiveProcess-compiled bootstrap provider that reads the endpoint from the primary `appInfo`, validates the expected protocol version and guest identity, and exposes the exact `ZNLiveProcessDonorBootstrap.copyBootstrap` contract expected by NxNative. It must not synthesize an endpoint or silently reuse the SideStore `endpoint` key.
- Broker: host owns authorization, quotas, region lifecycle, and the existing helper's XPCSession. It should validate guest bundle ID, app-group ID, session token, byte limits, alignment, purpose allowlist, and state transitions before forwarding any helper operation.
- First test: implement only versioned ping/pong over this newly explicit endpoint, with no allocation and no App Group file creation. Then test interruption/cancellation and request teardown. Only after that should it bridge to the 128 MiB diagnostic helper and prove mapping/nonce/release.
- Keep production pool publication disabled. The current helper is still bound to `com.kdt.livecontainer` and has no App Group entitlement; both require a deliberate signing-aware change before it can back a guest region.

### Scope correction

The primary guest launch does not currently pass any donor endpoint. The code path above is a confirmed insertion point, not a working donor transport. No source code or runtime behavior was changed in this audit. No Xcode build, signed archive, XPC handshake, shared mapping, or device test was performed.


## Primary launch lifecycle and target-membership audit (2026-12-06)

A further source/project audit inspected the complete relevant lifecycle methods in `MultitaskSupport/AppSceneViewController.m` and the synchronized Xcode target membership.

### Confirmed lifecycle hooks

- The primary LiveProcess request installs both `setRequestCancellationBlock` and `setRequestInterruptionBlock`; each invokes `appTerminationCleanUp`.
- `appTerminationCleanUp` is idempotent through `_isAppTerminationCleanUpCalled`, invalidates the scene/presenter, and unregisters the multitask container. It currently does not own or invalidate a donor listener because no donor listener exists yet.
- `terminate` sends SIGTERM to the LiveProcess request and schedules SIGKILL after three seconds. It does not itself invalidate a future donor listener; a broker implementation must explicitly make teardown idempotent and cover this path.
- There is no custom `dealloc` implementation in the inspected `AppSceneViewController.m`. Do not rely on deallocation as the only listener cleanup mechanism.
- The extension request completion callback can fail to return an identifier; this path reports a launch failure. A future broker must also close its listener if request creation fails.

### Confirmed Xcode target membership

- `MultitaskSupport/AppSceneViewController.m` belongs to the LiveContainer host target's synchronized source group, not the LiveProcess target.
- `LiveProcess` is its own `com.apple.product-type.app-extension` target with a synchronized source group rooted at `LiveProcess/`. Its sources build phase is synchronized; `Info.plist` is excluded from automatic source membership.
- `LiveContainer/ZNMemoryDonorClient.swift` is explicitly added to the LiveContainer host target's Sources phase. It is not a LiveProcess source.
- Consequently, a guest bootstrap source must be added beneath `LiveProcess/` (or explicitly added to that target); adding it beneath `LiveContainer/` would compile it into the wrong process unless the project membership is deliberately changed.

### Important unresolved transport validation

The primary launch insertion point is confirmed, but this audit does not prove that an `NSXPCListenerEndpoint` survives serialization through `NSExtensionItem.userInfo` on the target iOS versions and SideStore signing configuration. The existing `builtinSideStore` endpoint consumer is only a precedent for the receiving-side API, not a proof of the new primary-request transfer. Before writing runtime code, validate endpoint transfer with a minimal, isolated host-to-LiveProcess ping/pong experiment and confirm the endpoint API availability on the deployment target.

### Updated implementation gate

1. Define a dedicated, versioned broker protocol and identity fields without changing the existing SideStore `endpoint` key.
2. Confirm endpoint transfer/decoding in a minimal signed LiveProcess build; if it fails, stop and evaluate a supported alternative rather than fabricating a bootstrap.
3. Retain the host listener strongly for the request lifetime and invalidate it on request-creation failure, cancellation, interruption, explicit termination, and idempotent cleanup.
4. Compile the guest receiver/provider into the `LiveProcess` target and test ping/pong only.
5. Keep helper allocation, shared-region mapping, and NxNative allocator publication disabled until the control channel and teardown tests pass.

No runtime source or project configuration was changed in this checkpoint. This is a documentation-only audit update; no build, signed IPA, XPC transfer, or device test was run.


## Apple API serialization reference check (2026-12-06)

Checked Apple's current Foundation documentation for the proposed endpoint handoff:

- Apple documents `NSXPCListenerEndpoint` as `NSSecureCoding` and says endpoints can be retrieved from a listener and sent over an existing `NSXPCConnection`: https://developer.apple.com/documentation/foundation/nsxpclistenerendpoint
- Apple documents `NSExtensionItem` as `NSSecureCoding`, with `userInfo` typed as a dictionary of `AnyHashable` to `Any`: https://developer.apple.com/documentation/foundation/nsextensionitem and https://developer.apple.com/documentation/foundation/nsextensionitem/userinfo
- Apple documents `NSXPCConnection(listenerEndpoint:)` as the initializer for connecting to the listener named by an endpoint: https://developer.apple.com/documentation/foundation/nsxpcconnection/init(listenerendpoint:)

This makes an endpoint in the primary `NSExtensionItem.userInfo` a plausible implementation candidate at the API type/serialization level. However, Apple's cited pages do not explicitly guarantee that an endpoint nested in `NSExtensionItem.userInfo` is transported intact by the specific LiveProcess extension-request mechanism on all supported iOS versions. The signed host-to-LiveProcess ping/pong remains mandatory; no source-level assumption should replace that test.

This reference check does not change the acceptance gate and does not establish a working donor channel.


## Main App process and primary-launch control-plane checkpoint (2026-12-19)

A source re-audit of the current PR head `e28a319aa60b753aa81cb1bafcedb6aff2c195f6` found that the no-allocation Host <-> LiveProcess diagnostic ping is already implemented in source; it must not be described as an unimplemented future task:

- `MultitaskSupport/AppSceneViewController.m` creates an anonymous host-side `NSXPCListener`, binds `ZNDonorControlPingV1`, generates a per-launch nonce, and places the endpoint and nonce in the primary LiveProcess request's `NSExtensionItem.userInfo`.
- `LiveProcess/ZNDonorControlPing.h` defines the versioned diagnostic protocol.
- `LiveProcess/main.m` reads the endpoint and nonce from the primary request, connects using `NSXPCConnection(listenerEndpoint:)`, sends the selected guest bundle ID and nonce, validates the reply, and invalidates the connection.
- Host listener cleanup is called from `terminate` and `appTerminationCleanUp`; request-creation failure also reaches cleanup.
- The Strata workflow run `47655827425` completed successfully, including the Xcode archive/build job. This is compile/archive evidence only. It does not prove that the signed endpoint survives the actual iOS extension-request transport or that a device handshake passed.

### Strict scope of this checkpoint

This diagnostic channel is **Main App host -> LiveProcess guest**, not a Main-App-process emulator runtime. It proves neither SideStore Provider ownership nor a donor allocation path. The helper client `LiveContainer/ZNMemoryDonorClient.swift` remains a Main App target source using ExtensionKit `XPCSession`; the primary LiveProcess ping is a separate NSXPC diagnostic. No adapter currently forwards the helper's shared-memory region through the primary launch channel, and no NxNative allocator is connected to it.

The NxNative PR #3 currently exposes the C host API `dm_ios_runtime_set_paths`, `dm_ios_runtime_prepare`, `dm_ios_runtime_create_view_controller`, and `dm_ios_runtime_process_id` in its embedded-runtime source, and CI independently builds the `DmRuntime.framework` target. However, the smoke build uses synthetic module inputs and is a compile/link fixture, not a distributable BOTW runtime. Strata's current Xcode project does not link or embed a game-specific `DmRuntime.framework`, and no Main App scene presents its view controller.

### Required next implementation gates

1. Produce a real, game-matched embeddable NxNative runtime product from the already prepared game build inputs; do not substitute the synthetic CI fixture or ask the user to rebuild/rebundle ROMFS/ExeFS.
2. Add that verified runtime product as an embedded framework in the Strata Main App target, with an explicit resource/Documents path contract and signing verification.
3. Add a Main App launch coordinator that calls the runtime API and presents the returned controller in the Main App's own scene. This path must not create an `AppSceneViewController`, start `LiveProcess`, call `runApp`, or route the emulator into an extension.
4. Add an allocator-facing donor API in the runtime and connect actual emulator allocations to a bounded shared pool. Merely mapping or exposing a donor region is not allocator integration.
5. Keep the SideStore Provider/client split and all production allocation publication disabled until signed-device tests prove process identity, handshake, mapping, bidirectional verification, cleanup, and real allocator use.

No runtime, project, or workflow source was changed by this checkpoint. No signed-device handshake, Main App runtime presentation, shared mapping between emulator and donor, or production allocator test has passed. The PR remains draft and must not be merged as a completed Main App-process implementation.
