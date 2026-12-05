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

checks = {
    "Home screen remains landscape-locked without a rotation setting": "LiveBoardOrientationLock(mask: .landscape)" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoardHomeScreen.swift").read_text() and "homeLandscape" not in switchboard and "Game Rotation" not in switchboard,
    "About ZN is available from Settings": 'Entry(id: "about", title: "About ZN"' in settings,
    "Nintendo-style horizontal game shelf exists": 'accessibilityIdentifier("switchboard.gameShelf")' in switchboard and "ScrollView(.horizontal" in switchboard,
    "game icon opens compact App Controls with a separate compact Settings sheet": "appOptionsApp = LiveBoardAppearanceSelection(app: app)" in library_content and ".sheet(item: $appOptionsApp" in switchboard and "appOptionsSheet(selection)" in switchboard and "appSettingsApp = LiveBoardAppearanceSelection(app: app)" in switchboard and "LCAppSettingsView(model: selection.app)" in switchboard and "presentationDetents([.medium, .large])" in switchboard,
    "bottom dock exposes functional Frame Gen, per-app JIT, Game Mode and RAM Donor toggles": 'dockAction(frameGenEnabled ? "Frame Gen On" : "Frame Gen Off"' in switchboard and 'builtInJITEnabled ? "JIT On" : "JIT Off"' in switchboard and 'dockAction("Game Mode"' in switchboard and 'dockAction(ramDonorEnabled ? "RAM Donor On" : "RAM Donor Off"' in switchboard and "app.uiIsJITNeeded = true" in switchboard and "app.uiIsJITNeeded = false" in switchboard and "toggleFrameGeneration()" in switchboard and "ramDonorEnabled.toggle()" in switchboard,
    "Switchboard game icons are doubled from the previous shelf size": "let iconSide = min(296, max(208, width * 0.48))" in library_content,
    "dark Nintendo-style home has a persistent theme toggle": "darkMode.toggle()" in switchboard and 'StrataSwitchboardAMOLEDDark' in switchboard and "private let darkMode = true" not in switchboard,
    "Frame Generation dock toggle writes the same per-app preference as its settings screen": 'StrataFrameGenApps' in switchboard and 'entry["mode"] = frameGenEnabled ? "off" : "2x"' in switchboard and 'StrataFrameGenApps' in (ROOT / "LiveContainerSwiftUI/Views/StrataFrameGenSettings.swift").read_text(),
    "RAM Donor dock toggle uses the Host scene preference": 'ZN_RAM_DONOR_ENABLED' in switchboard and 'ramDonorEnabled.toggle()' in switchboard and 'boolForKey:@"ZN_RAM_DONOR_ENABLED"' in (ROOT / "MultitaskSupport/AppSceneViewController.m").read_text(),
    "retired ZN Launcher tile and callback are absent": "launcherKey" not in switchboard and "ZN’s Launcher" not in switchboard and "openZNLauncher" not in switchboard,
    "skin settings are removed": "StrataNxSkinSettings" not in settings and "portraitskin" not in settings and "StrataNxSkinEnabled" not in settings,
    "custom skin and adaptive skin memory settings are removed": "ZNAdaptiveSkinMemoryV1" not in settings and "ZNSkinMemoryModeV1" not in settings and "RAM Optimization" not in settings,
    "per-game orientation setting is removed": "uiOrientationLock" not in app_settings and "orientationLock" not in app_settings,
    "home rotation and game rotation controls are removed": "homeLandscape" not in switchboard and "StrataAppRotationShortcut" not in switchboard and "Game Rotation" not in switchboard,
    "ZN performance HUD controls are removed": "ZNCompactPerformanceHUD" not in settings and "Compact Performance HUD" not in settings,
    "ZN HUD runtime injection is removed": "ZNInstallStandaloneHUD" not in guest and "ZNLayoutCompactPerformanceHUD" not in guest,
    "controller skin runtime is inert": "Controller skin rendering is disabled" in guest,
    "legacy game rotation is reset to native": 'unsetenv("DM_ROTATION")' in guest and "applyAuto" in guest,
    "ZN Memory Overlay has draggable four-metric black-and-white HUD": "StrataMemoryOverlay.shared.apply()" in settings and "StrataMemoryOverlay.shared.apply()" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoard.swift").read_text() and "UIApplication.didBecomeActiveNotification" in (ROOT / "LiveContainerSwiftUI/Views/LiveBoard.swift").read_text() and all(label in (ROOT / "LiveContainerSwiftUI/Views/StrataMemoryOverlay.swift").read_text() for label in ("FPS", "Used RAM", "Free RAM", "Donate RAM", "DragGesture", "Color.black.opacity(0.90)", "foregroundStyle(Color.white)")),
    "real controller engine settings remain available": "ZN Real Controller Engine" in settings and "Bluetooth Auto-Hide" in settings,
    "iPhone and iPad supported orientations are landscape-only": all(x not in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations"] for x in ("UIInterfaceOrientationPortrait",)) and all(x not in __import__("plistlib").loads((ROOT / "LiveContainer/Info.plist").read_bytes())["UISupportedInterfaceOrientations~ipad"] for x in ("UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown")),
    "artwork thumbnail decoding remains bounded": "thumbnail ? 192" in artwork and "thumbnailCache.totalCostLimit" in artwork,
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + name)
if failed:
    raise SystemExit(f"{len(failed)} regression check(s) failed")
print(f"PASS: all {len(checks)} Nintendo-style home and feature-removal checks.")
