# SideStore RAM Donor Provider Migration

Status: design checkpoint for `codex/sidestore-ramdonor-provider-v1`. This document does not claim that the provider has been moved or that any runtime uses donor-backed allocations.

## Required ownership model

- **SideStore component hosted by LiveProcess = RAM Donor Provider.**
- **ZN's Library (the containing app / scene host) = RAM Donor Client.**
- NxNative, MeloNX, and EspressU receive access only through runtime-specific adapters managed by ZN's Library.
- Do not create a second standalone SideStore app or move this work to another repository.

## Source facts established on the base branch

1. `SideStoreSupport/SideStore.swift` starts the embedded SideStore by creating an `NSExtension` for `LiveProcess.appex`, selecting `builtinSideStore`, and passing a refresh listener endpoint in the extension item.
2. `LiveProcess/Info.plist` declares an application-style extension process. The SideStore code is therefore hosted through the LiveProcess lifecycle; the source does not establish an independent SideStore app process.
3. `LiveProcess/SideStoreLiveProcessHandler.m` currently contains only a singleton shell. `SideStoreSupport/XPCServer` implements the existing refresh coordination protocol and must remain separate from the new Donor protocol.
4. The current `ZNRAMDonorHost` implementation is in `MultitaskSupport/AppSceneViewController.m`, owned by the ZN Library scene. It implements `ZNDonorGuestBridgeV1`, session ownership, App Group region files, map/release acknowledgements, and cleanup.
5. `LiveProcess/ZNDonorBootstrap.h` and `LiveProcess/StrataRAMDonorTest.h` already define bootstrap and version-1 guest bridge contracts, but the bridge is currently documented as an opt-in diagnostic channel, not a production SideStore provider.
6. The base-branch architecture document explicitly states that no ordinary game/GPU allocator use has been proven.

## Target process topology

```text
SideStoreSupport / builtinSideStore
              |
              v
     LiveProcess process
     RAM Donor Provider
     - provider listener
     - session/region ownership
     - device-aware budget
     - lifecycle cleanup
              ^
              | versioned authenticated XPC bridge
              v
       ZN's Library process
       RAM Donor Client
       - discovers/starts SideStore provider
       - requests/monitors sessions
       - passes scoped bridge access to runtimes
              |
      +-------+--------+
      |       |        |
   NxNative MeloNX  EspressU
   adapter   adapter  adapter
```

The XPC endpoint must be published from the actual LiveProcess process to the ZN Library client. Do not assume that the existing Host-to-LiveProcess diagnostic endpoint can be reused in reverse without a new handshake. The existing refresh listener and its protocol are not the Donor transport.

## Migration plan

### Phase 1 — Provider endpoint and lifecycle
- Implement a dedicated, versioned Donor provider protocol in the LiveProcess-hosted SideStore component.
- Keep the existing SideStore refresh XPC protocol unchanged.
- Publish the provider endpoint to ZN's Library through an explicit launch/ready handshake.
- Tie listener lifetime to the SideStore/LiveProcess lifecycle; invalidate sessions and clean owned regions on disconnect or process exit.
- Authenticate the expected ZN Library client and selected guest identity; reject stale tokens, duplicate sessions, invalid paths, and unsupported protocol versions.

### Phase 2 — ZN's Library becomes client-only
- Replace scene-owned allocation calls with a client adapter that discovers the SideStore provider endpoint.
- Keep UI, consent, guest selection, HUD, and runtime policy in ZN's Library.
- ZN's Library must not create or own provider region files after migration.
- During staged rollout, do not silently fall back to the old scene-owned provider. Make provider-unavailable state explicit so ownership is never ambiguous.

### Phase 3 — runtime adapters
- NxNative first; then MeloNX and EspressU independently.
- A mapped shared region is not equivalent to heap usage. Each adapter must prove allocator ownership, alignment, allocation/free behavior, concurrency, and GPU/no-copy lifetime.
- Do not redirect the existing guest heap, alias mappings, guest file backing, page punching/zeroing, NVN, or Metal allocations as part of the transport migration alone.

### Phase 4 — validation and cutover
1. Build and inspect signed App Group entitlements for the exact participating processes.
2. Verify distinct Host and LiveProcess PIDs and provider endpoint ownership.
3. Verify session authentication, region create/map/ack/release, disconnect cleanup, and pressure handling.
4. Run existing SideStore refresh/install regression checks.
5. Verify ZN's Library operates as a client and cannot create provider-owned regions.
6. Only after the above pass, enable a runtime adapter behind an explicit opt-in.

## Protected constraints

- Preserve SideStore refresh/install behavior and the current refresh XPC protocol.
- Do not modify protected donor ABI `8a63e8b`, donor-abi CI baseline `5094b7f`, or Runtime Contract Mock `19f097d` without a separately validated change.
- Keep automatic per-device capacity selection. Never hard-code the same MB limit for every iPhone.
- A shared mapping does not add physical RAM or bypass iOS memory limits.
- Never report mapped bytes as actively allocated guest RAM.
- No arbitrary third-party app injection or unsupported cross-process heap manipulation.

## Current implementation gap

The base branch still owns `ZNRAMDonorHost` inside `AppSceneViewController.m`. The first code change must move provider ownership to the LiveProcess-hosted SideStore lifecycle and establish the reverse endpoint handshake. Merely adding a client wrapper or renaming the current Host would not satisfy the requested architecture.
