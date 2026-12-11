# ZN SideStore RAM Donor Provider Migration

## Goal

Move RAM Donor allocation authority from the ZN's Library host process into the built-in SideStore execution context. ZN's Library becomes the Donor Client/Broker. Runtime adapters (NxNative, MeloNX, and EspressU) consume Donor regions through the Library-owned guest bridge.

This migration must not create a separate SideStore app or change the existing SideStore bundle identity.

## Source baseline

- Reference branch: codex/zn-home-portrait-v011-fix
- Reference commit: 66df4e0e4beb6fb4ccd7902a5e71107f63a966a5
- Implementation branch: codex/sidestore-donor-provider-v1

The reference branch is retained unchanged.

## Process roles

1. **Built-in SideStore / LiveProcess extension** — owns the Provider listener, region-file creation, provider-side quotas, session ownership, and cleanup. The provider is available only while this SideStore LiveProcess session is alive.
2. **ZN's Library host** — owns the Donor Client/Broker. It discovers the provider endpoint over a dedicated rendezvous channel, validates the provider session, and exposes a guest-facing bridge to the selected runtime.
3. **Guest LiveProcess / runtime adapter** — requests a bounded region through the Library bridge, maps the App Group backing file, acknowledges the map, and explicitly unmaps/releases it.

The SideStore provider is not a persistent system daemon. Extension termination, interruption, or refresh abort makes the provider unavailable; the Library must close its upstream connection and clean up broker-owned resources.

## XPC separation

The existing Refresh XPC remains unchanged:
- RefreshServer
- RefreshClient
- startAnonymousListener
- SideStore refresh and notification hooks

Donor discovery uses a separate versioned rendezvous protocol. It must not reuse the Refresh endpoint or mutate the Refresh protocol to carry Donor state.

Expected rendezvous sequence:
1. Library creates a short-lived rendezvous listener and challenge nonce.
2. Library passes that listener endpoint and a provider-session request to the SideStore LiveProcess launch context, independently of the Refresh endpoint.
3. SideStore creates its Provider listener and registers the provider endpoint plus protocol version, session UUID, nonce, and expiry over the rendezvous connection.
4. Library validates the response and connects to the Provider endpoint.
5. Library serves guest requests through its own guest-facing bridge; it does not expose SideStore implementation objects directly to runtime code.

Do not persist a raw NSXPCListenerEndpoint in App Group files or UserDefaults. Endpoint transfer must occur over the authenticated XPC rendezvous channel. App Group storage is for bounded metadata/diagnostics only.

## Provider contract

The Provider contract must be versioned independently from the guest bridge. It covers:
- provider hello / protocol negotiation
- challenge-response registration
- open / close provider session
- request region (minimum, preferred size, alignment, purpose)
- confirm mapped region
- release region after guest unmap confirmation
- provider health / capacity snapshot
- explicit shutdown and cleanup

The existing ZNDonorGuestBridgeV1 guest contract is retained during the first migration phase to avoid breaking current runtime adapters. A later version bump requires a compatibility plan.

## Security requirements

- Validate protocol version, nonce, session UUID, expiry, expected peer PID / audit identity where the platform API supports it, and guest bundle identity.
- Bind each session and region to the exact XPC connection that created it.
- Reject duplicate sessions, cross-peer region access, stale rendezvous replies, invalid sizes, invalid alignments, path traversal, symlinks, and over-quota allocations.
- Use a private App Group region directory, openat, O_NOFOLLOW, exclusive creation, and restrictive file permissions.
- Never treat a caller-supplied bundle identifier alone as strong process authentication.
- Never report game allocator adoption merely because a shared region mapped successfully.

## Capacity policy

Keep the existing device-aware Auto policy as the starting point:
- user-configured cap is bounded
- device ceiling scales with physical memory
- Auto mode keeps a system reserve and exposes only a fraction of current headroom
- capacity is a mapped-region quota, not guaranteed physical RAM

Re-evaluate where headroom is measured after moving allocation authority to SideStore. Provider-process available-memory readings may not represent the combined pressure of the host and guest processes. Do not silently change the current reserve or user cap during migration.

## Lifecycle and cleanup

The provider must clean all sessions, mappings, file descriptors, and backing files on:
- SideStore LiveProcess termination
- extension interruption / cancellation
- rendezvous or Provider XPC invalidation
- explicit provider shutdown
- stale session expiry
- failed allocation / failed map acknowledgement
- failed guest unmap or release

The Library must transition Donor status to unavailable when the provider disappears. Existing guest mappings must not be silently revoked while a guest still owns them; on provider loss, the broker must stop new allocations, mark the session lost, and perform safe cleanup according to confirmed unmap state.

## Required verification

1. Build the LiveContainer and SideStoreSupport targets with the new files included by the synchronized source groups.
2. Verify existing Refresh XPC behavior remains unchanged.
3. Verify rendezvous nonce, version, expiry, and peer rejection cases.
4. Verify provider startup, registration, duplicate registration rejection, and provider shutdown.
5. Verify one-session-per-peer and cross-peer isolation.
6. Verify 16/32/64/128/256/512 MiB region requests and device-aware rejection at capacity limits.
7. Verify map acknowledgement, release acknowledgement, disconnect cleanup, timeout cleanup, and App Group file removal.
8. Verify SideStore interruption makes the Library client unavailable without leaving orphaned regions.
9. Verify guest runtime adapter integration separately; XPC mapping tests do not prove actual NxNative/MeloNX/EspressU allocator adoption.

## Implementation snapshot

The implementation branch now contains the first Provider/Broker migration slice:
- SideStore starts a dedicated Provider rendezvous channel alongside its existing Refresh session.
- LiveProcess starts the Provider only when it is hosting the built-in SideStore selection.
- The Provider uses its own versioned XPC interface, a one-shot nonce/session challenge, and a Library-host PID gate.
- The Library guest bridge forwards per-guest sessions to the Provider using a separate upstream XPC connection per guest.
- The Library tracks returned region paths so it can clean orphaned files after Provider loss and guest disconnect.
- Existing diagnostic shared-memory stages remain on the Library side and keep their independent 64 MiB proof cap.

Current startup limitation: the Provider bootstrap is attached to the built-in SideStore launch performed by RefreshHandler. The Provider is not a persistent daemon; the Library broker reports it unavailable until that SideStore LiveProcess session has registered. An on-demand start action from a game launch has not yet been added.

Build/CI and device validation remain required. Passing Xcode compilation or static source checks does not prove the SideStore extension stays alive, that guest mappings work on-device, or that NxNative/MeloNX/EspressU allocators adopt the regions.

## Migration phases

- **Phase 0 — baseline and contract:** completed by source inspection and this contract.
- **Phase 1 — Provider and rendezvous:** implement the dedicated SideStore-side Provider service and independent endpoint registration.
- **Phase 2 — Library broker/client:** move allocation authority out of AppSceneViewController; retain a guest-facing broker that proxies to SideStore.
- **Phase 3 — runtime bootstrap:** pass only the Library guest-bridge endpoint to LiveProcess runtime adapters.
- **Phase 4 — capacity/lifecycle/security:** validate pressure policy, peer identity, failure handling, and cleanup.
- **Phase 5 — CI and device validation:** build, run protocol diagnostics, package the IPA, and test on-device.

No phase is considered complete based on compilation alone. Runtime mapping and actual allocator adoption are separate acceptance criteria.
