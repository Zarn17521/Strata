import SwiftUI
import UniformTypeIdentifiers

/// ZN release version, read from Info.plist. Retain internal build metadata for compatibility.
enum StrataVersion {
    static var marketing: String { Bundle.main.object(forInfoDictionaryKey: "StrataMarketingVersion") as? String ?? "0.1.0" }
    static var revision: Int? { (Bundle.main.object(forInfoDictionaryKey: "StrataRevision") as? NSNumber)?.intValue }
    static var channel: String? { Bundle.main.object(forInfoDictionaryKey: "StrataBuildChannel") as? String }
    static var display: String { marketing }
    static var full: String { "ZN " + display + (channel.map { " · " + $0 } ?? "") }
}

extension Notification.Name {
    /// Any interface posts this to open the Settings app.
    static let strataOpenSettings = Notification.Name("StrataOpenSettings")
    /// Settings posts this to show the app-management list.
    static let strataOpenAppManagement = Notification.Name("StrataOpenAppManagement")
}

/// One place for Strata settings: search and grouped sections that open
/// the existing settings screens, without an intermediate Interface page.
struct StrataSettingsApp: View {
    let close: () -> Void
    var initialDestination: String? = nil
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var query = ""
    @State private var errorInfo: String?
    @AppStorage("LiveBoardConsoleSounds", store: LCUtils.appGroupUserDefault) private var sounds = true
    @AppStorage("StrataResumeAfterSystemClose", store: LCUtils.appGroupUserDefault) private var resumeAfterSystemClose = false
    @AppStorage("StrataKeepGuestAlive", store: LCUtils.appGroupUserDefault) private var keepGuestAlive = false
    @AppStorage("StrataSeamlessSwitching", store: LCUtils.appGroupUserDefault) private var seamlessSwitching = true
    @AppStorage("ZNBetaLowMemory", store: LCUtils.appGroupUserDefault) private var lowMemory = false
    @AppStorage(StrataMemoryOverlay.key, store: LCUtils.appGroupUserDefault) private var memoryOverlay = false
    @AppStorage("StrataLanguage", store: LCUtils.appGroupUserDefault) private var strataLanguage = "en"

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let tint: Color
        let section: String
        let keywords: String
        let destination: () -> AnyView
    }

    private var allApps: [LCAppModel] { sharedModel.apps + sharedModel.hiddenApps }

    private var entries: [Entry] {
        [
            Entry(id: "jit", title: "JIT", symbol: "bolt.fill", tint: .yellow, section: "Performance", keywords: "jit enabler stikjit debugger script universal localdevvpn pairing") { AnyView(LiveBoardJITSetup()) },
            Entry(id: "memory", title: "Memory & Signing", symbol: "memorychip", tint: .green, section: "Performance", keywords: "ram memory limit bypass entitlement increased capability apple id") { AnyView(StrataMemorySettings()) },
            Entry(id: "gameoptimization", title: "Game Optimization", symbol: "speedometer", tint: .green, section: "Performance", keywords: "gaming profile ram cache cleanup thermal stable") { AnyView(ZNGameOptimizationSettings()) },
            Entry(id: "framegen", title: "Frame Generation", symbol: "square.3.layers.3d", tint: .purple, section: "System", keywords: "fps frame generation metal 120hz") { AnyView(StrataFrameGenSettings(apps: sharedModel.apps)) },
            Entry(id: "storage", title: "Storage", symbol: "internaldrive", tint: .gray, section: "Performance", keywords: "storage space size cache data") { AnyView(LCStorageManagementView()) },
            Entry(id: "recentgames", title: "Recently Played", symbol: "clock.arrow.circlepath", tint: .orange, section: "Interface", keywords: "recent played history last launched clear") { AnyView(LiveBoardRecentGamesSettings()) },
            Entry(id: "sounds", title: "Navigation Sounds", symbol: "speaker.wave.2.fill", tint: .pink, section: "Interface", keywords: "classic soft arcade selection confirm back preview sound effects") { AnyView(StrataNavigationSoundSettings()) },
            Entry(id: "realcontroller", title: "ZN Real Controller Engine", symbol: "gamecontroller.fill", tint: .blue, section: "Interface", keywords: "controller haptic mechanical click animation bluetooth touch neon") { AnyView(ZNRealControllerSettings()) },
            Entry(id: "steamgriddb", title: "SteamGridDB", symbol: "square.stack.3d.up", tint: .indigo, section: "Interface", keywords: "artwork covers backgrounds api key automatic search steam grid") { AnyView(StrataSteamGridDBKeySettings()) },

            Entry(id: "extensions", title: "App Extensions", symbol: "puzzlepiece.extension", tint: .teal, section: "Apps", keywords: "extensions share widgets plugins helper") { AnyView(StrataExtensionsView(apps: sharedModel.apps)) },
            Entry(id: "sources", title: "Sources", symbol: "books.vertical", tint: .orange, section: "Apps", keywords: "sources repositories install altstore") { AnyView(LCSourcesView()) },
            Entry(id: "tweaks", title: "Tweaks", symbol: "wrench.and.screwdriver", tint: .pink, section: "Apps", keywords: "tweaks dylib inject") { AnyView(LCTweaksView()) },
            Entry(id: "runtime", title: "Runtime Manager", symbol: "shippingbox.fill", tint: .brown, section: "System", keywords: "runtime guests files backups restore containers hostjit") { if #available(iOS 16.0, *) { return AnyView(runtimeCenter) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "refresh", title: "Refresh", symbol: "arrow.triangle.2.circlepath", tint: .cyan, section: "System", keywords: "refresh sidestore expiry certificate vpn shortcut automation") { AnyView(StrataAutoRefreshSettings()) },
            Entry(id: "identity", title: "Signing Identity", symbol: "signature", tint: .mint, section: "System", keywords: "signing identity certificate localsigner keychain") { if #available(iOS 16.0, *) { return AnyView(StrataIdentitySettings()) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "advanced", title: "Advanced Settings", symbol: "gearshape.2", tint: .gray, section: "System", keywords: "advanced livecontainer settings multitask jit enabler data management") { AnyView(LCSettingsView()) },
            Entry(id: "about", title: "About ZN", symbol: "info.circle", tint: .blue, section: "About", keywords: "about version credits github") { AnyView(StrataAboutView()) },
        ]
    }

    @available(iOS 16.0, *)
    private var runtimeCenter: some View {
        StrataRuntimeCenter(apps: allApps, launch: { app in Task { do {
            if app.uiIsLocked && !sharedModel.isHiddenAppUnlocked { guard try await LCUtils.authenticateUser() else { return } }
            try await app.runApp()
        } catch { errorInfo = error.localizedDescription } } }, manage: { _ in openManagement() })
    }

    private var matches: [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return entries }
        return entries.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.keywords.localizedCaseInsensitiveContains(text) || $0.section.localizedCaseInsensitiveContains(text) }
    }

    @State private var path: [String] = []

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: $path) {
                content.navigationDestination(for: String.self) { id in destination(id) }
            }
            .onAppear {
                if let initialDestination, path.isEmpty { path = [initialDestination] }
            }
            .environment(\.locale, Locale(identifier: strataLanguage))
        } else {
            NavigationView { content }
                .navigationViewStyle(.stack)
                .environment(\.locale, Locale(identifier: strataLanguage))
        }
    }

    private var content: some View {
        List {
            Section("Language") {
                Picker("Language", selection: $strataLanguage) {
                    Text("English").tag("en")
                    Text("မြန်မာ").tag("my")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.language")
            }
            Section {
                HStack(spacing: 14) {
                    StrataSettingsIcon.image.resizable().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ZN").font(.title2.weight(.semibold))
                        Text(StrataVersion.display + (StrataVersion.channel.map { " · " + $0 } ?? "")).font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.version")
                    }
                }.padding(.vertical, 4)
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("Search settings", text: $query).autocapitalization(.none).disableAutocorrection(true).submitLabel(.search).accessibilityIdentifier("settings.search") }
            }
            if query.isEmpty { mainSections } else {
                Section("Results") {
                    ForEach(matches) { entry in link(entry.id) }
                    if matches.isEmpty { Text("No settings match “\(query)”.").foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Settings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { close() }.accessibilityIdentifier("settings.done") } }
        .alert("Launch", isPresented: Binding(get: { errorInfo != nil }, set: { if !$0 { errorInfo = nil } })) { Button("OK") { errorInfo = nil } } message: { Text(errorInfo ?? "") }
    }

    @ViewBuilder private var mainSections: some View {
        Section {
            link("sounds")
            link("steamgriddb")
            link("recentgames")
        } header: {
            Text("Interface")
        } footer: {
            Text("Navigation Sounds and ZN Real Controller Engine customize the library and controller experience.")
        }
        Section("Apps") {
            actionRow("Manage Apps", symbol: "square.stack.3d.up", tint: .blue, id: "settings.manage") { openManagement() }
            link("extensions"); link("sources"); link("tweaks")
        }
        Section {
            Toggle(isOn: $keepGuestAlive) { row("Keep running app alive", symbol: "moon.zzz.fill", tint: .teal) }
            Toggle(isOn: $seamlessSwitching) { row("Seamless app switching", symbol: "rectangle.stack.fill", tint: .indigo) }
            Toggle(isOn: $resumeAfterSystemClose) { row("Reopen app after iOS closes it", symbol: "arrow.uturn.backward.circle.fill", tint: .green) }
        } header: { Text("Multitasking") } footer: { Text("Keep alive plays silent audio while you're in another app so the game isn't suspended. Uses more battery. Seamless switching returns to a running app where you left it instead of restarting it. Turn off for apps that misbehave; HostJIT, Classic Mode and Request Game Mode always run inside Strata.") }
        Section {
            link("jit"); link("memory")
            Toggle(isOn: Binding(get: { memoryOverlay }, set: { memoryOverlay = $0; StrataMemoryOverlay.shared.apply() })) { row("Memory overlay", symbol: "gauge.with.needle", tint: .green) }
            link("gameoptimization"); link("storage")
        } header: { Text("Performance") } footer: { Text("Low Memory Mode reduces artwork memory. The Memory Overlay shows usage, limits and peaks for each process.") }
        Section("System") { link("runtime"); link("refresh"); link("identity"); link("framegen"); link("advanced") }
        Section("About") {
            link("about")
            valueRow("Version", StrataVersion.full)
            valueRow("Runtime", "LiveContainer nightly 9d6ea09")
        }
    }

    @ViewBuilder private func destination(_ id: String) -> some View {
        if let entry = entries.first(where: { $0.id == id }) { entry.destination().navigationTitle(Text(LocalizedStringKey(entry.title))) }
    }
    private func open(_ id: String) { path.append(id) }

    private func openManagement() {
        close()
        NotificationCenter.default.post(name: .strataOpenAppManagement, object: nil)
    }
    @ViewBuilder private func link(_ id: String) -> some View {
        if let entry = entries.first(where: { $0.id == id }) {
            if #available(iOS 16.0, *) {
                actionRow(entry.title, symbol: entry.symbol, tint: entry.tint, id: "settings.row." + id, chevron: true) { open(id) }
            } else {
                NavigationLink { entry.destination().navigationTitle(Text(LocalizedStringKey(entry.title))) } label: { row(entry.title, symbol: entry.symbol, tint: entry.tint) }
                    .accessibilityIdentifier("settings.row." + id)
            }
        }
    }
    /// A full-width row that looks like a settings cell (no blue link text).
    private func actionRow(_ title: String, symbol: String, tint: Color, id: String, chevron: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                row(title, symbol: symbol, tint: tint)
                Spacer(minLength: 8)
                if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
    private func valueRow(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(minLength: 12); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
    private func row(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 29, height: 29).background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(LocalizedStringKey(title)).foregroundStyle(.primary)
        }
    }
}

/// Three short system-sound cues. Samples are generated on demand and released after preview.
private struct StrataNavigationSoundSettings: View {
    @AppStorage("ZNBetaSoundStyle", store: LCUtils.appGroupUserDefault) private var style = "classic"
    @AppStorage("LiveBoardConsoleSounds", store: LCUtils.appGroupUserDefault) private var enabled = true
    @StateObject private var audio = LiveBoardNavigationAudio()
    var body: some View {
        Form {
            Section("Style") {
                Picker("Sound style", selection: $style) {
                    Text("Classic").tag("classic")
                    Text("Soft").tag("soft")
                    Text("Arcade").tag("arcade")
                }.pickerStyle(.segmented)
                Button { audio.play(.selection, preview: true) } label: { Label("Preview style", systemImage: "play.circle") }
            }
            Section("Preview cues") {
                Button { audio.play(.selection, preview: true) } label: { Label("Selection", systemImage: "arrow.up.arrow.down") }
                Button { audio.play(.confirm, preview: true) } label: { Label("Confirmation", systemImage: "checkmark.circle") }
                Button { audio.play(.back, preview: true) } label: { Label("Back", systemImage: "arrow.uturn.backward.circle") }
            }
            Section { Toggle("Navigation sounds", isOn: $enabled) }
            Section { Text("Sound effects are generated only when previewed or used. Navigation sounds remain available in Low Memory Mode when sufficient memory is available. Serious or critical thermal pressure suppresses playback; audio objects are released when this screen closes or a game launches.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Navigation Sounds")
        .onChange(of: style) { _ in audio.stop() }
        .onDisappear { audio.stop() }
    }
}

/// Gear icon shared by the Settings header and the built-in Settings app tile.
enum StrataSettingsIcon {
    static let uiImage: UIImage = {
        let size = CGSize(width: 180, height: 180)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = [UIColor(white: 0.58, alpha: 1).cgColor, UIColor(white: 0.36, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            let config = UIImage.SymbolConfiguration(pointSize: 112, weight: .regular)
            if let gear = UIImage(systemName: "gearshape.fill", withConfiguration: config)?.withTintColor(UIColor(white: 0.93, alpha: 1), renderingMode: .alwaysOriginal) {
                gear.draw(in: CGRect(x: (size.width - gear.size.width) / 2, y: (size.height - gear.size.height) / 2, width: gear.size.width, height: gear.size.height))
            }
        }
    }()
    static var image: Image { Image(uiImage: uiImage) }
}

/// Settings as an app in every interface. It reuses the iPhone-app entry type, which already skips
/// guest-only launch options (JIT, Game Mode, Multitask); launching it opens the Settings app.
final class StrataSettingsAppInfo: StrataPhoneAppInfo {
    override func iconIsDarkIcon(_ isDarkIcon: Bool) -> UIImage! { StrataSettingsIcon.uiImage }
}

@MainActor enum StrataBuiltInSettings {
    static let entryID = UUID(uuidString: "5E771465-5E77-4465-8000-5E7714655E77")!
    static let model: LCAppModel? = {
        let folder = LCPath.docPath.appendingPathComponent("Strata3/LauncherEntries/settings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "com.strata.builtin.settings", "CFBundleDisplayName": "Settings", "CFBundleName": "Settings", "CFBundleShortVersionString": StrataVersion.marketing, "CFBundleExecutable": "Settings"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: folder.appendingPathComponent("Info.plist"), options: .atomic)
            let entry = StrataPhoneAppEntry(id: entryID, name: "Settings", target: "", shortcut: false)
            return LCAppModel(appInfo: StrataSettingsAppInfo(entry: entry, path: folder.path))
        } catch { return nil }
    }()
}

 
// Guest settings are read once when the NxNative skin is installed.
struct ZNRealControllerSettings: View {
    @AppStorage("ZNRealAnimate", store: LCUtils.appGroupUserDefault) private var animate = true
    @AppStorage("ZNRealHaptic", store: LCUtils.appGroupUserDefault) private var haptic = false
    @AppStorage("ZNRealSound", store: LCUtils.appGroupUserDefault) private var sound = false
    @AppStorage("ZNRealReleaseSound", store: LCUtils.appGroupUserDefault) private var releaseSound = false
    @AppStorage("ZNRealAutoHide", store: LCUtils.appGroupUserDefault) private var autoHide = true
    @AppStorage("ZNRealIntensity", store: LCUtils.appGroupUserDefault) private var intensity = 0.65
    @AppStorage("ZNRealVolume", store: LCUtils.appGroupUserDefault) private var volume = 0.25
    var body: some View {
        Form {
            Section {
                Toggle("Button Animation", isOn: $animate)
                Toggle("Haptic Feedback", isOn: $haptic)
                HStack { Text("Haptic Intensity"); Spacer(); Text("\(Int(intensity * 100))%").monospacedDigit() }
                Slider(value: $intensity, in: 0...1).disabled(!haptic)
            } header: { Text("Touch feedback") } footer: {
                Text("Classic and Wide use independent moving buttons and analog caps. Native input is sent first. Turn off the game's own haptics if you notice duplicate feedback.")
            }
            Section {
                Toggle("Mechanical Sound", isOn: $sound)
                Toggle("Release click", isOn: $releaseSound).disabled(!sound)
                HStack { Text("Sound Volume"); Spacer(); Text("\(Int(volume * 100))%").monospacedDigit() }
                Slider(value: $volume, in: 0...1).disabled(!sound)
            } header: { Text("Sound") } footer: {
                Text("Original short synthesized clicks; the game audio session is not explicitly reconfigured.")
            }
            Section {
                Toggle("Bluetooth Auto-Hide", isOn: $autoHide)
            } header: { Text("Physical controller") } footer: {
                Text("Enabled by default. When a supported physical gamepad connects, Classic and Wide hide the independent buttons while preserving the selected shell and Settings gear. Touch controls return after the last controller disconnects. Relaunch NxNative to apply changed settings.")
            }
        }.navigationTitle("ZN Real Controller Engine")
    }
}

// Draft: insert in StrataSettingsApp.swift. Uses the same App Group as NxNative skins.
// ZN Game Optimization — host-only policy and allowlisted cache maintenance.
// No guest renderer, game files, saves, JIT or shader cache mutation.
@MainActor enum ZNGameOptimization {
    static let profileKey = "ZNGameOptimizationProfileV1"
    static let overridesKey = "ZNGameOptimizationOverridesV1"
    static let cleanupKey = "ZNAutoCacheCleanupV1"
    static let requestKey = "ZNOptimizationAutoGameModeV1"
    static let adaptiveKey = "ZNAdaptiveSkinMemoryV1"
    static var lastDiskSweep = Date.distantPast
    static var defaults: UserDefaults { LCUtils.appGroupUserDefault }
    static func profile(for id: String? = nil) -> String {
        let overrides = defaults.dictionary(forKey: overridesKey) as? [String: String] ?? [:]
        let value = id.flatMap { overrides[$0.lowercased()] } ?? defaults.string(forKey: profileKey) ?? "balanced"
        return ["stable", "balanced", "maximum"].contains(value) ? value : "balanced"
    }
    static var cleanupEnabled: Bool { defaults.object(forKey: cleanupKey) as? Bool ?? true }
    static func preflight(gameID: String) {
        guard cleanupEnabled else { return }
        // The existing launch notification handles artwork cancellation and the
        // bounded decode drain. Trim additional process-local caches here for
        // launches which do not originate in a visible Switchboard.
        LiveBoardIconStore.invalidate()
        StrataNxTrimSkinPreviewCache()
        sweepOldSnapshots()
    }
    static func cleanNow() {
        NotificationCenter.default.post(name: LiveBoardArtworkStore.trimNotification, object: nil)
        LiveBoardIconStore.invalidate()
        StrataNxTrimSkinPreviewCache()
        sweepOldSnapshots(force: true)
    }
    static func sweepOldSnapshots(force: Bool = false) {
        guard force || cleanupEnabled else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastDiskSweep) >= 6 * 3600 else { return }
        guard let root = LCSharedUtils.appGroupPath() else { return }
        lastDiskSweep = now
        DispatchQueue.global(qos: .utility).async {
            pruneSnapshots(root: root, now: now)
        }
    }
    // Only stale, regular JPEG switcher previews. No recursive deletion,
    // no generic Documents/Library/Caches/tmp sweep and no symlink traversal.
    nonisolated private static func pruneSnapshots(root: URL, now: Date) {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let directory = base.appendingPathComponent("Library/StrataControls/Snapshots", isDirectory: true)
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else { return }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return }
        var removed = 0
        for url in entries where removed < 32 && url.pathExtension.lowercased() == "jpg" {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink == false, let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) >= 7 * 86400 else { continue }
            do { try fm.removeItem(at: url); removed += 1 } catch { continue }
        }
    }
}

struct ZNGameOptimizationSettings: View {
    var gameID: String? = nil
    @AppStorage("ZNGameOptimizationProfileV1", store: LCUtils.appGroupUserDefault) private var globalProfile = "balanced"
    @AppStorage("ZNAutoCacheCleanupV1", store: LCUtils.appGroupUserDefault) private var cleanup = true
    @AppStorage("ZNOptimizationAutoGameModeV1", store: LCUtils.appGroupUserDefault) private var requestGameMode = false
    @AppStorage("ZNBetaLowMemory", store: LCUtils.appGroupUserDefault) private var lowMemory = false
    @State private var localProfile = "inherit"
    private var selection: Binding<String> {
        guard let id = gameID?.lowercased() else { return $globalProfile }
        return Binding(get: { localProfile }, set: { value in
            localProfile = value
            var overrides = ZNGameOptimization.defaults.dictionary(forKey: ZNGameOptimization.overridesKey) as? [String: String] ?? [:]
            if value == "inherit" { overrides.removeValue(forKey: id) } else { overrides[id] = value }
            ZNGameOptimization.defaults.set(overrides, forKey: ZNGameOptimization.overridesKey)
        })
    }
    var body: some View {
        Form {
            Section {
                Picker("Gaming Profile", selection: selection) {
                    if gameID != nil { Text("Use Global Profile").tag("inherit") }
                    Text("Stable Gaming").tag("stable")
                    Text("Balanced Gaming").tag("balanced")
                    Text("Maximum Performance").tag("maximum")
                }
                Text("Stable prioritizes optional adaptive artwork memory at launch; Balanced preserves the existing settings. Maximum keeps the chosen artwork quality. All retain existing frame-generation and game-renderer settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Performance Profile") }
            if gameID == nil {
                Section {
                    
                    Toggle("Low Memory Mode", isOn: $lowMemory)
                        .accessibilityIdentifier("settings.lowMemoryMode")
                } header: { Text("Power & Memory") } footer: { Text("Low Memory Mode reduces optional artwork and cache memory.") }
                Section {
                    Toggle("Auto Cache Cleanup", isOn: $cleanup)
                    Button("Clean ZN Cache Now") { ZNGameOptimization.cleanNow() }
                } footer: { Text("Clears recreatable launcher caches and removes switcher previews older than 7 days. Game data, saves, shader caches, installed apps and artwork originals are not deleted. Existing safety cleanup still runs when this option is off.") }
                Section {
                    Toggle("Auto Request iOS Game Mode", isOn: $requestGameMode)
                } footer: { Text("Game Mode uses the existing iOS request path, may change the launch mode, and is not guaranteed to activate.") }
            }
            Section { Text("Use the existing Memory Overlay to inspect available RAM and Frame Generation settings for compatible Metal surfaces. No FPS or memory-limit increase is guaranteed.") }
        }
        .navigationTitle("Game Optimization")
        .onAppear {
            if let id = gameID?.lowercased() {
                let saved = ZNGameOptimization.defaults.dictionary(forKey: ZNGameOptimization.overridesKey) as? [String: String] ?? [:]
                localProfile = saved[id] ?? "inherit"
            }
        }
    }
}
