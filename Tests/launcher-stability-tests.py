#!/usr/bin/env python3
"""Static regression checks for launcher artwork and layout identity rules."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
store = (ROOT / "LiveContainerSwiftUI/Views/LiveBoardArtworkStore.swift").read_text()
switchboard = (ROOT / "LiveContainerSwiftUI/Views/StrataSwitchboard.swift").read_text()
icons = (ROOT / "LiveContainerSwiftUI/Views/LiveBoardIconStore.swift").read_text()
built_in_skins = (ROOT / "LiveContainerSwiftUI/Views/StrataNxBuiltInSkins.swift").read_text()
guest_controls = (ROOT / "LiveContainer/StrataGuestControls.m").read_text()
settings = (ROOT / "LiveContainerSwiftUI/Views/StrataSettingsApp.swift").read_text()
memory_overlay = (ROOT / "LiveContainerSwiftUI/Views/StrataMemoryOverlay.swift").read_text()
memory_store = (ROOT / "LiveContainerSwiftUI/Views/LiveBoardArtworkStore.swift").read_text()
memory_process = (ROOT / "LiveContainer/StrataProcessMemory.m").read_text()
memory_process_header = (ROOT / "LiveContainer/StrataProcessMemory.h").read_text()
guest_memory = (ROOT / "LiveProcess/StrataGuestMemory.m").read_text()
bootstrap = (ROOT / "LiveContainer/LCBootstrap.m").read_text()

theme_ids = re.findall(r'\.init\(id: "([^"]+)"', built_in_skins)
project = (ROOT / "LiveContainer.xcodeproj/project.pbxproj").read_text()

checks = {
    "thumbnail cache is independent": "private let thumbnailCache = NSCache<NSString, UIImage>()" in store,
    "thumbnail decode is bounded": "thumbnail ? 192" in store,
    "thumbnail budget is bounded": "thumbnailCache.totalCostLimit = lowMemory ? 512 * 1024 : 2 * 1024 * 1024" in store,
    "thumbnail cache is trimmed": "thumbnailCache.removeAllObjects()" in store,
    "cover retains the previous decoded image": "loaded ?? lastReady" in switchboard,
    "mapped artwork avoids icon flash": "store.hasArtwork(for: key, kind: .cover, mode: \"switchboard\", thumbnail: thumbnail, shelf: shelf)" in switchboard,
    "switchboard reconciles selection after appearance and filtering": "reconcileSelection(filtered.map(liveBoardAppKey))" in switchboard and ".onChange(of: filtered.map(liveBoardAppKey))" in switchboard,
    "library selection is preserved while still valid": "if !keys.contains(selectedKey)" in switchboard and "return filtered.first { liveBoardAppKey($0) == selectedKey } ?? filtered.first" in switchboard,
    "filter changes repair only invalid selections": ".onChange(of: filtered.map(liveBoardAppKey))" in switchboard,
    "app grid keeps stable slot and per-game identity": "ForEach(pageSlots, id: \.self) { slot in" in switchboard and "let key = liveBoardAppKey(app)" in switchboard and 'accessibilityIdentifier("switchboard.icon." + key)' in switchboard,
    "launcher work does not restart on a fixed timer": "DispatchQueue.main.asyncAfter" not in switchboard,
    "failed launches have an explicit recovery signal": "launchFailedNotification" in switchboard and "launchFailedNotification" in (ROOT / "LiveContainerSwiftUI/Views/AppList/LCAppListView.swift").read_text(),
    "custom app icon still takes precedence": icons.index("if let custom = LiveBoardAppCustomization.shared.image(app)") < icons.index("if let sideStore = app.appInfo as? BuiltInSideStoreAppInfo"),
    "SideStore uses its dedicated icon extraction": "sideStore.iconIsDarkIcon(dark)" in icons,
    "SideStore gets a stable builtin cache identity": "isBuiltInSideStore ? \"builtin:sidestore\"" in icons,
    "icon cache falls back when bundle path is unavailable": "bundlePath ?? app.bundleIdentifier" in icons,
    "Shelf long-press opens scrollable options": 'Button("Options…"' in switchboard and 'appOptionsApp = LiveBoardAppearanceSelection(app: app)' in switchboard and '.sheet(item: $appOptionsApp' in switchboard and 'Form {' in switchboard and 'appOptions(selection.app' in switchboard,
    "Skin Collection and Skin Studio are removed": "Skin Collections" not in settings and "Strata Custom Skin Studio" not in settings and "customskin" not in settings and not (ROOT / "LiveContainerSwiftUI/Views/StrataCustomSkinStudio.swift").exists(),
    "Built-in skin page follows the requested section order": settings.index('Toggle("Enable NxNative Skin"') < settings.index('Text("Game Display")') < settings.index('Section("Landscape Preview")') < settings.index('Text("Built-in Skin")'),
    "Built-in skin grid shows all supported themes": 'LazyVGrid(columns: themeGridColumns' in settings and 'Image(uiImage: image)' in settings and 'ForEach(availableSkins)' in settings and 'static let all: [StrataNxBuiltInSkin]' in built_in_skins and len(theme_ids) == 26,
    "Custom Skin Main templates exist": all((ROOT / path).is_file() for path in (
        "LiveContainerSwiftUI/Assets.xcassets/MainLandscape.imageset/MainLandscape.jpg",
        "LiveContainerSwiftUI/Assets.xcassets/MainPortrait.imageset/MainPortrait.jpg",
        "LiveContainerSwiftUI/Assets.xcassets/ZeldaClassicEdition.imageset/ZeldaClassicEdition.jpg",
    )),
    "Custom skin layers persist in the shared app group": '"ZNCustomSkinMainLayersV1"' in (ROOT / "LiveContainer/StrataGuestControls.m").read_text(),
    "Guest skin renderer draws saved custom layers": '"ZNCustomSkinMainLayersV1"' in guest_controls and "drawCustomSkinLayersPortrait" in guest_controls,
    "26 original landscape game themes are offered": len(theme_ids) == 26 and len(set(theme_ids)) == 26,
    "portrait picker and previews are removed": "Section(\"Portrait & Landscape\")" not in settings and "Picker(\"Orientation\"" not in settings and "landscape: false" not in settings,
    "portrait theme artwork is not packaged": not list((ROOT / "Resources/NxThemeArtwork").glob("*-portrait.jpg")),
    "shared framework packages the artwork folder":
        "path = Resources/NxThemeArtwork" in project
        and "NxThemeArtwork in Resources" in project.split("E1292BD42DCA3B660065E12D /* Resources */ = {", 1)[1].split("runOnlyForDeploymentPostprocessing", 1)[0],
    "picker and gameplay use the same source with bounded picker decoding":
        'StrataNxSkinPreviewImageForTheme(!landscape, dark, layout, theme.id)' in settings
        and 'StrataNxLoadThemeArtwork(identifier, portrait, YES, NO, NO)' in guest_controls
        and 'StrataNxLoadThemeArtwork(self.themeIdentifier, portrait, NO, lowMemory, NO)' in guest_controls
        and 'kCGImageSourceThumbnailMaxPixelSize: (thumbnail ? @640' in guest_controls,
    "theme colors are shared with the guest renderer": set(re.findall(r'\.init\(id: "([^"]+)"', built_in_skins)).issubset(set(re.findall(r'@"([^"]+)": @\[@', guest_controls))),
    "original landscape theme artwork is rendered as a complete shell": "ZNGameWorldArtworkKey" in guest_controls and "complete shell artwork" in guest_controls,
    "landscape controller layout preserves diamond and requested stick order": "StrataArtOriginalFaceCentre(landscape, b)" in guest_controls and "CGPointMake(0.1590, 0.3620)" in guest_controls and "CGPointMake(0.1590, 0.6161)" in guest_controls and "StrataArtOriginalRightStickCentre(landscape)" in guest_controls,
    "ABXY textures keep their individual colors in the sprite cache": 'NSString *variant=kind==StrataArtFace ? label : @"";' in (ROOT / "LiveContainer/ZNRealControllerSprites.h").read_text(),
    "Pearl Light and AMOLED Dark finishes remain selectable": 'skinChoices([("Pearl Light", "pearl"), ("AMOLED Dark", "amoled")], selection: $style)' in settings and 'self.buttonDark = [[defaults stringForKey:StrataNxSkinStyleKey] isEqualToString:@"amoled"]' in guest_controls,
    "controller presses glow and depress then release": all(key in guest_controls for key in ("zn.press.glow", "zn.press.down", "zn.press.lift")),
    "only Classic and Wide display layouts are offered": '("Classic", "classic")' in settings and '("Wide", "wide")' in settings and '("Full Screen", "full")' not in settings and '"StrataNxDisplayLayout"' in settings,
    "Switchboard is the only home presentation": 'presentation = "Switchboard"' in switchboard and 'if presentation != "Switchboard" { presentation = "Switchboard" }' in switchboard,
    "memory co-location is derived from Host PID versus current Guest PID":
        "validHostPID.intValue == pid" in memory_process
        and '"coLocated": @(guestSharesHostProcess)' in memory_process
        and "guestSharesProcess" not in memory_process,
    "guestExtension records its own helper PID and receives the Host PID":
        '@"guestExtension", hostPID, @(getpid())' in guest_memory,
    "inProcess records the Host PID as the current process":
        '@"inProcess", @(getpid()), nil' in bootstrap,
    "memory diagnostics API cannot be forced into a wrong co-location mode":
        "BOOL guestSharesProcess" not in memory_process_header,
    "memory overlay reports footprint instead of a fabricated limit": "sample.limit" not in memory_overlay and "used" in memory_overlay,
    "memory overlay is exactly three honest rows": all(token in memory_overlay for token in (
        'Text("FPS: —")', 'Text("RAM: "', 'Text("Donate RAM: —")'
    )) and "System Headroom" not in memory_overlay and "Donate RAM: —" in memory_overlay,
    "memory overlay pressure colors match 256 MB and 768 MB thresholds":
        "256 * 1024 * 1024" in memory_overlay and "768 * 1024 * 1024" in memory_overlay,
    "launcher uses one shared 256 MB / 768 MB pressure policy":
        "criticalBytes: UInt64 = 256 * 1024 * 1024" in memory_store
        and "warningBytes: UInt64 = 768 * 1024 * 1024" in memory_store,
    "runtime pressure refresh is transition-based":
        "lastAppliedPressureLevel" in memory_store and "guard level != lastAppliedPressureLevel else { return }" in memory_store,
    "memory warnings immediately trim transient artwork":
        "UIApplication.didReceiveMemoryWarningNotification" in memory_store
        and "self.trimTransientImages(pause: false)" in memory_store,
    "background pauses artwork decode and foreground resumes it":
        "UIApplication.didEnterBackgroundNotification" in memory_store
        and "self?.trimTransientImages(pause: true)" in memory_store
        and "UIApplication.willEnterForegroundNotification" in memory_store
        and "self.resumeDecoding()" in memory_store,
    "thermal changes re-evaluate adaptive memory pressure":
        "ProcessInfo.thermalStateDidChangeNotification" in memory_store
        and "self.lastAppliedPressureLevel = nil" in memory_store,
    "low-power changes re-evaluate artwork decode concurrency":
        "NSProcessInfoPowerStateDidChange" in memory_store
        and "self.startPendingDecodes()" in memory_store,
    "pressure trims only transient launcher artwork caches":
        "trimTransientImages(pause: false)" in memory_store and "cache.removeAllObjects()" in memory_store
        and "thumbnailCache.removeAllObjects()" in memory_store and "shelfCache.removeAllObjects()" in memory_store,
    "pressure limits decode queue and concurrency":
        "constrained ? 8 : 24" in memory_store and "constrained || thermal == .serious || thermal == .critical" in memory_store,
    "Switchboard polls pressure only while foreground and idle":
        "Timer.publish(every: 5" in switchboard and "guard visible && phase == .active && !busy" in switchboard
        and "artwork.refreshMemoryPressure()" in switchboard,
    "guest adaptive skin starts downsampling at warning headroom":
        "available < 768ULL * 1024 * 1024" in guest_controls
        and '"ZNAdaptiveSkinMemoryV1"' in guest_controls,
    "balanced and stable profiles can adapt cosmetic skin memory":
        '[profile isEqualToString:@"stable"]' in guest_controls
        and '[profile isEqualToString:@"balanced"]' in guest_controls,
    "memory warning refreshes only cosmetic artwork without changing game render scale":
        "UIApplicationDidReceiveMemoryWarningNotification" in guest_controls
        and "self.activeArtwork = nil;" in guest_controls
        and "StrataNxTrimSkinPreviewCache();" in guest_controls,
    "skin preview cache has a bounded budget":
        "previewCache.countLimit = 8" in guest_controls
        and "previewCache.totalCostLimit = 2 * 1024 * 1024" in guest_controls
        and "previewCache.countLimit = constrained ? 4 : 8" in guest_controls
        and "if (result && !constrained)" in guest_controls,
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + name)
if failed:
    raise SystemExit(1)
