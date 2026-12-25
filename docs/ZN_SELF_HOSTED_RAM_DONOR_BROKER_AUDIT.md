# Zn Self-Hosted RAM Donor: Library Broker Audit

Audit date: 2026-12-26
Branch: codex/sidestore-donor-provider-v1
Status: static source audit; implementation and runtime behavior are NOT VERIFIED.

## Confirmed source facts

- `LiveProcess/main.m` calls `ZNStartDonorProviderFromAppInfo(appInfo)` during LiveProcess startup. This is the SideStore-owned Provider startup dependency that must be removed or replaced when Zn's Library becomes the Provider.
- `LiveProcess/ZNDonorProvider.m` starts an anonymous NSXPC listener only when `appInfo[@"selected"] == @"builtinSideStore"` and the Provider opt-in is enabled. It registers that endpoint with the Library through a separate nonce/session rendezvous.
- `SideStoreSupport/XPCServer.m` implements the Library-side one-shot rendezvous listener. It validates the session ID, nonce, deadline, and expected peer PID before retaining the SideStore Provider endpoint. It returns the Library PID to the Provider. This is only Provider registration; it does not itself implement the Guest Bridge.
- `LiveProcess/main.m` obtains the Guest Bridge endpoint from `appInfo[@"znRAMDonorEndpoint"]` and passes it to `ZNRunRAMDonorRuntimeTest`. `ZNLiveProcessDonorBootstrap.copyBootstrap` exposes that endpoint to code loaded in the LiveProcess, including NxNative.
- `LiveProcess/StrataRAMDonorTest.h` declares `ZNDonorGuestBridgeV1` and a separate `ZNRAMDonorTestHost` diagnostic protocol.
- `LiveProcess/StrataRAMDonorTest.m` is a Guest-side XPC client: it creates `NSXPCConnection(initWithListenerEndpoint:)`, sets `remoteObjectInterface` to `ZNDonorGuestBridgeV1`, and calls the remote methods. This file does not create/export the Guest Bridge listener.
- The audited `LiveProcess/main.m`, `LiveProcess/ZNDonorProvider.m`, `LiveProcess/StrataRAMDonorTest.m`, `SideStoreSupport/XPCServer.m`, and `SideStoreSupport/XPCClient.m` do not show the implementation that exports `ZNDonorGuestBridgeV1` or the producer of `appInfo[@"znRAMDonorEndpoint"]`.

## Blocker

The exact Library-side Guest Bridge listener owner and endpoint producer have not yet been located in the audited source. Do not move Provider ownership, change the endpoint lifecycle, or wire a new XPC transport until that implementation and its process boundary are identified. The current source audit is insufficient to conclude that the Guest Bridge endpoint is owned by the Zn's Library app process.

## Next audit targets

1. Trace where `znRAMDonorEndpoint`, `znRAMDonorTest`, `znRAMDonorEnabled`, `znDonorRendezvousEndpoint`, and the rendezvous nonce/session fields are inserted into the LiveProcess extension's `userInfo`.
2. Identify the object that implements `ZNDonorGuestBridgeV1`, its listener delegate, exported object/interface, and the code path that creates its anonymous listener endpoint.
3. Verify peer PID/session/nonce checks and connection invalidation cleanup at that listener.
4. Determine whether the endpoint producer is in another target, generated source, or a file not included in the currently inspected source set.
5. Only then design the single-process self-hosted Provider + Broker arrangement and decide whether the Guest Bridge can be retained unchanged.

## Custom identity requirements

Bundle ID must remain a build-time custom value; no personal Team ID, Bundle ID, or App Group is hard-coded. A signed IPA still requires a concrete valid Bundle ID and matching App Group entitlement at build/sign time.

No build, IPA, on-device XPC test, or runtime PASS is claimed by this audit.
