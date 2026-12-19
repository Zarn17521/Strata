#!/bin/bash
set -euo pipefail
set -x

ARCHIVE_APP="$archive_path.xcarchive/Products/Applications/LiveContainer.app"
PACKAGE_APP="Payload/LiveContainer.app"
HOST_ENTITLEMENTS="$RUNNER_TEMP/zn-host-signed-entitlements.plist"
HELPER_ENTITLEMENTS="$RUNNER_TEMP/zn-helper-signed-entitlements.plist"
WIDGET_ENTITLEMENTS=".github/sidelc/LiveWidgetExtension_adhoc.xml"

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
test -s "$METALFG_DEB" || { echo "::error::MetalFG 3.0.0 package is missing"; exit 1; }
command -v xz >/dev/null 2>&1 || brew install xz
mkdir -p "$METALFG_WORK/deb" "$METALFG_WORK/root" "$METALFG_DIR"
(
  cd "$METALFG_WORK/deb"
  ar -x "$METALFG_DEB"
  test "$(cat debian-binary)" = "2.0"
  xz --format=lzma -dc data.tar.lzma | tar -xf - -C "$METALFG_WORK/root"
)
METALFG_PAYLOAD="$METALFG_WORK/root/var/jb"
METALFG_DYLIB="$METALFG_PAYLOAD/Library/MobileSubstrate/DynamicLibraries/MetalFG.dylib"
METALFG_PLIST="$METALFG_PAYLOAD/Library/MobileSubstrate/DynamicLibraries/MetalFG.plist"
# MetalFG package layouts have varied; locate its compiled library inside the
# extracted payload instead of assuming a single hard-coded directory.
METALLIB_SOURCE="$(find "$METALFG_PAYLOAD" -type f \\( -name 'default.metallib' -o -name '*.metallib' \\) -print | head -n 1)"
test -s "$METALFG_DYLIB"
test -s "$METALFG_PLIST"
if [ -z "$METALLIB_SOURCE" ] || [ ! -s "$METALLIB_SOURCE" ]; then
  echo "::error::MetalFG package contains no compiled .metallib; extracted payload files:"
  find "$METALFG_PAYLOAD" -type f -print | sort
  exit 1
fi
echo "Using MetalFG shader library: $METALLIB_SOURCE"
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

# Standalone IPA intentionally omits SideStoreSupport.framework. Sign after
# moving it so the Host resource seal matches the exact packaged contents.
mkdir -p tmp
mv "$PACKAGE_APP/Frameworks/SideStoreSupport.framework" ./tmp/
codesign --force --sign - --entitlements "$HOST_ENTITLEMENTS" "$PACKAGE_APP"
codesign --verify --deep --strict "$PACKAGE_APP"
zip -r "$scheme.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"

# Restore SideStore support and perform all SideStore-specific edits first.
mv ./tmp/SideStoreSupport.framework "$PACKAGE_APP/Frameworks/"

/usr/libexec/PlistBuddy -c 'Add :ALTAppGroups array' "$PACKAGE_APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :ALTAppGroups: string group.com.SideStore.SideStore' "$PACKAGE_APP/Info.plist"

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
widget_host_id="${ZN_INSTALLED_HOST_ID:-com.kdt.livecontainer}"
widget_bundle_id="${widget_host_id}.LiveWidget"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $widget_bundle_id" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable LiveWidgetExtension" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/Info.plist"
mv "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/AltWidgetExtension" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex/LiveWidgetExtension"

# Existing Xcode-signed LiveProcess.appex is untouched. Re-sign the changed
# SideStore framework and widget, then seal the Host app last.
codesign --force --sign - "$PACKAGE_APP/Frameworks/SideStoreApp.framework"
codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$PACKAGE_APP/PlugIns/LiveWidgetExtension.appex"
codesign --force --sign - --entitlements "$HOST_ENTITLEMENTS" "$PACKAGE_APP"
codesign --verify --deep --strict "$PACKAGE_APP"
plutil -lint "$PACKAGE_APP/Info.plist"
plutil -lint "$PACKAGE_APP/Settings.bundle/Root.plist"

# No plist/resource/executable changes are allowed after Host signing.
zip -r "$scheme+SideStore.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"
