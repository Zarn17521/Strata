#!/usr/bin/env bash
set -euo pipefail

source_ipa="${1:?Usage: create_host_only_diagnostic.sh <source.ipa> <output.ipa>}"
output_ipa="${2:?Usage: create_host_only_diagnostic.sh <source.ipa> <output.ipa>}"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/zn-host-only.XXXXXX")"
trap 'rm -rf "$work"' EXIT

test -s "$source_ipa"
unzip -q "$source_ipa" -d "$work"
app="$(find "$work/Payload" -maxdepth 1 -type d -name '*.app' -print -quit)"
if [[ -z "$app" ]]; then echo '::error::No host .app found in source IPA'; exit 1; fi

helper="$app/PlugIns/MemoryHelperExtension.appex"
if [[ ! -d "$helper" ]]; then echo '::error::Expected MemoryHelperExtension.appex at PlugIns'; exit 1; fi
before="$(find "$app/PlugIns" -maxdepth 1 -type d -name '*.appex' -exec basename {} \; | sort)"
rm -rf "$helper"
after="$(find "$app/PlugIns" -maxdepth 1 -type d -name '*.appex' -exec basename {} \; | sort)"
if grep -q 'MemoryHelperExtension.appex' <<<"$after"; then echo '::error::Helper remains'; exit 1; fi
if [[ "$before" == "$after" ]]; then echo '::error::Extension inventory unchanged'; exit 1; fi

# Keep host-generated ExtensionKit point registration intact; this test removes only the helper bundle.
if ! find "$app" -type f -name '*.appexpt' -print -quit | grep -q .; then echo '::warning::No .appexpt registration file found'; fi
mkdir -p "$(dirname "$output_ipa")"
output_dir="$(cd "$(dirname "$output_ipa")" && pwd)"
output_path="$output_dir/$(basename "$output_ipa")"
rm -f "$output_path"
(cd "$work" && zip -qry "$output_path" Payload -x '._*' -x '.DS_Store' -x '__MACOSX')
test -s "$output_path"
echo "Source IPA: $source_ipa"
echo 'Removed: PlugIns/MemoryHelperExtension.appex'
echo 'Remaining PlugIns extensions:'
printf '%s\n' "$after"
echo "PASS: host-only diagnostic IPA created at $output_ipa"
echo '::warning::Removing an embedded extension invalidates the outer app signature. Install only through the normal supported sideload/signing flow so the host is re-signed.'
