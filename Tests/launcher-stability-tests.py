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
    "Home rotation button stays upright and changes only the home layout": 'Image(systemName: "arrow.triangle.2.circlepath")' in switchboard and '.rotationEffect(.degrees(homeOrientation' not in switchboard,
    "Home rotation toggles Portrait and Landscape; Portrait uses a 3-column app grid": 'LiveBoardOrientationLock(mask: homeOrientation == "portrait" ? .portrait : .landscape)' in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text() and '@AppStorage("ZNHomeOrientation"' in switchboard and 'switchboard.toggle.homeRotation' in switchboard and 'LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)' in switchboard and 'switchboard.portraitGrid' in switchboard and "StrataSwitchboardGameRotation" in switchboard and 'Picker("Orientation"' in switchboard,
    "About ZN is available from Settings": 'Entry(id: "about", title: "About ZN"' in settings,
    "Nintendo-style horizontal game shelf exists": 'accessibilityIdentifier("switchboard.gameShelf")' in switchboard and "ScrollView(.horizontal" in switchboard,
    "single tap selects, long press opens App Controls beside the icon, and Play launches": "LongPressGesture(minimumDuration: 0.48)" in library_content and ".exclusively(before: TapGesture())" in library_content and "case .first:" in library_content and "appOptionsApp = LiveBoardAppearanceSelection(app: app)" in library_content and "case .second:" in library_content and "selectedKey = key" in library_content and "activate(app)" not in library_content and 'accessibilityIdentifier("switchboard.play")' in switchboard and "playHaptic(.medium)" in switchboard and ".popover(isPresented:" in library_content and "appOptionsSheet(LiveBoardAppearanceSelection(app: app))" in library_content and '.navigationTitle("App Controls")' in app_options_sheet and "closeAppOptions(then: action)" in app_options_sheet,
    "Home removes every shortcut and shows one centered monochrome Play button": "dockAction(" not in switchboard and 'Text("Play")' in switchboard and 'accessibilityIdentifier("switchboard.play")' in switchboard and '.foregroundStyle(background)' in switchboard and '.background(foreground, in: Capsule())' in switchboard,
    "Switchboard shelf displays assigned game covers and App Controls popover opens on the right": "LiveBoardCoverImage(store: artwork, key: key, app: app, darkMode: darkMode)" in library_content and "arrowEdge: .leading" in library_content,
    "Switchboard game icons use the reduced shelf size": "let iconSide = portrait ? min(88, max(64, (width - 42) / 3)) : min(148, max(104, width * 0.24))" in library_content,
    "dark Nintendo-style home has a persistent theme toggle": "darkMode.toggle()" in switchboard and 'StrataSwitchboardAMOLEDDark' in switchboard and "private let darkMode = true" not in switchboard,
    "Frame Generation dock toggle writes the same per-app preference as its settings screen": 'StrataFrameGenApps' in switchboard and 'entry["mode"] = frameGenEnabled ? "off" : "2x"' in switchboard and 'StrataFrameGenApps' in (ROOT / "LiveContainerSwiftUI/Views/StrataFrameGenSettings.swift").read_text(),
    "RAM Donor guest preference remains connected without a home dock shortcut": 'ZN_RAM_DONOR_APPS' in switchboard and 'dictionaryForKey:@"ZN_RAM_DONOR_APPS"' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and 'donorApps[_bundleId]' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text(),
    "RAM Donor Host endpoint, LiveProcess bootstrap, and NxNative v1 XPC contract stay aligned": "NSXPCListener anonymousListener" in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and 'userInfo[@"znRAMDonorEndpoint"] = self.znRAMDonorListener.endpoint' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text() and "ZNLiveProcessDonorBootstrap" in (ROOT / "LiveProcess/main.m").read_text() and "copyBootstrap" in (ROOT / "LiveProcess/main.m").read_text() and '@\"endpoint\":endpoint' in (ROOT / "LiveProcess/main.m").read_text() and '@\"group\":group' in (ROOT / "LiveProcess/main.m").read_text() and '@\"guest\":guest' in (ROOT / "LiveProcess/main.m").read_text() and "ZNDonorGuestBridgeV1" in (ROOT / "LiveProcess/StrataRAMDonorTest.h").read_text() and all(selector in (ROOT / "LiveProcess/StrataRAMDonorTest.h").read_text() for selector in ("openDonorSessionForGuestBundleID", "requestDonorRegionForSession", "confirmDonorRegionMappedForSession", "releaseDonorRegionForSession", "closeDonorSession")) and '@"Library/StrataDonor/Regions"' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text(),
    "retired ZN Launcher tile and callback are absent": "launcherKey" not in switchboard and "ZN’s Launcher" not in switchboard and "openZNLauncher" not in switchboard,
    "skin settings are removed": "StrataNxSkinSettings" not in settings and "portraitskin" not in settings and "StrataNxSkinEnabled" not in settings,
    "custom skin and adaptive skin memory settings are removed": "ZNAdaptiveSkinMemoryV1" not in settings and "ZNSkinMemoryModeV1" not in settings and "RAM Optimization" not in settings,
    "per-game orientation setting is removed": "uiOrientationLock" not in app_settings and "orientationLock" not in app_settings,
    "Game Rotation remains an App Controls per-app setting, not a home shortcut": "homeLandscape" not in switchboard and "StrataAppRotationShortcut" not in switchboard and "StrataSwitchboardGameRotation" in switchboard and 'Picker("Orientation"' in switchboard and "dockAction(" not in switchboard,
    "ZN performance HUD controls are removed": "ZNCompactPerformanceHUD" not in settings and "Compact Performance HUD" not in settings,
    "ZN guest HUD is disabled and never installed into imported games": "dispatch_async(dispatch_get_main_queue(), ^{ ZNGuestHUDStart(); });" not in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text(),
    "controller skin runtime is inert": "Controller skin rendering is disabled" in guest,
    "NxNative guest HUD removes fake Donated RAM and Measuring placeholder": 'Donated RAM' not in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'Measuring…' not in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'FPS = %@\\n  Available RAM' in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text() and 'label.numberOfLines = 2' in (ROOT / "TweakLoader/UIKit+GuestHooks.m").read_text(),
    "legacy game rotation is reset to native": 'unsetenv("DM_ROTATION")' in guest and "applyAuto" in guest,
    "Floating memory overlay is no longer attached to any scene": "StrataMemoryOverlay.shared.apply()" not in settings and "StrataMemoryOverlay.shared.apply()" not in launcher,
    "real controller engine settings remain available": "ZN Real Controller Engine" in settings and "Bluetooth Auto-Hide" in settings,
    "iPhone and iPad permit portrait and landscape rotation for the home and guest apps": all(x in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations"] for x in ("UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight")) and all(x in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations~ipad"] for x in ("UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight")) and 'LiveBoardOrientationLock(mask: homeOrientation == "portrait" ? .portrait : .landscape)' in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text(),
    "artwork thumbnail decoding remains bounded": "thumbnail ? 192" in artwork and "thumbnailCache.totalCostLimit" in artwork,
    "SteamGridDB returns all cover artwork instead of truncating after twenty": "return envelope.data" in (ROOT / "LiveContainerSwiftUI/Views/SteamGridDBArtwork.swift").read_text() and "prefix(20)" not in (ROOT / "LiveContainerSwiftUI/Views/SteamGridDBArtwork.swift").read_text() and "LazyVGrid" in (ROOT / "LiveContainerSwiftUI/Views/SteamGridDBArtwork.swift").read_text(),
    "Choose Cover Artwork dismisses its picker and has a data fallback": "picker.dismiss(animated: true)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text() and "loadDataRepresentation(forTypeIdentifier: UTType.image.identifier)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text(),
    "App Control categories are All, Game, App and legacy Ports/Tools are migrated": 'ForEach(["Game", "App"]' in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardModeLibrary.swift").read_text() and 'case "game", "games", "port", "ports": assignments[key] = "Game"' in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardModeLibrary.swift").read_text() and 'case "app", "apps", "tool", "tools": assignments[key] = "App"' in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardModeLibrary.swift").read_text(),
    "Switchboard uses haptic feedback for app icon and Play interactions": "UIImpactFeedbackGenerator" in switchboard and "playHaptic(.light)" in switchboard and "playHaptic(.medium)" in switchboard,
    "ZN HUD controls and settings entry are removed": "StrataHUDSettingsView" not in settings and "ZN HUD" not in settings and "hudSetup" not in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text() and "home.top.znHUD" not in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text(),
    "Liquid Glass is applied to Play and App Controls": ".liveBoardGlass(radius: 27)" in switchboard and ".liveBoardGlass(radius: 26)" in switchboard and "glassEffect(.clear.interactive(interactive), in: shape)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text(),
    "Dark app icon variants are removed from both icon catalogs": '"value" : "dark"' not in (ROOT / "Resources/Assets.xcassets/AppIcon.appiconset/Contents.json").read_text() and '"value" : "dark"' not in (ROOT / "Resources/Assets.xcassets/AppIconGrey.appiconset/Contents.json").read_text(),
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + name)
if failed:
    raise SystemExit(f"{len(failed)} regression check(s) failed")
print(f"PASS: all {len(checks)} Nintendo-style home and feature-removal checks.")
