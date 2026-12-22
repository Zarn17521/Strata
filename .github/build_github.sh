#!/bin/bash
set -Eeuo pipefail
trap 'rc=$?; echo "::error::IPA packaging failed at line ${LINENO}: ${BASH_COMMAND} (exit ${rc})" >&2; exit "${rc}"' ERR

ARCHIVE_APP="$archive_path.xcarchive/Products/Applications/LiveContainer.app"
PACKAGE_APP="Payload/LiveContainer.app"
HOST_ENTITLEMENTS="$RUNNER_TEMP/zn-host-signed-entitlements.plist"
HELPER_ENTITLEMENTS="$RUNNER_TEMP/zn-helper-signed-entitlements.plist"
WIDGET_ENTITLEMENTS="$RUNNER_TEMP/zn-widget-signed-entitlements.plist"

wget --https-only https://github.com/LiveContainer/dylibify/releases/download/1.0/dylibify
chmod +x dylibify
brew install ldid

# Capture resolved signed entitlements before modifying the staged app.
codesign -d --entitlements :- "$ARCHIVE_APP" > "$HOST_ENTITLEMENTS" 2>/dev/null
codesign -d --entitlements :- "$ARCHIVE_APP/PlugIns/LiveProcess.appex" > "$HELPER_ENTITLEMENTS" 2>/dev/null
plutil -lint "$HOST_ENTITLEMENTS"
plutil -lint "$HELPER_ENTITLEMENTS"

mkdir -p Payload
ditto "$ARCHIVE_APP" "$PACKAGE_APP"

# Extract the exact upstream MetalFG 3.0.0 package and stage it as an opt-in guest tweak.
METALFG_DEB="$GITHUB_WORKSPACE/Vendor/MetalFG/Binary/com.dnullptr.metalfg_3.0.0_iphoneos-arm64.deb"
METALFG_WORK="$RUNNER_TEMP/metalfg-3.0.0"
METALFG_DIR="$PACKAGE_APP/Frameworks/MetalFG-3.0.0"
test -s "$METALFG_DEB" || { echo "::error::MetalFG 3.0.0 package is missing: $METALFG_DEB"; exit 1; }
command -v xz >/dev/null 2>&1 || brew install xz
mkdir -p "$METALFG_WORK/deb" "$METALFG_WORK/root" "$METALFG_DIR"
(
  cd "$METALFG_WORK/deb"
  echo "Inspecting MetalFG Debian archive: $METALFG_DEB"
  ar -t "$METALFG_DEB" | tee "$METALFG_WORK/ar-members.txt"
  ar -x "$METALFG_DEB"
  test "$(tr -d '\r\n' < debian-binary)" = "2.0" || {
    echo "::error::Unsupported MetalFG Debian package format"
    exit 1
  }
  data_member=$(awk '/^data\.tar\./ { print; exit }' "$METALFG_WORK/ar-members.txt")
  test -n "$data_member" || {
    echo "::error::MetalFG Debian archive has no data.tar.* member"
    exit 1
  }
  echo "Extracting MetalFG payload member: $data_member"
  case "$data_member" in
    *.lzma|*.xz) xz -dc "$data_member" | tar -xf - -C "$METALFG_WORK/root" ;;
    *.gz) gzip -dc "$data_member" | tar -xf - -C "$METALFG_WORK/root" ;;
    *.bz2) bzip2 -dc "$data_member" | tar -xf - -C "$METALFG_WORK/root" ;;
    *.zst) zstd -dc "$data_member" | tar -xf - -C "$METALFG_WORK/root" ;;
    *.tar) tar -xf "$data_member" -C "$METALFG_WORK/root" ;;
    *)
      echo "::error::Unsupported MetalFG data archive compression: $data_member"
      exit 1
      ;;
  esac
)
# Package revisions may place the jailbreak-root prefix at different depths.
# Resolve payload files by their unique names instead of assuming one layout.
METALFG_DYLIB=$(find "$METALFG_WORK/root" -type f -name MetalFG.dylib -print -quit)
METALFG_PLIST=$(find "$METALFG_WORK/root" -type f -name MetalFG.plist -print -quit)
METALLIB_SOURCE=$(find "$METALFG_WORK/root" -type f -name default.metallib -print -quit)
for required_file in "$METALFG_DYLIB" "$METALFG_PLIST" "$METALLIB_SOURCE"; do
  if [[ -z "$required_file" || ! -s "$required_file" ]]; then
    echo "::error::Required MetalFG payload file was not found or is empty: $required_file"
    echo "Extracted MetalFG files:"
    find "$METALFG_WORK/root" -type f -print | head -n 200
    exit 1
  fi
done
echo "Resolved MetalFG payload:"
printf '  dylib: %s\n  plist: %s\n  metallib: %s\n' "$METALFG_DYLIB" "$METALFG_PLIST" "$METALLIB_SOURCE"
cp "$METALFG_DYLIB" "$METALFG_DIR/MetalFG.dylib"
cp "$METALFG_PLIST" "$METALFG_DIR/MetalFG.plist"
cp "$METALLIB_SOURCE" "$METALFG_DIR/default.metallib"
mkdir -p "$METALFG_DIR/.jbroot/Library/Application Support/MetalFG" "$METALFG_DIR/.jbroot/Library/Frameworks" "$METALFG_DIR/.jbroot/usr/lib"
cp "$METALLIB_SOURCE" "$METALFG_DIR/.jbroot/Library/Application Support/MetalFG/default.metallib"
ditto "$PACKAGE_APP/Frameworks/CydiaSubstrate.framework" "$METALFG_DIR/.jbroot/Library/Frameworks/CydiaSubstrate.framework"
lipo -verify_arch arm64 "$METALFG_DIR/MetalFG.dylib"
codesign --force --sign - "$METALFG_DIR/.jbroot/Library/Frameworks/CydiaSubstrate.framework"
codesign --force --sign - "$METALFG_DIR/MetalFG.dylib"
codesign --verify --strict "$METALFG_DIR/MetalFG.dylib"
echo "MetalFG 3.0.0 staged for per-guest opt-in."

# Protect the existing ZN's Library installation identity. The Release
# xcconfig intentionally includes the Team-ID suffix exactly once.
expected_host_bundle_id="com.kdt.livecontainer.83K37AS24C"
host_bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PACKAGE_APP/Info.plist")
if [[ "$host_bundle_id" != "$expected_host_bundle_id" ]]; then
  echo "Host Bundle ID mismatch: expected $expected_host_bundle_id, got $host_bundle_id" >&2
  exit 1
fi
signed_application_identifier=$(/usr/libexec/PlistBuddy -c "Print :application-identifier" "$HOST_ENTITLEMENTS")
expected_application_identifier="83K37AS24C.$expected_host_bundle_id"
if [[ "$signed_application_identifier" != "$expected_application_identifier" ]]; then
  echo "Host application-identifier mismatch: expected $expected_application_identifier, got $signed_application_identifier" >&2
  exit 1
fi
echo "Host Bundle ID identity audit PASS: $host_bundle_id"


# Standalone IPA intentionally omits SideStoreSupport.framework. Sign after
# moving it so the Host resource seal matches the exact packaged contents.
mkdir -p tmp
mv "$PACKAGE_APP/Frameworks/SideStoreSupport.framework" ./tmp/
codesign --force --sign - --entitlements "$HOST_ENTITLEMENTS" "$PACKAGE_APP"
codesign --verify --deep --strict "$PACKAGE_APP"
zip -r "$scheme.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"

# Restore SideStore support and perform all SideStore-specific edits first.
mv ./tmp/SideStoreSupport.framework "$PACKAGE_APP/Frameworks/"

# SideStore must discover the exact App Group provisioned for this host.
# A bare group.com.SideStore.SideStore value is not the installed container ID.
host_app_group=$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$HOST_ENTITLEMENTS")
case "$host_app_group" in
  group.com.SideStore.SideStore.*) ;;
  *)
    echo "Host signing entitlements do not contain the expected SideStore App Group: $host_app_group" >&2
    exit 1
    ;;
esac
/usr/libexec/PlistBuddy -c 'Add :ALTAppGroups array' "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :ALTAppGroups: string $host_app_group" "$PACKAGE_APP/Info.plist"
alt_app_group=$(/usr/libexec/PlistBuddy -c 'Print :ALTAppGroups:0' "$PACKAGE_APP/Info.plist")
if [[ "$alt_app_group" != "$host_app_group" ]]; then
  echo "SideStore ALTAppGroups mismatch: $alt_app_group != $host_app_group" >&2
  exit 1
fi
echo "SideStore App Group: $alt_app_group"

/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:1 dict" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:1:CFBundleURLName string com.kdt.livecontainer.sidestoreurlscheme" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:1:CFBundleURLSchemes array" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:1:CFBundleURLSchemes:0 string sidestore" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:2 dict" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:2:CFBundleURLName string com.kdt.livecontainer.sidestorebackupurlscheme" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:2:CFBundleURLSchemes array" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:2:CFBundleURLSchemes:0 string sidestore-com.kdt.livecontainer" "$PACKAGE_APP/Info.plist"

/usr/libexec/PlistBuddy -c "Add :INIntentsSupported array" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :INIntentsSupported:0 string RefreshAllIntent" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :INIntentsSupported:1 string ViewAppIntent" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :NSUserActivityTypes array" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :NSUserActivityTypes:0 string RefreshAllIntent" "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :NSUserActivityTypes:1 string ViewAppIntent" "$PACKAGE_APP/Info.plist"

/usr/libexec/PlistBuddy -c "Add :PreferenceSpecifiers:3:Type string PSToggleSwitchSpecifier" "$PACKAGE_APP/Settings.bundle/Root.plist"
/usr/libexec/PlistBuddy -c "Add :PreferenceSpecifiers:3:Title string Open SideStore" "$PACKAGE_APP/Settings.bundle/Root.plist"
/usr/libexec/PlistBuddy -c "Add :PreferenceSpecifiers:3:Key string LCOpenSideStore" "$PACKAGE_APP/Settings.bundle/Root.plist"
/usr/libexec/PlistBuddy -c "Add :PreferenceSpecifiers:3:DefaultValue bool false" "$PACKAGE_APP/Settings.bundle/Root.plist"

cd tmp
wget https://github.com/LiveContainer/SideStore/releases/download/nightly/SideStore.ipa
unzip -q SideStore.ipa
cd ..

mv ./tmp/Payload/SideStore.app "$PACKAGE_APP/Frameworks/SideStoreApp.framework"
./dylibify "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore" "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore.dylib"
rm "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore"
mv "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore.dylib" "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore"
ldid -S"" "$PACKAGE_APP/Frameworks/SideStoreApp.framework/SideStore"
cp ./.github/sidelc/LCAppInfo.plist "$PACKAGE_APP/Frameworks/SideStoreApp.framework/"

cp "$PACKAGE_APP/Frameworks/SideStoreApp.framework/Intents.intentdefinition" "$PACKAGE_APP/"
cp "$PACKAGE_APP/Frameworks/SideStoreApp.framework/ViewApp.intentdefinition" "$PACKAGE_APP/"
cp -r "$PACKAGE_APP/Frameworks/SideStoreApp.framework/Metadata.appintents" "$PACKAGE_APP/Metadata.appintents"
sed -i '' 's/9SideStore20RefreshAllAppsIntentV/16SideStoreSupport20RefreshAllAppsIntentV/g' "$PACKAGE_APP/Metadata.appintents/extract.actionsdata"
sed -i '' 's/9SideStore26RefreshAllAppsWidgetIntentV/16SideStoreSupport26RefreshAllAppsWidgetIntentV/g' "$PACKAGE_APP/Metadata.appintents/extract.actionsdata"

mv "$PACKAGE_APP/Frameworks/SideStoreApp.framework/PlugIns/AltWidgetExtension.appex" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex"
# Derive the embedded widget identity from the archived host app. This keeps
# every extension bundle ID under the exact host prefix (including the
# installed Team-ID suffix) and avoids hard-coding the unsuffixed upstream ID.
widget_host_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PACKAGE_APP/Info.plist")
if [[ -z "$widget_host_id" || "$widget_host_id" != com.kdt.livecontainer.* ]]; then
  echo "Unexpected host bundle identifier for SideStore widget: $widget_host_id" >&2
  exit 1
fi
widget_bundle_id="${widget_host_id}.LiveWidget"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $widget_bundle_id" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable LiveWidgetExtension" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/Info.plist"
mv "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/AltWidgetExtension" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/LiveWidgetExtension"

# Generate widget entitlements from the actual signed host identity. Do not
# reuse the legacy static plist: its Team ID and App Group belong to another
# signing identity and would break the SideStore container relationship.
WIDGET_ENTITLEMENTS="$WIDGET_ENTITLEMENTS" python3 .github/scripts/generate_widget_entitlements.py \
  "$HOST_ENTITLEMENTS" "$widget_host_id" \
  "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/Info.plist"
plutil -lint "$WIDGET_ENTITLEMENTS"

# Normalize every embedded app extension against the exact archived host
# identity. The archive may contain multiple extensions (LiveProcess,
# LaunchAppExtension, ShareExtension, and SideStore's LiveWidget); a single
# hard-coded widget fix is not sufficient for the installed Team-ID suffix.
host_bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PACKAGE_APP/Info.plist")
extension_audit="$RUNNER_TEMP/zn-extension-bundle-id-audit.txt"
: > "$extension_audit"
for extension_path in "$PACKAGE_APP"/PlugIns/*.appex; do
  [[ -d "$extension_path" ]] || continue
  extension_name=$(basename "$extension_path" .appex)
  extension_info="$extension_path/Info.plist"
  current_extension_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$extension_info")
  if [[ "$current_extension_id" == "$host_bundle_id".* ]]; then
    expected_extension_id="$current_extension_id"
  else
    case "$current_extension_id" in
      com.kdt.livecontainer.*)
        extension_suffix="${current_extension_id#com.kdt.livecontainer}"
        expected_extension_id="${host_bundle_id}${extension_suffix}"
        ;;
      *)
        echo "Cannot safely derive extension bundle ID for $extension_name: $current_extension_id" >&2
        exit 1
        ;;
    esac
    # Save each Xcode extension's original entitlements before changing its
    # Info.plist, then re-sign it so the modified bundle remains internally valid.
    extension_entitlements="$RUNNER_TEMP/zn-${extension_name}-entitlements.plist"
    codesign -d --entitlements :- "$extension_path" > "$extension_entitlements" 2>/dev/null
    plutil -lint "$extension_entitlements"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $expected_extension_id" "$extension_info"
    codesign --force --sign - --entitlements "$extension_entitlements" "$extension_path"
  fi
  printf '%s -> %s\n' "$extension_name" "$expected_extension_id" | tee -a "$extension_audit"
  if [[ "$expected_extension_id" != "$host_bundle_id".* ]]; then
    echo "Extension bundle ID prefix mismatch: $extension_name ($expected_extension_id)" >&2
    exit 1
  fi
done
cat "$extension_audit"

# Re-sign the SideStore framework and widget, then seal the Host app last.
codesign --force --sign - "$PACKAGE_APP/Frameworks/SideStoreApp.framework"
codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex"
codesign --force --sign - --entitlements "$HOST_ENTITLEMENTS" "$PACKAGE_APP"
codesign --verify --deep --strict "$PACKAGE_APP"
plutil -lint "$PACKAGE_APP/Info.plist"
plutil -lint "$PACKAGE_APP/Settings.bundle/Root.plist"

# No plist/resource/executable changes are allowed after Host signing.
zip -r "$scheme+SideStore.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"
