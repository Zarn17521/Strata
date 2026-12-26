#!/bin/bash
set -uo pipefail

ARCHIVE_APP="${1:?Usage: audit_signed_entitlements.sh <archive.app> <main.ipa> <sidestore.ipa>}"
MAIN_IPA="${2:?Missing main IPA}"
SIDESTORE_IPA="${3:?Missing SideStore IPA}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
REPORT="${GITHUB_WORKSPACE:-$ROOT_DIR}/zn-signed-entitlements-audit.txt"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zn-entitlements.XXXXXX")"
VALIDATOR="$ROOT_DIR/.github/scripts/validate_entitlements.py"
FAILURES=0
NOT_VERIFIED=0
trap 'rm -rf "$WORK"' EXIT

[[ -d "$ARCHIVE_APP" ]] || { echo "::error::Archive app not found: $ARCHIVE_APP"; exit 2; }
[[ -f "$MAIN_IPA" ]] || { echo "::error::Main IPA not found: $MAIN_IPA"; exit 2; }
[[ -f "$SIDESTORE_IPA" ]] || { echo "::error::SideStore IPA not found: $SIDESTORE_IPA"; exit 2; }

EXPECTED_GROUP="$(python3 - "$ROOT_DIR/xcconfigs/Global.xcconfig" <<'PY'
import sys
for line in open(sys.argv[1]):
    line = line.strip()
    if line.startswith("APP_GROUP_SIDESTORE") and "=" in line:
        print(line.split("=", 1)[1].strip())
        break
PY
)"
[[ -n "$EXPECTED_GROUP" ]] || { echo "::error::Could not resolve APP_GROUP_SIDESTORE"; exit 2; }

mkdir -p "$(dirname "$REPORT")"
: > "$REPORT"
log() { printf '%s\n' "$*" | tee -a "$REPORT"; }

inspect_bundle() {
  local label="$1" app="$2" source="$3" host_signed="${4:-}"
  local safe signed err profile profile_plist bundle_id
  safe="$(echo "$label" | tr '/ ' '__')"
  signed="$WORK/$safe.plist"
  err="$WORK/$safe.codesign.txt"
  profile="$app/embedded.mobileprovision"
  profile_plist="$WORK/$safe.profile.plist"

  log ""
  log "================================================================"
  log "TARGET: $label"
  log "BUNDLE: $app"
  log "SOURCE ENTITLEMENTS: $source"
  if [[ ! -d "$app" ]]; then log "BUNDLE STATUS: NOT FOUND"; FAILURES=$((FAILURES + 1)); return 0; fi
  bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist" 2>/dev/null || true)
  if [[ -z "$bundle_id" ]]; then
    log "BUNDLE ID: FAIL / UNAVAILABLE"
    FAILURES=$((FAILURES + 1))
  else
    log "BUNDLE ID: $bundle_id"
  fi

  if [[ -f "$source" ]]; then
    if plutil -lint "$source" 2>&1 | tee -a "$REPORT"; then
      log "SOURCE PLIST: PASS"
    else
      log "SOURCE PLIST: FAIL"
      FAILURES=$((FAILURES + 1))
    fi
  else
    log "SOURCE PLIST: NOT FOUND / GENERATED"
  fi

  if codesign -d --entitlements :- "$app" >"$signed" 2>"$err" && plutil -lint "$signed" >/dev/null 2>&1; then
    log "CODESIGN EXTRACTION: PASS"
    plutil -p "$signed" 2>&1 | tee -a "$REPORT"
  else
    log "CODESIGN EXTRACTION: NOT VERIFIED"
    cat "$err" | tee -a "$REPORT" || true
    NOT_VERIFIED=$((NOT_VERIFIED + 1))
  fi

  if [[ -s "$signed" ]]; then
    if python3 - "$signed" "$EXPECTED_GROUP" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, sys
signed = plistlib.load(open(sys.argv[1], "rb"))
groups = signed.get("com.apple.security.application-groups")
expected = [sys.argv[2]]
if groups != expected:
    raise SystemExit("FAIL: signed App Groups %r do not exactly match %r" % (groups, expected))
print("PASS: signed App Group exactly matches configured SideStore group")
PY
    then
      :
    else
      log "SIGNED APP GROUP CHECK: FAIL"
      FAILURES=$((FAILURES + 1))
    fi
    if [[ -n "$host_signed" && -s "$host_signed" ]]; then
      if python3 - "$host_signed" "$signed" "$EXPECTED_GROUP" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, sys
host = plistlib.load(open(sys.argv[1], "rb"))
extension = plistlib.load(open(sys.argv[2], "rb"))
expected = [sys.argv[3]]
hg = host.get("com.apple.security.application-groups")
eg = extension.get("com.apple.security.application-groups")
if hg != eg or hg != expected:
    raise SystemExit("FAIL: Host App Groups %r differ from Extension App Groups %r (expected %r)" % (hg, eg, expected))
print("PASS: Host and Extension App Groups match exactly")
PY
      then
        :
      else
        log "HOST/EXTENSION APP GROUP CHECK: FAIL"
        FAILURES=$((FAILURES + 1))
      fi
    fi
  fi

  if codesign --verify --deep --strict "$app" 2>&1 | tee -a "$REPORT"; then
    log "CODESIGN VERIFY: PASS"
  else
    log "CODESIGN VERIFY: FAIL"
    FAILURES=$((FAILURES + 1))
  fi

  if [[ -f "$profile" ]]; then
    if security cms -D -i "$profile" >"$profile_plist" 2>/dev/null; then
      log "PROFILE CMS DECODE: PASS"
      if [[ -s "$signed" && -n "$bundle_id" ]]; then
        args=(--signed "$signed" --profile "$profile_plist" --bundle-id "$bundle_id" --expected-group "$EXPECTED_GROUP")
        if [[ -n "$host_signed" && -s "$host_signed" ]]; then args+=(--host-signed "$host_signed"); fi
        if python3 "$VALIDATOR" "${args[@]}" 2>&1 | tee -a "$REPORT"; then
          log "PROFILE VALIDATOR: PASS"
        else
          log "PROFILE VALIDATOR: FAIL"
          FAILURES=$((FAILURES + 1))
        fi
      else
        log "PROFILE VALIDATOR: NOT VERIFIED — signed entitlements or Bundle ID unavailable"
        NOT_VERIFIED=$((NOT_VERIFIED + 1))
      fi
    else
      log "PROFILE CMS DECODE: FAIL"
      FAILURES=$((FAILURES + 1))
    fi
  else
    log "PROFILE STATUS: ABSENT — profile authorization NOT VERIFIED (may be ad-hoc/SideStore-signed)"
    NOT_VERIFIED=$((NOT_VERIFIED + 1))
  fi
}

audit_app() {
  local label="$1" app="$2"
  local host_id ext_name ext_path ext_source ext_id host_signed
  local host_label="$label / Main App"
  host_signed="$WORK/$(echo "$host_label" | tr '/ ' '__').plist"
  inspect_bundle "$host_label" "$app" "$ROOT_DIR/entitlements.xml"
  host_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist" 2>/dev/null || true)
  for ext_name in LiveProcess LaunchAppExtension ShareExtension JITHelper LiveWidgetExtension; do
    ext_path="$app/PlugIns/$ext_name.appex"
    case "$ext_name" in
      LiveProcess) ext_source="$ROOT_DIR/LiveProcess/LiveProcess.entitlements" ;;
      LaunchAppExtension) ext_source="$ROOT_DIR/LaunchAppExtension/LaunchAppExtension.entitlements" ;;
      ShareExtension) ext_source="$ROOT_DIR/ShareExtension/ShareExtension.entitlements" ;;
      JITHelper) ext_source="GENERATED/COPIED FROM SHARE EXTENSION ENTITLEMENTS" ;;
      LiveWidgetExtension) ext_source="GENERATED FROM SIGNED HOST ENTITLEMENTS" ;;
    esac
    if [[ ! -d "$ext_path" ]]; then
      log "EXTENSION STATUS: $ext_name NOT PRESENT in this artifact"
      continue
    fi
    inspect_bundle "$label / $ext_name.appex" "$ext_path" "$ext_source" "$host_signed"
    ext_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$ext_path/Info.plist" 2>/dev/null || true)
    if [[ -n "$host_id" && "$ext_id" == "$host_id".* ]]; then
      log "BUNDLE ID PREFIX CHECK [$ext_name]: PASS ($ext_id)"
    else
      log "BUNDLE ID PREFIX CHECK [$ext_name]: FAIL (host=$host_id extension=$ext_id)"
      FAILURES=$((FAILURES + 1))
    fi
  done
}

{
  log "ZN'S LIBRARY — SIGNED ENTITLEMENTS AUDIT"
  log "Commit: ${GITHUB_SHA:-unknown}"
  log "Runner: ${RUNNER_OS:-unknown}"
  log "Expected App Group: $EXPECTED_GROUP"
  log "Source requests, signed entitlements, profile authorization and signature integrity are checked separately."
  audit_app "Xcode archive" "$ARCHIVE_APP"
  for ipa in "$MAIN_IPA" "$SIDESTORE_IPA"; do
    label="$(basename "$ipa" .ipa)"
    dest="$WORK/$label"
    mkdir -p "$dest"
    log ""
    log "EXTRACTING PACKAGED IPA: $ipa"
    if unzip -q "$ipa" -d "$dest"; then
      audit_app "Packaged IPA: $label" "$dest/Payload/LiveContainer.app"
    else
      log "IPA EXTRACTION: FAIL — $ipa"
      FAILURES=$((FAILURES + 1))
    fi
  done
  log ""
  log "AUDIT SUMMARY: FAILURES=$FAILURES; NOT_VERIFIED=$NOT_VERIFIED"
  log "- PASS: each individual successful source, signature, App Group and bundle-ID check is recorded above."
  log "- NOT VERIFIED: missing embedded profiles are not PASS; profile authorization cannot be confirmed."
  log "- FAIL: profile CMS decode errors, unauthorized entitlements, App Group mismatches or invalid code signatures."
  log "- Runtime memory behavior and entitlement authorization are separate checks."
  log "- In-process Guest code uses the Host process signature entitlements."
}
log "REPORT PATH: $REPORT"
if [[ "$FAILURES" -gt 0 ]]; then
  log "FINAL STATUS: FAIL"
  log "CI RESULT: FAILED — one or more validation checks failed."
  exit 1
elif [[ "$NOT_VERIFIED" -gt 0 ]]; then
  log "FINAL STATUS: NOT VERIFIED"
  log "CI RESULT: NON-FAIL — $NOT_VERIFIED item(s) require device/profile evidence; this is not an overall PASS."
else
  log "FINAL STATUS: PASS"
  log "CI RESULT: all configured entitlement and package checks passed."
fi
