# Built-in ZN Launcher module

This source module is compiled into the ZN's Library / Strata app target; it is not a separate IPA.

## Included in this integration slice
- Bundled profile catalog sourced from NxNative `no-bc` at `effcea8f2f9a71334b8721ccb66587f4dc3eb0cb`.
- Per-title game records, security-scoped bookmarks for user-selected Base / Update / DLC / Keys files, and saved BC / No-BC preference.
- A fail-closed Donor manager interface. It never reports a connected session from memory telemetry alone.

## Not yet implemented
- A production Host-side XPC Donor service and authenticated Launcher-to-Host session adapter.
- NxNative allocator integration for ordinary game allocations.
- A verified BC build pipeline and the No-BC package builder.
- UI entry-point wiring. Existing Library UI is intentionally unchanged in this slice.

A selected file bookmark is not a copied game file. Build mode is a saved preference, not proof that a pipeline supports a title. No game IPA is rebuilt by this module.
