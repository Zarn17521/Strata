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

- [ ] Dedicated helper target is present in the Xcode project.
- [ ] Host can launch the helper using a supported public API.
- [ ] XPC connection completes and a versioned ping/pong succeeds.
- [ ] Shared-memory region can be created, mapped by both parties, validated, and released.
- [ ] Memory-pressure events trigger safe release and do not destabilize the host.
- [ ] Resigned IPA contains correctly nested extension bundle identifiers and matching executable names.
- [ ] Device tests pass on the target iPhone before feature claims or merge.

## Current status

This document records the integration plan only. It does not claim that helper launch, XPC, shared memory, or RAM Donor runtime is implemented or working yet.
