# Zn Self-Hosted RAM Donor: Library Broker Audit

Audit date: 2026-12-26
Branch: codex/sidestore-donor-provider-v1
Status: static source audit; implementation and runtime behavior are NOT VERIFIED.

## Confirmed source facts

- `LiveProcess/main.m` calls `ZNStartDonorProviderFromAppInfo(appInfo)` during LiveProcess startup. This is the SideStore-owned Provider startup dependency that must be removed or replaced when Zn's Library becomes the Provider.
- `LiveProcess/ZNDonorProvider.m` starts an anonymous NSXPC listener only when `appInfo[@"selected"] == @"builtinSideStore"` and the Provider opt-in is enabled. It registers that endpoint with the Library through a separate nonce/session rendezvous.
- `SideStoreSupport/XPCServer.m` implements the Library-side one-shot rendezvous listener. It validates the session ID, nonce, deadline, protocol version, and peer PID before retaining the SideStore Provider endpoint. It returns the Library PID to the Provider. This is Provider registration, not the Guest Bridge listener.
- `LiveProcess/main.m` obtains the Guest Bridge endpoint from `appInfo[@"znRAMDonorEndpoint"]` and passes it to `ZNRunRAMDonorRuntimeTest`. `ZNLiveProcessDonorBootstrap.copyBootstrap` exposes that endpoint to code loaded in the LiveProcess, including NxNative.
- `LiveProcess/StrataRAMDonorTest.h` declares `ZNDonorGuestBridgeV1` and a separate `ZNRAMDonorTestHost` diagnostic protocol. `LiveProcess/StrataRAMDonorTest.m` is a Guest-side XPC client: it creates `NSXPCConnection(initWithListenerEndpoint:)`, sets `remoteObjectInterface` to `ZNDonorGuestBridgeV1`, and calls the remote methods.
- **The Library-side Guest Bridge owner and endpoint producer are located:** `MultitaskSupport/AppSceneViewController.m` defines `ZNRAMDonorHost <NSXPCListenerDelegate, ZNDonorGuestBridgeV1>`. During guest scene setup it creates an anonymous `NSXPCListener`, assigns `ZNRAMDonorHost` as delegate, resumes it, and inserts its endpoint into `userInfo[@"znRAMDonorEndpoint"]`. It passes the item to `[_extension beginExtensionRequestWithInputItems:@[item] ...]`.
- The same host listener's `shouldAcceptNewConnection` rejects connections unless `expectedGuestPID > 0` and the incoming connection PID matches. The expected PID is set from the LiveProcess extension request PID, and updated from the guest's acknowledged PID in the JIT path. The host exports `ZNDonorGuestBridgeV1` and the object itself.
- `ZNRAMDonorHost.openDonorSessionForGuestBundleID:...` additionally checks that the requested Guest bundle ID matches the scene's selected bundle ID and checks the protocol version.
- **Current ownership split is now clear:** the Library process owns the Guest Bridge listener and receives Guest RPCs, but it does not yet own Provider region allocation. The Guest Bridge obtains the SideStore Provider endpoint through `ZNGetDonorProviderEndpoint()`, creates a second NSXPC connection using `ZNDonorProviderV1`, and forwards session, region, mapping-confirmation, release, and close calls to that Provider.
- `ZNRAMDonorHost` keeps per-Guest Provider connections and region records. On Guest disconnect it marks its records orphaned and does not unlink Guest-shared mappings merely because the XPC connection ended. On host interruption it preserves/quarantines region state rather than treating interruption as proof of unmap.
- `SideStoreSupport/XPCServer.m` stores the registered Provider endpoint in Library-process state. The rendezvous server validates one-shot challenge data and pins the Provider process PID. The Guest Bridge and Provider rendezvous are separate XPC hops with distinct peers and trust checks.

## Updated migration assessment

The previous blocker (“Guest Bridge listener owner and endpoint producer not located”) is **RESOLVED by static source inspection**.

The safe migration seam is now identifiable:
1. Keep the existing Guest-facing `ZNDonorGuestBridgeV1` listener and endpoint handoff in `AppSceneViewController.m` initially, preserving the current Guest/NxNative ABI.
2. Replace the Guest Bridge's upstream calls to `ZNDonorProviderV1` with Library-owned Provider operations. The Library must own quota decisions, region creation, file/mapping lifecycle, session tokens, and cleanup—not merely proxy requests.
3. Remove the SideStore rendezvous dependency (`ZNGetDonorProviderEndpoint`, `ZNStartDonorRendezvousListener`, SideStore Provider registration) only after the Library-owned Provider path is implemented and covered by tests.
4. Preserve the existing Guest PID and bundle-ID checks. Add explicit per-session authorization, size/alignment bounds, generation/region identity checks, and durable lifecycle handling before accepting region operations.
5. Keep the current file-backed App Group mmap transport as v1 fallback. Treat XPC shared-memory transfer as a separate v2 change; do not combine transport replacement with Provider ownership migration.
6. Do not use the private NSXPC decoder bypass. Keep strict NSXPC interface class allowlists and public coder APIs.
7. Verify both XPC hops and process boundaries on-device before claiming success. Source inspection does not prove endpoint serialization, listener reachability, mapping, heap attachment, allocator use, residency, or Jetsam behavior.

## Remaining implementation risks

- `ZNRAMDonorHost` currently delegates Provider operations and stores region bookkeeping in scene-scoped in-memory dictionaries. Moving Provider ownership into Library requires an explicit durable region/session owner that survives scene interruption and does not lose orphan/quarantine records when the scene host is destroyed.
- Current map confirmation is a Guest-reported byte count forwarded to Provider; it is not independent proof of an actual mapping or heap attachment.
- The current Provider returns a relative App Group file path, so v1 remains file-backed mmap, not `xpc_shmem`.
- Existing Guest bridge protocol and startup bootstrap use protocol version 1. Preserve compatibility or introduce an explicit negotiated version when changing semantics.
- Arbitrary game IPAs still require a compatible engine allocator adapter; the bridge alone does not redirect every allocation.

## Custom identity requirements

Bundle ID must remain a build-time custom value; no personal Team ID, Bundle ID, or App Group is hard-coded. A signed IPA still requires a concrete valid Bundle ID and matching App Group entitlement at build/sign time.

No build, IPA, on-device XPC test, or runtime PASS is claimed by this audit.
