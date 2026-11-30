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
