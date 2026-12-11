#!/bin/bash
set -euo pipefail

APP_PATH="${1:?Usage: audit_ios_entitlements.sh <LiveContainer.app>}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
REQUESTED="$ROOT_DIR/entitlements.xml"
REPORT="${RUNNER_TEMP:-/tmp}/ios-entitlements-audit.txt"
SIGNED_PLIST="${RUNNER_TEMP:-/tmp}/signed-entitlements.plist"
PROFILE_PLIST="${RUNNER_TEMP:-/tmp}/embedded-profile.plist"

{
  echo "ZN's Library — iOS Entitlements Audit"
  echo "App: $APP_PATH"
  echo "Requested source: $REQUESTED"
  echo

  if [[ ! -d "$APP_PATH" ]]; then
    echo "RESULT: FAIL — archived iOS app not found"
    exit 1
  fi

  if ! plutil -lint "$REQUESTED"; then
    echo "RESULT: FAIL — entitlements.xml is not a valid plist"
    exit 1
  fi
  echo "Source plist: VALID"

  # The host app and LiveProcess must request the exact same dynamic store groups.
  python3 - "$REQUESTED" "$ROOT_DIR/LiveProcess/LiveProcess.entitlements" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    host = plistlib.load(f)
with open(sys.argv[2], "rb") as f:
    helper = plistlib.load(f)
key = "com.apple.security.application-groups"
host_groups = host.get(key, [])
helper_groups = helper.get(key, [])
expected = ["$(APP_GROUP_SIDESTORE)", "$(APP_GROUP_ALTSTORE)"]
if host_groups != expected or helper_groups != expected:
    raise SystemExit("FAIL: host app and LiveProcess do not request the same SideStore/AltStore App Groups")
print("App Group source entitlements: PASS — host app and LiveProcess request identical dynamic group IDs")
PY

  if codesign -d --entitlements :- "$APP_PATH" > "$SIGNED_PLIST" 2>/dev/null && plutil -lint "$SIGNED_PLIST" >/dev/null 2>&1; then
    echo "App signature entitlements: PRESENT"
    /usr/libexec/PlistBuddy -c Print "$SIGNED_PLIST" 2>/dev/null || true
  else
    echo "App signature entitlements: NOT EXTRACTABLE"
    echo "This archive may be unsigned/ad-hoc. The final signer (for example SideStore) must apply only entitlements allowed by its provisioning profile."
  fi

  EXTENSION_PATH="$APP_PATH/PlugIns/LiveProcess.appex"
  if [[ ! -d "$EXTENSION_PATH" ]]; then
    echo "RESULT: FAIL — embedded LiveProcess.appex not found at $EXTENSION_PATH"
    exit 1
  fi
  echo "Embedded LiveProcess extension: PRESENT"
  if codesign -d --entitlements :- "$EXTENSION_PATH" > "$RUNNER_TEMP/liveprocess-entitlements.plist" 2>/dev/null && plutil -lint "$RUNNER_TEMP/liveprocess-entitlements.plist" >/dev/null 2>&1; then
    python3 - "$SIGNED_PLIST" "$RUNNER_TEMP/liveprocess-entitlements.plist" <<'PY'
import plistlib, sys
def read(path):
    try:
        with open(path, "rb") as f:
            return plistlib.load(f)
    except Exception:
        return {}
host = read(sys.argv[1])
helper = read(sys.argv[2])
key = "com.apple.security.application-groups"
host_groups = host.get(key, [])
helper_groups = helper.get(key, [])
expected_sidestore_group = "group.com.SideStore.SideStore.8U62H4VW84"
if not helper_groups or not all(isinstance(g, str) and g.startswith("group.") for g in helper_groups):
    raise SystemExit("FAIL: signed LiveProcess extension has no valid group.* App Group entitlement")
if expected_sidestore_group not in helper_groups:
    raise SystemExit("FAIL: LiveProcess is missing the installed SideStore App Group " + expected_sidestore_group)
if host_groups and expected_sidestore_group not in host_groups:
    raise SystemExit("FAIL: Host app is missing the installed SideStore App Group " + expected_sidestore_group)
if host_groups and host_groups != helper_groups:
    raise SystemExit("FAIL: signed host app and LiveProcess App Group entitlements differ")
print("LiveProcess signed App Group entitlements: PRESENT")
print("Installed SideStore App Group: MATCH — " + expected_sidestore_group)
if host_groups:
    print("Signed host/LiveProcess App Group IDs: IDENTICAL")
else:
    print("Host signature unavailable; verify final signed IPA after SideStore signing.")
PY
  else
    echo "LiveProcess signature entitlements: NOT EXTRACTABLE — verify final signed IPA after SideStore signing."
  fi


  PROFILE="$APP_PATH/embedded.mobileprovision"
  if [[ -f "$PROFILE" ]] && security cms -D -i "$PROFILE" > "$PROFILE_PLIST" 2>/dev/null; then
    echo
    echo "Embedded provisioning profile: PRESENT"
    python3 - "$PROFILE_PLIST" "$SIGNED_PLIST" <<'PY'
import plistlib, sys, os
profile_path, signed_path = sys.argv[1:3]
with open(profile_path, "rb") as f:
    profile = plistlib.load(f)
allowed = profile.get("Entitlements", {})
print("Profile team identifiers:", profile.get("TeamIdentifier", []))
print("Profile application identifier:", allowed.get("application-identifier", "(not listed)"))
if os.path.isfile(signed_path):
    try:
        with open(signed_path, "rb") as f:
            signed = plistlib.load(f)
        print("\nSigned entitlement keys:")
        for key in sorted(signed):
            print(" -", key, "=>", signed[key])
        print("\nProfile authorization check:")
        for key, value in signed.items():
            if key not in allowed:
                print(" NOT AUTHORIZED / NOT LISTED:", key)
                continue
            permitted = allowed[key]
            if isinstance(value, list) and isinstance(permitted, list):
                unmatched = []
                for item in value:
                    ok = any(
                        p == item or (isinstance(p, str) and p.endswith("*") and isinstance(item, str) and item.startswith(p[:-1]))
                        for p in permitted
                    )
                    if not ok:
                        unmatched.append(item)
                print(" PARTIAL:", key, "unmatched=" + repr(unmatched) if unmatched else "all values matched")
            else:
                print(" PRESENT:", key, "signed=", repr(value), "profile=", repr(permitted))
    except Exception as e:
        print("Could not parse signed entitlements:", e)
else:
    print("No extractable signed entitlement plist to compare.")
PY
  else
    echo
    echo "Embedded provisioning profile: ABSENT"
    echo "This is not proof that the requested entitlements are active. Check the IPA after SideStore/other final signing."
  fi

  echo
  echo "IMPORTANT:"
  echo "- An entitlement in entitlements.xml is only a request."
  echo "- iOS enforces the entitlements in the final code signature and provisioning profile."
  echo "- HealthKit, Health Records, increased-memory-limit, App Groups and Keychain Groups require the appropriate Apple/profile authorization."
  echo "- This audit does not claim runtime capability unless the final signed IPA and device behavior are verified."
} | tee "$REPORT"

echo "Entitlement audit report: $REPORT"
