#!/bin/bash
set -uo pipefail

ARCHIVE_APP="${1:?Usage: audit_signed_entitlements.sh <archive.app> <main.ipa> <sidestore.ipa>}"
MAIN_IPA="${2:?Missing main IPA}"
SIDESTORE_IPA="${3:?Missing SideStore IPA}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
REPORT="${GITHUB_WORKSPACE:-$ROOT_DIR}/zn-signed-entitlements-audit.txt"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zn-entitlements.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

[[ -d "$ARCHIVE_APP" ]] || { echo "::error::Archive app not found: $ARCHIVE_APP"; exit 2; }
[[ -f "$MAIN_IPA" ]] || { echo "::error::Main IPA not found: $MAIN_IPA"; exit 2; }
[[ -f "$SIDESTORE_IPA" ]] || { echo "::error::SideStore IPA not found: $SIDESTORE_IPA"; exit 2; }

mkdir -p "$(dirname "$REPORT")"
: > "$REPORT"
log() { printf '%s\n' "$*" | tee -a "$REPORT"; }

inspect_bundle() {
  local label="$1" app="$2" source="$3"
  local signed="$WORK/$(echo "$label" | tr '/ ' '__').plist"
  local err="$WORK/$(echo "$label" | tr '/ ' '__').codesign.txt"
  local profile="$app/embedded.mobileprovision"
  local profile_plist="$WORK/$(echo "$label" | tr '/ ' '__').profile.plist"

  log ""
  log "================================================================"
  log "TARGET: $label"
  log "BUNDLE: $app"
  log "SOURCE ENTITLEMENTS: $source"
  if [[ ! -d "$app" ]]; then log "BUNDLE STATUS: NOT FOUND"; return 0; fi

  if [[ -f "$source" ]]; then
    log "SOURCE PLIST:"
    plutil -lint "$source" 2>&1 | tee -a "$REPORT" || true
    python3 - "$source" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
for k in sorted(p): print(f" SOURCE KEY: {k} = {p[k]!r}")
for k in ("com.apple.developer.kernel.increased-memory-limit",
          "com.apple.security.application-groups"):
    print(f" SOURCE CHECK [{k}]: {p.get(k, 'NOT REQUESTED')!r}")
PY
  else
    log "SOURCE PLIST: NOT FOUND"
  fi

  log ""
  log "SIGNED ENTITLEMENTS (codesign -d --entitlements :-):"
  if codesign -d --entitlements :- "$app" >"$signed" 2>"$err" && plutil -lint "$signed" >/dev/null 2>&1; then
    log "CODESIGN EXTRACTION: PASS"
    cat "$signed" | tee -a "$REPORT"
    python3 - "$signed" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
print("SIGNED ENTITLEMENT KEYS:")
for k in sorted(p): print(f" - {k} = {p[k]!r}")
key = "com.apple.developer.kernel.increased-memory-limit"
print("INCREASED MEMORY SIGNED STATUS:",
      "PRESENT = " + repr(p[key]) if key in p else "NOT PRESENT")
key = "com.apple.security.application-groups"
groups = p.get(key)
print("APP GROUPS SIGNED STATUS:",
      "PRESENT = " + repr(groups) if groups else "NOT PRESENT")
PY
  else
    log "CODESIGN EXTRACTION: NOT EXTRACTABLE"
    cat "$err" | tee -a "$REPORT" || true
    log "INCREASED MEMORY SIGNED STATUS: UNKNOWN (signature entitlement extraction failed)"
    log "APP GROUPS SIGNED STATUS: UNKNOWN (signature entitlement extraction failed)"
  fi

  log ""
  log "CODE SIGNATURE VERIFICATION:"
  if codesign --verify --deep --strict "$app" 2>&1 | tee -a "$REPORT"; then
    log "CODESIGN VERIFY: PASS"
  else
    log "CODESIGN VERIFY: FAIL / NOT VALIDATED"
  fi

  log ""
  log "EMBEDDED PROVISIONING PROFILE:"
  if [[ -f "$profile" ]]; then
    if security cms -D -i "$profile" >"$profile_plist" 2>/dev/null; then
      log "PROFILE STATUS: PRESENT (CMS decode PASS)"
      python3 - "$profile_plist" "$signed" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, os, sys
profile = plistlib.load(open(sys.argv[1], "rb"))
allowed = profile.get("Entitlements", {})
print("PROFILE TEAM IDENTIFIERS:", profile.get("TeamIdentifier", []))
print("PROFILE APPLICATION IDENTIFIER:", allowed.get("application-identifier", "NOT PRESENT"))
print("PROFILE ENTITLEMENT KEYS:")
for k in sorted(allowed): print(f" - {k} = {allowed[k]!r}")
signed = {}
if os.path.isfile(sys.argv[2]):
    try: signed = plistlib.load(open(sys.argv[2], "rb"))
    except Exception: pass
for k in ("com.apple.developer.kernel.increased-memory-limit",
          "com.apple.security.application-groups"):
    print(f"PROFILE AUTHORIZATION [{k}]:")
    if k not in signed: print("  NOT CHECKED — signed key absent/unavailable")
    elif k not in allowed: print("  NOT LISTED in embedded profile")
    else:
        sv, pv = signed[k], allowed[k]
        if isinstance(sv, list) and isinstance(pv, list):
            unmatched = [x for x in sv if not any(
                y == x or (isinstance(y, str) and y.endswith("*")
                           and isinstance(x, str) and x.startswith(y[:-1]))
                for y in pv)]
            print("  " + ("AUTHORIZED VALUES MATCH" if not unmatched
                          else "PARTIAL / UNMATCHED: " + repr(unmatched)))
        else: print("  SIGNED =", repr(sv), "; PROFILE =", repr(pv), "; MATCH =", sv == pv)
PY
    else
      log "PROFILE STATUS: PRESENT BUT CMS DECODE FAILED"
    fi
  else
    log "PROFILE STATUS: ABSENT"
    log "PROFILE AUTHORIZATION: CANNOT BE ESTABLISHED FROM THIS BUNDLE"
  fi
}

audit_app() {
  local label="$1" app="$2"
  local host_id ext_name ext_path ext_source ext_id
  inspect_bundle "$label / Main App" "$app" "$ROOT_DIR/entitlements.xml"
  if [[ ! -d "$app" ]]; then return 0; fi
  host_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist" 2>/dev/null || true)
  log "HOST BUNDLE ID: ${host_id:-UNAVAILABLE}"
  for ext_name in LiveProcess LaunchAppExtension ShareExtension JITHelper LiveWidgetExtension; do
    ext_path="$app/PlugIns/$ext_name.appex"
    case "$ext_name" in
      LiveProcess) ext_source="$ROOT_DIR/LiveProcess/LiveProcess.entitlements" ;;
      LaunchAppExtension) ext_source="$ROOT_DIR/LaunchAppExtension/LaunchAppExtension.entitlements" ;;
      ShareExtension) ext_source="$ROOT_DIR/ShareExtension/ShareExtension.entitlements" ;;
      JITHelper) ext_source="$ROOT_DIR/ShareExtension/ShareExtension.entitlements (copied by embed-jit-helper.py)" ;;
      LiveWidgetExtension) ext_source="GENERATED FROM SIGNED HOST ENTITLEMENTS" ;;
    esac
    if [[ ! -d "$ext_path" ]]; then
      log "EXTENSION STATUS: $ext_name NOT PRESENT in this artifact"
      continue
    fi
    inspect_bundle "$label / $ext_name.appex" "$ext_path" "$ext_source"
    ext_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$ext_path/Info.plist" 2>/dev/null || true)
    if [[ -n "$host_id" && "$ext_id" == "$host_id".* ]]; then
      log "BUNDLE ID PREFIX CHECK [$ext_name]: PASS ($ext_id)"
    else
      log "BUNDLE ID PREFIX CHECK [$ext_name]: FAIL / NOT VERIFIED (host=$host_id extension=$ext_id)"
    fi
  done
}

{
  log "ZN'S LIBRARY — SIGNED ENTITLEMENTS AUDIT"
  log "Commit: ${GITHUB_SHA:-unknown}"
  log "Runner: ${RUNNER_OS:-unknown}"
  log "This report distinguishes source requests, code-signature entitlements and embedded profiles."
  audit_app "Xcode archive" "$ARCHIVE_APP"
  for ipa in "$MAIN_IPA" "$SIDESTORE_IPA"; do
    if [[ ! -f "$ipa" ]]; then log "PACKAGED IPA: NOT FOUND — $ipa"; continue; fi
    label="$(basename "$ipa" .ipa)"
    dest="$WORK/$label"
    mkdir -p "$dest"
    log ""
    log "EXTRACTING PACKAGED IPA: $ipa"
    if unzip -q "$ipa" -d "$dest"; then
      audit_app "Packaged IPA: $label" "$dest/Payload/LiveContainer.app"
    else
      log "IPA EXTRACTION: FAIL — $ipa"
    fi
  done
  log ""
  log "AUDIT SUMMARY"
  log "- Source plist values are requests, not proof of signed capability."
  log "- codesign output records entitlements embedded in each inspected bundle signature."
  log "- Embedded profile status is reported independently for host and extension."
  log "- An absent profile in an ad-hoc/SideStore-targeted artifact does not prove the final SideStore-installed signature state."
  log "- Runtime memory behavior and entitlement authorization are separate checks."
  log "- In-process Guest code executes inside the Host process; process-level entitlements are the Host executable signature entitlements."
  log "- The Guest source app executable is not embedded in this Host IPA, so its independent code signature is not audited by this artifact."
  log "- An absent embedded.mobileprovision means profile authorization cannot be established from this IPA; the final SideStore-installed signing state must be audited separately."
}

log ""
log "REPORT PATH: $REPORT"
