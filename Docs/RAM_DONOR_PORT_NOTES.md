# ZN RAM Donor Port — Engineering Notes

Target branch: `beta/v1.0.0`  
Work branch: `codex/zn-ram-donor-port-v1`  
Reference branch: `codex/xpc-shmem-mapshared-fix`

## Scope

This work is an experimental, opt-in XPC shared-memory proof of concept. It is not a physical-RAM expansion, jetsam bypass, or promise that guest processes can use memory outside their own supported address space. Do not connect it to game allocations until the cross-process mapping and lifecycle are proven on-device.

## Confirmed reference implementation

The reference branch's `MemoryHelperExtension/MemoryHelper.swift` uses:

1. `shm_open(O_CREAT | O_EXCL | O_RDWR)`
2. `ftruncate(fd, 128 MiB)`
3. `mmap(PROT_READ | PROT_WRITE, MAP_SHARED)`
4. writes marker `0x5A4E4D454D4C4142`
5. exports the mapping with `xpc_shmem_create` via a C inline wrapper
6. retains the helper mapping until explicit release, then `munmap`

The wrapper is defined in `MemoryHelperExtension/MemoryHelperExtension-Bridging-Header.h`. The extension is declared for iOS 26+, and its bundle identifier is derived from `$(LIVECONTAINER_BUNDLE_IDENTIFIER).MemoryHelperExtension`.

## Porting blockers to resolve before enabling the feature

- The current `beta/v1.0.0` project does not contain the Memory Helper Extension target, its ExtensionKit embed phase, its extension-point definition, or the experimental host UI.
- The reference helper's `Info.plist`, empty entitlements, bridging header, and target build settings must be added together; copying only the Swift file will not compile.
- The host must bind the exact extension point name `ZNMemoryHelper` and use the actual installed host bundle identifier. Debug and Release identifiers must not be guessed or hard-coded to a placeholder.
- Host-side XPC code must validate the reply dictionary, the returned shared-memory object type, the mapped size, and the marker before reporting success.
- Transport errors (connection interruption/invalidation and XPCRichError) must be logged separately from helper reply fields (`errorDomain`, `errorCode`, `helperStage`). A helper-side code 1 means an allocation is already active; it is not proof that an outer XPC transport error code 1 has the same cause.
- Release must be idempotent and must not unmap while the host or guest still has a live mapping. The shared-memory object's ownership/lifetime must be verified against the SDK contract.
- The existing local allocator in `StrataRAMDonor.m` explicitly says it is a local diagnostic; it is not a donor implementation and must not be presented as one.

## Required test gates

1. Xcode project lists and builds the helper extension for the intended iOS 26+ target.
2. Archive contains the helper `.appex`, valid extension-point metadata, and correctly signed nested extension.
3. Host discovers and launches the extension using the installed bundle ID.
4. Identify request returns a helper PID different from the host PID.
5. Allocate returns a valid shared-memory object and exact 128 MiB mapping.
6. Host maps the region and verifies the marker; host writes a second marker and helper observes it (bidirectional coherence).
7. Repeated allocate/release, disconnect, helper termination, and app relaunch do not leak mappings or leave stale allocation state.
8. Only after all above pass may a separate guest-process mapping experiment be designed. Game allocator integration is a later, separately gated task.

## Safety defaults

- Start with one 128 MiB region only.
- Keep an explicit headroom guard and a manual release control.
- Never auto-allocate at app launch.
- Never use purgeable memory as durable guest backing.
- Do not use private API or entitlement assumptions as a substitute for a supported mapping test.
- Do not merge this branch into `main` or stable. Submit changes to `beta/v1.0.0` only after all test gates pass.

## Current status

A clean work branch was created from the current `beta/v1.0.0` head. This document records the audited port requirements; it does not claim that the extension has been integrated, built, or tested on a device.

## Follow-up audit: reference branch is not an end-to-end donor yet

The reference branch has an ExtensionKit helper target and helper-side XPCPeerHandler, but its LiveContainerSwiftUI/Views/Settings/StrataRAMDonorView.swift runs a separate local malloc diagnostic. The view does not start an ExtensionKit process, send identify/allocate/release requests, receive an XPC shared-memory object, or map that object. Therefore, the reference branch demonstrates helper-side allocation/export code, not a working host-to-helper donor flow. Porting the target alone would reproduce only half of the system.

The reference branch also defines the ZNMemoryHelper point in both LiveContainer/ZNMemoryHelperExtensionPoint.swift and LiveContainerSwiftUI/ZNMemoryHelperExtensionPoint.swift. The latter is documented as a runtime mirror. Before porting, choose one canonical host-side definition and verify whether a second definition is actually required by the framework target; do not blindly copy both declarations into the current project.

### Bundle identifier binding risk

The helper binds using compile-time literals:

- Debug: com.kdt.livecontainer.AAAAA11111
- Release: com.kdt.livecontainer

The current xcconfigs/Global.xcconfig uses DEVELOPMENT_TEAM = AAAAA11111 for Debug and an empty suffix for Release, and derives LIVECONTAINER_BUNDLE_IDENTIFIER from that value. The user's previously observed installed host ID com.kdt.livecontainer.83K37AS24C does not match either literal. The reference helper README itself warns that AppExtensionPoint.Identifier(host:name:) uses a compile-time StaticString and that a post-build or post-install bundle-ID rewrite cannot update the compiled binding.

This mismatch must be solved before discovery is considered reliable. The build must compile the helper against the exact final host identifier, or use a supported stable host identifier strategy. Do not change the stable app bundle ID or assume SideStore will preserve the placeholder. Add a build-time verification that compares the host app's final CFBundleIdentifier with the host identifier compiled into the helper.

### Current beta project structure

The current project already has an Embed Foundation Extensions phase for its existing extensions and uses filesystem-synchronized groups. The reference helper adds a distinct Embed ExtensionKit Extensions phase, a separate ExtensionKit target, product reference, target dependency, host extension-point source, and Debug/Release build configurations. These must be transplanted with unique PBX IDs into the current project; replacing the current project file with the older reference file would discard unrelated beta project changes.

### Next implementation order

1. Resolve the final host bundle identifier at build time and add a build assertion for host/helper agreement.
2. Port the helper target and its metadata into the current project without overwriting current targets.
3. Implement a real host ExtensionFoundation client that launches the helper and exchanges the three operations. Keep it separate from the local malloc diagnostic.
4. Map the returned XPC shared-memory object in the host and test marker coherence in both directions.
5. Add lifecycle, interruption, release, and signing/archive checks before any guest mapping work.

## Verified Apple API path for the missing host side

Apple's ExtensionFoundation documentation describes this supported sequence:

1. Define the host extension point in the host app and enable EX_ENABLE_EXTENSION_POINT_GENERATION so Xcode emits the host .appext registration metadata.
2. Create AppExtensionPoint.Monitor for the host extension point and read its available identities.
3. Create AppExtensionProcess.Configuration with the selected AppExtensionIdentity and an interruption handler.
4. Create AppExtensionProcess, then call makeXPCSession() because the helper accepts XPCListener sessions rather than NSXPCConnection.
5. Exchange XPCDictionary messages for identify, allocate, and release. Keep a strong reference to AppExtensionProcess while the session is active; invalidate it only after the host has unmapped its view and completed release.

Apple documents xpc_shmem_map(xshmem, &region) as mapping an XPC shared-memory object into the caller's address space. It returns the mapped byte count; zero means mapping failed. The host must munmap its own view. Validate the exact 128 MiB length and the helper's marker before reporting success, then write a second marker and ask the helper to verify it to prove bidirectional coherence.

## Host implementation still missing

The current beta and the audited reference branch do not contain a host-side AppExtensionPoint.Monitor / AppExtensionProcess / XPCSession client that performs the above flow. The reference SwiftUI RAM Donor screen only performs local malloc diagnostics. No helper target or host client should be described as a completed donor until a real archive and on-device bidirectional mapping test pass.

## Bundle ID generation decision

The helper's binding initializer requires StaticString values. The build workflow archives Release and then creates both ordinary and SideStore IPA artifacts. A safe implementation must inspect the final bundle identifier in each packaged artifact and ensure the helper's compiled host binding matches it. If the SideStore packaging step rewrites the host identifier, generate the helper binding at build time from the exact intended identifier or otherwise use a supported, stable identifier arrangement; do not rely on a runtime String or a prefix match.


## Packaging audit: ordinary IPA vs SideStore IPA

The current `.github/build_github.sh` archives the Release app, moves the archived `LiveContainer.app` into `Payload`, and creates the ordinary IPA before adding SideStore support files. It does not rewrite the host app's `CFBundleIdentifier` in either package. The later `ZN_INSTALLED_HOST_ID` override applies only to the embedded LiveWidget extension identifier; it is not applied to the host app or a Memory Helper extension. Therefore, for the current Release archive, the configured host identifier remains `$(LIVECONTAINER_BUNDLE_IDENTIFIER)`, which resolves to `com.kdt.livecontainer` because the Release team suffix is empty. Debug resolves to `com.kdt.livecontainer.AAAAA11111`.

This narrows the binding plan: generate the helper's compile-time `StaticString` host identifier from the same Xcode build setting used by the host target, rather than using the previously observed Debug/install-time suffix as a Release literal. Add archive/IPA checks for both artifacts to assert the host `CFBundleIdentifier` and the helper's generated binding agree. Do not set `ZN_INSTALLED_HOST_ID` as a workaround for the helper; it currently controls only LiveWidget packaging.

The current working branch still has no `.github/build_github.sh` changes, no helper target, and no host client. This audit is based on the checked-in packaging script and xcconfigs; final archive inspection remains a required build gate.


## Current project target audit and host-side API contract

The current project has a critical target-layout detail: `LiveContainerSwiftUI` is a filesystem-synchronized **framework** target, while the actual `LiveContainer` app target is manually organized and has its own Sources phase. Therefore, placing the `@Definition` extension-point declaration only under `LiveContainerSwiftUI` would not prove that the host app generates its `.appext` metadata. The declaration must be compiled into the host app target (and the app target must enable `EX_ENABLE_EXTENSION_POINT_GENERATION=YES`). A Swift file under `LiveContainer/` will need explicit PBXFileReference/PBXBuildFile entries in the app Sources phase; the existing SwiftUI framework root is not a substitute.

The app target already has an `Embed Foundation Extensions` copy phase (destination subfolder 13) and dependencies for three extensions. The helper can be added to this existing phase with its own product reference, target dependency, synchronized source root group, and build configurations; no wholesale project-file replacement is needed.

Apple's current host-side sequence is now cross-checked against the API documentation: create `AppExtensionPoint.Monitor(appExtensionPoint: .znMemoryHelper)`, obtain an available `AppExtensionIdentity`, create and strongly retain `AppExtensionProcess(configuration:)`, then call `makeXPCSession()`. Configure/activate the session if needed before sending; `sendSync(message:)` is available for XPCDictionary messages. The host receives the shared object as an XPC object value from the reply dictionary and maps it with `xpc_shmem_map`; the returned mapping must be unmapped by the host. Keep the helper process alive while the mapping is used and release only after host unmapping. References: Apple docs for Monitor, AppExtensionProcess, XPCSession.sendSync, XPCDictionary object subscripts, and xpc_shmem_map.

Implementation gate: do not treat a successful `identify` as donor success. The first end-to-end test must check (1) helper PID differs from host PID, (2) exact mapped length is 128 MiB, (3) helper's initial marker is readable, (4) host writes a nonce into shared memory, and (5) helper confirms that nonce through a separate request before either side unmaps. Add timeouts/structured error reporting around asynchronous discovery and process interruption; avoid blocking the main thread with synchronous XPC calls.


## Current port status — working branch

The working branch now contains an ExtensionKit helper target scaffold:

- `MemoryHelperExtension` is a distinct iOS 26+ ExtensionKit target and is embedded using an `Embed ExtensionKit Extensions` build phase.
- The host app target compiles `ZNMemoryHelperExtensionPoint.swift` and enables extension-point generation.
- The helper uses a 128 MiB `shm_open` + `ftruncate` + `mmap(MAP_SHARED)` region and exports it with `xpc_shmem_create`.
- The helper exposes `identify`, `allocate`, `verify`, and `release` operations. The `verify` operation checks a 64-bit nonce at byte offset 8, allowing the host to prove that its write is visible in the helper mapping.
- The helper is bound to the known Release host identifier `com.kdt.livecontainer`. Debug host binding remains intentionally unsupported until it can be generated from the actual signing-derived bundle identifier.

The host-side proof client is now present in `LiveContainer/ZNMemoryDonorClient.swift` and is compiled as part of the host app target. It discovers the helper with `AppExtensionPoint.Monitor`, retains the `AppExtensionProcess` and `XPCSession`, sends requests off the main actor, maps the returned object with `xpc_shmem_map`, checks the helper marker, writes a nonce at offset 8, asks the helper to verify it, unmaps the host view, then requests helper release. The proof client is deliberately not wired to normal guest allocations or a production UI entry point yet. The first Xcode 27.2 branch build is queued; compile/archive results and on-device execution are still pending. Therefore no RAM is being donated to guest processes and no end-to-end/device success is claimed.

The build workflow's job gate now allows manual dispatch from `codex/zn-ram-donor-port-v1` as well as its existing beta branch. Push triggers remain restricted to beta. The stable branch and beta branch have not been changed.


## Proof client constraints

- `ZNMemoryDonorClient.runSharedMemoryProof()` is an opt-in diagnostic entry point and requires iOS 26+.
- It expects the Release host bundle identifier `com.kdt.livecontainer` because the helper bind currently uses that compile-time identifier. Debug signing variants must not be used for this test.
- The client keeps the helper process/session alive through host unmap and helper release, then invalidates the process.
- `XPCSession.sendSync(message:)` is dispatched to a utility queue because Apple documents that it can block indefinitely. It is never called on the main actor.
- This test proves only cross-process visibility for one 128 MiB mapping. It does not demonstrate that a guest emulator can safely adopt that mapping as allocator backing or that iOS will preserve it under memory pressure.
