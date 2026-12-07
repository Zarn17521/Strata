#!/usr/bin/env python3
"""Static regression checks for the Nintendo-style ZN Library home and retired UI features."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
switchboard = (ROOT / "LiveContainerSwiftUI/Views/StrataSwitchboard.swift").read_text()
settings = (ROOT / "LiveContainerSwiftUI/Views/StrataSettingsApp.swift").read_text()
app_settings = (ROOT / "LiveContainerSwiftUI/Views/AppList/AppSettings/LCAppSettingsView.swift").read_text()
guest = (ROOT / "LiveContainer/StrataGuestControls.m").read_text()
artwork = (ROOT / "LiveContainerSwiftUI/Views/LiveBoardArtworkStore.swift").read_text()
library_content = switchboard.split("@ViewBuilder private func libraryContent", 1)[1].split("private func gameTile", 1)[0]
app_options_sheet = switchboard.split("@ViewBuilder private func appOptionsSheet", 1)[1].split("@ViewBuilder private func appSettingsSheet", 1)[0]
overlay = (ROOT / "LiveContainerSwiftUI/Views/StrataMemoryOverlay.swift").read_text()
launcher = (ROOT / "LiveContainerSwiftUI/Views/LiveBoard.swift").read_text()

checks = {
    "Home screen remains landscape-locked while per-game rotation shortcut is available": "LiveBoardOrientationLock(mask: .landscape)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text() and "StrataSwitchboardGameRotation" in switchboard and 'dockAction("Game Rotation"' in switchboard,
    "About ZN is available from Settings": 'Entry(id: "about", title: "About ZN"' in settings,
    "Nintendo-style horizontal game shelf exists": 'accessibilityIdentifier("switchboard.gameShelf")' in switchboard and "ScrollView(.horizontal" in switchboard,
    "single tap selects only, Launch Game shortcut launches, and long press opens compact App Controls": "LongPressGesture(minimumDuration: 0.48)" in library_content and ".exclusively(before: TapGesture())" in library_content and "case .first:" in library_content and "appOptionsApp = LiveBoardAppearanceSelection(app: app)" in library_content and "case .second:" in library_content and "selectedKey = key" in library_content and "activate(app)" not in library_content and 'accessibilityIdentifier("switchboard.launchGame")' in switchboard and "if let app = selected { activate(app) }" in switchboard and ".sheet(item: $appOptionsApp" in switchboard and "appOptionsSheet(selection)" in switchboard and "presentationDetents([.medium, .large])" in app_options_sheet and '.navigationTitle("App Controls")' in app_options_sheet and "appOptions(selection.app, perform:" in app_options_sheet,
    "bottom dock keeps only JIT, Game Mode, Game Rotation and Launch Game with green icon-only active state": 'dockAction("Frame Gen"' not in switchboard and 'dockAction("RAM Donor"' not in switchboard and 'dockAction("JIT"' in switchboard and 'dockAction("Game Mode"' in switchboard and 'dockAction("Game Rotation"' in switchboard and '.foregroundStyle(isOn ? Color.green : foreground.opacity(0.48))' in switchboard and 'buttonSurface.opacity(0.55)' in switchboard and 'tint.opacity' not in switchboard and 'accessibilityIdentifier("switchboard.launchGame")' in switchboard,
    "Switchboard game icons use the reduced shelf size": "let iconSide = min(148, max(104, width * 0.24))" in library_content,
    "dark Nintendo-style home has a persistent theme toggle": "darkMode.toggle()" in switchboard and 'StrataSwitchboardAMOLEDDark' in switchboard and "private let darkMode = true" not in switchboard,
    "Frame Generation dock toggle writes the same per-app preference as its settings screen": 'StrataFrameGenApps' in switchboard and 'entry["mode"] = frameGenEnabled ? "off" : "2x"' in switchboard and 'StrataFrameGenApps' in (ROOT / "LiveContainerSwiftUI/Views/StrataFrameGenSettings.swift").read_text(),
    "RAM Donor guest preference remains connected without a home dock shortcut": 'ZN_RAM_DONOR_APPS' in switchboard and 'dictionaryForKey:@"ZN_RAM_DONOR_APPS"' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and 'donorApps[_bundleId]' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text(),
    "RAM Donor Host endpoint, LiveProcess bootstrap, and NxNative v1 XPC contract stay aligned": "NSXPCListener anonymousListener" in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and 'userInfo[@"znRAMDonorEndpoint"] = self.znRAMDonorListener.endpoint' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and "ZNLiveProcessDonorBootstrap" in (ROOT / "LiveProcess/main.m").read_text() and "copyBootstrap" in (ROOT / "LiveProcess/main.m").read_text() and '@\"endpoint\":endpoint' in (ROOT / "LiveProcess/main.m").read_text() and '@\"group\":group' in (ROOT / "LiveProcess/main.m").read_text() and '@\"guest\":guest' in (ROOT / "LiveProcess/main.m").read_text() and "ZNDonorGuestBridgeV1" in (ROOT / "LiveProcess/StrataRAMDonorTest.h").read_text() and all(selector in (ROOT / "LiveProcess/StrataRAMDonorTest.h").read_text() for selector in ("openDonorSessionForGuestBundleID", "requestDonorRegionForSession", "confirmDonorRegionMappedForSession", "releaseDonorRegionForSession", "closeDonorSession")) and '@"Library/StrataDonor/Regions"' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text(),
    "retired ZN Launcher tile and callback are absent": "launcherKey" not in switchboard and "ZN’s Launcher" not in switchboard and "openZNLauncher" not in switchboard,
    "skin settings are removed": "StrataNxSkinSettings" not in settings and "portraitskin" not in settings and "StrataNxSkinEnabled" not in settings,
    "custom skin and adaptive skin memory settings are removed": "ZNAdaptiveSkinMemoryV1" not in settings and "ZNSkinMemoryModeV1" not in settings and "RAM Optimization" not in settings,
    "per-game orientation setting is removed": "uiOrientationLock" not in app_settings and "orientationLock" not in app_settings,
    "Game Rotation is a per-game dock shortcut, not a home-screen rotation control": "homeLandscape" not in switchboard and "StrataAppRotationShortcut" not in switchboard and "StrataSwitchboardGameRotation" in switchboard and 'dockAction("Game Rotation"' in switchboard,
    "ZN performance HUD controls are removed": "ZNCompactPerformanceHUD" not in settings and "Compact Performance HUD" not in settings,
    "ZN NxNative guest HUD runs inside the imported game process": "ZNGuestHUDStart" in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and "ZNGuestInstallFrameCounter" in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and "ZNGuestUsedBytes" in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and "ZNGuestHUDEnabled" in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text(),
    "controller skin runtime is inert": "Controller skin rendering is disabled" in guest,
    "NxNative guest HUD removes fake Donated RAM and Measuring placeholder": 'Donated RAM' not in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'Measuring…' not in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'FPS = %@\\n  Available RAM' in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'label.numberOfLines = 2' in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text(),
    "legacy game rotation is reset to native": 'unsetenv("DM_ROTATION")' in guest and "applyAuto" in guest,
    "ZN Memory Overlay is a compact draggable three-row black-and-white HUD with touch-only hit testing": "StrataMemoryOverlay.shared.apply()" in settings and "StrataMemoryOverlay.shared.apply()" in launcher and "UIApplication.didBecomeActiveNotification" in launcher and all(label in overlay for label in ("FPS", "RAM Limit", "Available", "DragGesture", "coordinateSpace: .global", "Color.black.opacity(0.90)", "foregroundStyle(Color.white)", "CGRect(x: x, y: y, width: 174, height: 86).contains(point)", "super.hitTest(point, with: event) ?? rootViewController?.view")) and 'metric("Donor"' not in overlay,
    "real controller engine settings remain available": "ZN Real Controller Engine" in settings and "Bluetooth Auto-Hide" in settings,
    "iPhone and iPad permit per-game portrait and landscape rotation while home stays locked": all(x in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations"] for x in ("UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight")) and all(x in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations~ipad"] for x in ("UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight")) and "LiveBoardOrientationLock(mask: .landscape)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text(),
    "artwork thumbnail decoding remains bounded": "thumbnail ? 192" in artwork and "thumbnailCache.totalCostLimit" in artwork,
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + name)
if failed:
    raise SystemExit(f"{len(failed)} regression check(s) failed")
print(f"PASS: all {len(checks)} Nintendo-style home and feature-removal checks.")
