#!/usr/bin/env python3
"""Rename the embedded SideStore guest without changing its identity or storage layout."""
from pathlib import Path
import plistlib
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: rename_embedded_launcher.py <SideStoreApp.framework>")

bundle = Path(sys.argv[1])
plist_path = bundle / "Info.plist"
if not plist_path.is_file():
    raise SystemExit(f"Embedded SideStore Info.plist not found: {plist_path}")

with plist_path.open("rb") as handle:
    info = plistlib.load(handle)

bundle_id = info.get("CFBundleIdentifier")
if not isinstance(bundle_id, str) or not bundle_id:
    raise SystemExit("Embedded SideStore bundle identifier is missing")

info["CFBundleDisplayName"] = "ZN's Launcher"
info["CFBundleName"] = "ZN's Launcher"

with plist_path.open("wb") as handle:
    plistlib.dump(info, handle, sort_keys=False)

with plist_path.open("rb") as handle:
    verified = plistlib.load(handle)

if verified.get("CFBundleIdentifier") != bundle_id:
    raise SystemExit("Bundle identifier changed unexpectedly")
if verified.get("CFBundleDisplayName") != "ZN's Launcher":
    raise SystemExit("Embedded launcher display name was not written")

print(f"Renamed embedded SideStore display name to ZN's Launcher; kept bundle ID {bundle_id}.")
