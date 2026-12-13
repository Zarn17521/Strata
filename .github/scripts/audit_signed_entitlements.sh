#!/bin/bash
set -uo pipefail

ARCHIVE_APP="${1:?Usage: audit_signed_entitlements.sh <archive.app> <main.ipa> <altstore.ipa> <sidestore.ipa>}"
MAIN_IPA="${2:?Missing main IPA}"
ALTSTORE_IPA="${3:?Missing AltStore IPA}"
SIDESTORE_IPA="${4:?Missing SideStore IPA}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
REPORT="${GITHUB_WORKSPACE:-$ROOT_DIR}/zn-signed-entitlements-audit.txt"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zn-entitlements.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

[[ -d "$ARCHIVE_APP" ]] || { echo "::error::Archive app not found: $ARCHIVE_APP"; exit 2; }
[[ -f "$MAIN_IPA" ]] || { echo "::error::Main IPA not found: $MAIN_IPA"; exit 2; }
[[ -f "$ALTSTORE_IPA" ]] || { echo "::error::AltStore IPA not found: $ALTSTORE_IPA"; exit 2; }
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


audit_altstore_package() {
  local app="$1"
  local host_signed="$WORK/altstore-host-signed-entitlements.plist"
  local helper_signed="$WORK/altstore-liveprocess-signed-entitlements.plist"

  log ""
  log "ALTSTORE PACKAGE-SPECIFIC CHECKS:"
  [[ -d "$app" ]] || { log "FAIL: AltStore app bundle missing"; exit 1; }
  [[ ! -e "$app/Frameworks/SideStoreSupport.framework" ]] || {
    log "FAIL: SideStoreSupport.framework unexpectedly embedded in AltStore IPA"
    exit 1
  }
  [[ ! -e "$app/Frameworks/SideStoreApp.framework" ]] || {
    log "FAIL: SideStoreApp.framework unexpectedly embedded in AltStore IPA"
    exit 1
  }
  codesign -d --entitlements :- "$app" >"$host_signed" 2>/dev/null || {
    log "FAIL: AltStore host signed entitlements cannot be extracted"
    exit 1
  }
  codesign -d --entitlements :- "$app/PlugIns/LiveProcess.appex" >"$helper_signed" 2>/dev/null || {
    log "FAIL: AltStore LiveProcess signed entitlements cannot be extracted"
    exit 1
  }
  python3 - "$app/Info.plist" "$host_signed" "$helper_signed" <<'PY' 2>&1 | tee -a "$REPORT"
import plistlib, sys
def load(path):
    with open(path, "rb") as f:
        return plistlib.load(f)
info, host, helper = map(load, sys.argv[1:])
expected_bundle = "com.kdt.livecontainer.8U62H4VW84"
if info.get("CFBundleIdentifier") != expected_bundle:
    raise SystemExit("FAIL: AltStore host Bundle ID changed: " + repr(info.get("CFBundleIdentifier")))
key = "com.apple.security.application-groups"
host_groups = host.get(key, [])
helper_groups = helper.get(key, [])
prefix = "group.com.rileytestut.AltStore."
alt_groups = [g for g in host_groups if isinstance(g, str) and g.startswith(prefix)]
if len(alt_groups) != 1:
    raise SystemExit("FAIL: expected exactly one signed AltStore App Group; got " + repr(alt_groups))
if host_groups != helper_groups:
    raise SystemExit("FAIL: host and LiveProcess signed App Groups differ")
if alt_groups[0] not in helper_groups:
    raise SystemExit("FAIL: LiveProcess is missing the signed AltStore App Group")
print("PASS: AltStore App Group is signed into Host and LiveProcess: " + alt_groups[0])
print("PASS: Host Bundle ID preserved: " + expected_bundle)
print("PASS: SideStore-specific frameworks are absent from the AltStore package")
PY
}

audit_app() {
  local label="$1" app="$2"
  inspect_bundle "$label / Main App" "$app" "$ROOT_DIR/entitlements.xml"
  inspect_bundle "$label / LiveProcess.appex" "$app/PlugIns/LiveProcess.appex" "$ROOT_DIR/LiveProcess/LiveProcess.entitlements"
}

{
  log "ZN'S LIBRARY — SIGNED ENTITLEMENTS AUDIT"
  log "Commit: ${GITHUB_SHA:-unknown}"
  log "Runner: ${RUNNER_OS:-unknown}"
  log "This report distinguishes source requests, code-signature entitlements and embedded profiles."
  audit_app "Xcode archive" "$ARCHIVE_APP"
  for ipa in "$MAIN_IPA" "$ALTSTORE_IPA" "$SIDESTORE_IPA"; do
    if [[ ! -f "$ipa" ]]; then log "PACKAGED IPA: NOT FOUND — $ipa"; continue; fi
    label="$(basename "$ipa" .ipa)"
    dest="$WORK/$label"
    mkdir -p "$dest"
    log ""
    log "EXTRACTING PACKAGED IPA: $ipa"
    if unzip -q "$ipa" -d "$dest"; then
      audit_app "Packaged IPA: $label" "$dest/Payload/LiveContainer.app"
      if [[ "$ipa" == "$ALTSTORE_IPA" ]]; then
        audit_altstore_package "$dest/Payload/LiveContainer.app"
      fi
    else
      log "IPA EXTRACTION: FAIL — $ipa"
    fi
  done
  log ""
  log "AUDIT SUMMARY"
  log "- Source plist values are requests, not proof of signed capability."
  log "- codesign output records entitlements embedded in each inspected bundle signature."
  log "- Embedded profile status is reported independently for host and extension."
  log "- An absent profile in an ad-hoc AltStore/SideStore artifact does not prove the final installed signing state."
  log "- Runtime memory behavior and entitlement authorization are separate checks."
  log "- In-process Guest code executes inside the Host process; process-level entitlements are the Host executable signature entitlements."
  log "- The Guest source app executable is not embedded in this Host IPA, so its independent code signature is not audited by this artifact."
  log "- An absent embedded.mobileprovision means profile authorization cannot be established from this IPA; the final AltStore- or SideStore-installed signing state must be audited separately."
}

log ""
log "REPORT PATH: $REPORT"
