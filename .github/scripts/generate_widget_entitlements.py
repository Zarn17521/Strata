#!/usr/bin/env python3
"""Generate SideStore LiveWidget entitlements from the signed host app."""
import plistlib
import sys

if len(sys.argv) != 4:
    raise SystemExit("usage: generate_widget_entitlements.py <host-entitlements.plist> <host-bundle-id> <widget-info.plist>")

host_path, host_bundle_id, widget_info_path = sys.argv[1:]
with open(host_path, "rb") as f:
    host = plistlib.load(f)
with open(widget_info_path, "rb") as f:
    widget_info = plistlib.load(f)

host_app_id = host.get("application-identifier")
team_id = host.get("com.apple.developer.team-identifier")
groups = host.get("com.apple.security.application-groups", [])
widget_bundle_id = widget_info.get("CFBundleIdentifier")

if not isinstance(host_app_id, str) or not host_app_id.endswith("." + host_bundle_id):
    raise SystemExit(f"Host application-identifier does not match host Bundle ID: {host_app_id!r}")
if not isinstance(team_id, str) or not team_id:
    raise SystemExit("Host signed entitlements do not contain a team identifier")
if not isinstance(widget_bundle_id, str) or not widget_bundle_id.startswith(host_bundle_id + "."):
    raise SystemExit(f"Widget Bundle ID is not nested under host Bundle ID: {widget_bundle_id!r}")

side_groups = [g for g in groups if isinstance(g, str) and g.startswith("group.com.SideStore.SideStore.")]
if len(side_groups) != 1:
    raise SystemExit(f"Expected exactly one suffixed SideStore App Group in host entitlements, found: {side_groups!r}")

# AppIdentifierPrefix is not guaranteed to equal Team ID. Derive it from
# the signed host application-identifier instead of hard-coding either value.
prefix = host_app_id[:-len(host_bundle_id)]
entitlements = {
    "application-identifier": prefix + widget_bundle_id,
    "com.apple.developer.team-identifier": team_id,
    "com.apple.security.application-groups": side_groups,
}
if "get-task-allow" in host:
    entitlements["get-task-allow"] = bool(host["get-task-allow"])

with open(sys.argv[0] if False else sys.argv[0] + ".unused", "w") if False else open("/dev/null", "w") as _:
    pass
# Output path is supplied through WIDGET_ENTITLEMENTS by the caller.
out_path = __import__("os").environ.get("WIDGET_ENTITLEMENTS")
if not out_path:
    raise SystemExit("WIDGET_ENTITLEMENTS output path is not set")
with open(out_path, "wb") as f:
    plistlib.dump(entitlements, f, sort_keys=True)
print(f"Generated widget entitlements for {widget_bundle_id}; App Group: {side_groups[0]}")
