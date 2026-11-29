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
    /// Switchboard skin long-press opens the actual NxNative Skin settings page.
    static let strataOpenNxNativeSkinSettings = Notification.Name("StrataOpenNxNativeSkinSettings")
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
    @AppStorage("StrataNxSkinEnabled", store: LCUtils.appGroupUserDefault) private var nxSkinEnabled = true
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
            Entry(id: "framegen", title: "Frame Generation", symbol: "square.3.layers.3d", tint: .purple, section: "Performance", keywords: "fps frame generation metal 120hz") { AnyView(StrataFrameGenSettings(apps: sharedModel.apps)) },
            Entry(id: "storage", title: "Storage", symbol: "internaldrive", tint: .gray, section: "Performance", keywords: "storage space size cache data") { AnyView(LCStorageManagementView()) },
            Entry(id: "switcher", title: "App Switcher", symbol: "rectangle.stack", tint: .indigo, section: "Interface", keywords: "switcher three finger multitask pinned running cards") { AnyView(StrataSwitcherSettings(apps: allApps)) },
            Entry(id: "portraitskin", title: "NxNative Controller Skins", symbol: "photo.on.rectangle", tint: .gray, section: "Interface", keywords: "portrait landscape pearl light amoled dark black graphite glass built-in nxnative controller skin") { AnyView(StrataNxPortraitSkinSettings()) },
            Entry(id: "recentgames", title: "Recently Played", symbol: "clock.arrow.circlepath", tint: .orange, section: "Interface", keywords: "recent played history last launched clear") { AnyView(LiveBoardRecentGamesSettings()) },
            Entry(id: "sounds", title: "Navigation Sounds", symbol: "speaker.wave.2.fill", tint: .pink, section: "Interface", keywords: "classic soft arcade selection confirm back preview sound effects") { AnyView(StrataNavigationSoundSettings()) },
            Entry(id: "realcontroller", title: "ZN Real Controller Engine", symbol: "gamecontroller.fill", tint: .blue, section: "Interface", keywords: "controller haptic mechanical click animation bluetooth touch neon") { AnyView(ZNRealControllerSettings()) },
            Entry(id: "controllermapping", title: "Controller Mapping", symbol: "gamecontroller", tint: .cyan, section: "Interface", keywords: "bluetooth controller profile custom map buttons swap a b x y gamepad library navigation") { AnyView(LiveBoardControllerMappingSettings()) },
            Entry(id: "steamgriddb", title: "SteamGridDB", symbol: "square.stack.3d.up", tint: .indigo, section: "Interface", keywords: "artwork covers backgrounds api key automatic search steam grid") { AnyView(StrataSteamGridDBKeySettings()) },
            Entry(id: "iphone", title: "iPhone Apps", symbol: "iphone", tint: .blue, section: "Apps", keywords: "iphone native ios apps shortcut url add") { AnyView(StrataPhoneAppsView()) },
            Entry(id: "extensions", title: "App Extensions", symbol: "puzzlepiece.extension", tint: .teal, section: "Apps", keywords: "extensions share widgets plugins helper") { AnyView(StrataExtensionsView(apps: sharedModel.apps)) },
            Entry(id: "sources", title: "Sources", symbol: "books.vertical", tint: .orange, section: "Apps", keywords: "sources repositories install altstore") { AnyView(LCSourcesView()) },
            Entry(id: "tweaks", title: "Tweaks", symbol: "wrench.and.screwdriver", tint: .pink, section: "Apps", keywords: "tweaks dylib inject") { AnyView(LCTweaksView()) },
            Entry(id: "runtime", title: "Runtime Manager", symbol: "shippingbox.fill", tint: .brown, section: "System", keywords: "runtime guests files backups restore containers hostjit") { if #available(iOS 16.0, *) { return AnyView(runtimeCenter) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "refresh", title: "Refresh", symbol: "arrow.triangle.2.circlepath", tint: .cyan, section: "System", keywords: "refresh sidestore expiry certificate vpn shortcut automation") { AnyView(StrataAutoRefreshSettings()) },
            Entry(id: "identity", title: "Signing Identity", symbol: "signature", tint: .mint, section: "System", keywords: "signing identity certificate localsigner keychain") { if #available(iOS 16.0, *) { return AnyView(StrataIdentitySettings()) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "advanced", title: "Advanced (LiveContainer)", symbol: "gearshape.2", tint: .gray, section: "System", keywords: "advanced livecontainer settings multitask jit enabler data management") { AnyView(LCSettingsView()) },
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
            if initialDestination == "portraitskin" {
                // Switchboard Skin long-press lands DIRECTLY on the built-in
                // skin selector. Never briefly show the generic Settings list.
                NavigationStack {
                    StrataNxPortraitSkinSettings()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { close() }
                            }
                        }
                }
                .environment(\.locale, Locale(identifier: strataLanguage))
            } else {
                // Ordinary Settings opens on its searchable root page.
                NavigationStack(path: $path) {
                    content.navigationDestination(for: String.self) { id in destination(id) }
                }
                .onAppear {
                    if let initialDestination, path.isEmpty { path = [initialDestination] }
                }
                .environment(\.locale, Locale(identifier: strataLanguage))
            }
        } else if initialDestination == "portraitskin" {
            // iOS 15 fallback: open the requested detail screen directly.
            NavigationView {
                StrataNxPortraitSkinSettings()
                    .navigationTitle("NxNative Controller Skins")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { close() }
                        }
                    }
            }.navigationViewStyle(.stack)
                .environment(\.locale, Locale(identifier: strataLanguage))
        } else {
            NavigationView { content }.navigationViewStyle(.stack)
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
            link("controllermapping")
            link("steamgriddb")
            Toggle(isOn: $nxSkinEnabled) { row("NxNative Controller Skin", symbol: "gamecontroller.fill", tint: .cyan) }
                .accessibilityIdentifier("settings.nxnative.skin")
            link("portraitskin")
            link("recentgames")
            link("switcher")
        } header: {
            Text("Interface")
        } footer: {
            Text("NxNative Controller Skin uses the imported portrait/landscape artwork and maps its buttons to NxNative touch controls. Enable or disable here or by tapping the launcher shirt icon. Relaunch the game to apply the change.")
        }
        Section("Apps") {
            actionRow("Manage Apps", symbol: "square.stack.3d.up", tint: .blue, id: "settings.manage") { openManagement() }
            link("iphone"); link("extensions"); link("sources"); link("tweaks")
        }
        Section {
            Toggle(isOn: $seamlessSwitching) { row("Seamless app switching", symbol: "rectangle.stack.fill", tint: .indigo) }
        } header: { Text("Multitasking") } footer: { Text("Each app runs in its own process, full screen. Switching returns to it where you left it instead of restarting it. Turn off for apps that misbehave; HostJIT, Classic Mode and Request Game Mode always run inside Strata.") }
        Section {
            Toggle(isOn: $keepGuestAlive) { row("Keep running app alive", symbol: "moon.zzz.fill", tint: .teal) }
            Toggle(isOn: $resumeAfterSystemClose) { row("Reopen app after iOS closes it", symbol: "arrow.uturn.backward.circle.fill", tint: .green) }
        } header: { Text("Background") } footer: { Text("Keep alive plays silent audio while you're in another app so the game isn't suspended. Uses more battery.") }
        Section {
            link("jit"); link("memory")
            Toggle(isOn: $lowMemory) { row("Low Memory Mode", symbol: "memorychip", tint: .green) }
                .accessibilityIdentifier("settings.lowMemoryMode")
            Toggle(isOn: Binding(get: { memoryOverlay }, set: { memoryOverlay = $0; StrataMemoryOverlay.shared.apply() })) { row("Memory overlay", symbol: "gauge.with.needle", tint: .green) }
            link("gameoptimization"); link("framegen"); link("storage")
        } header: { Text("Performance") } footer: { Text("Low Memory Mode reduces artwork memory. Relaunch NxNative to apply the skin change. The overlay shows memory usage, limits and peaks for each process.") }
        Section("System") { link("runtime"); link("refresh"); link("identity"); link("advanced") }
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

 
// Built-in skin variants are available without importing a portrait or landscape PNG.
struct StrataNxPortraitSkinSettings: View {
    @AppStorage("StrataNxSkinEnabled", store: LCUtils.appGroupUserDefault)
    private var enabled = true
    @AppStorage("StrataNxSkinStyle", store: LCUtils.appGroupUserDefault)
    private var style = "pearl"
    @AppStorage("ZNCustomSkinThemeID", store: LCUtils.appGroupUserDefault)
    private var themeID = ""
    @AppStorage("StrataNxDisplayLayout", store: LCUtils.appGroupUserDefault)
    private var displayLayout = "wide"
    @AppStorage("ZNSkinMemoryModeV1", store: LCUtils.appGroupUserDefault)
    private var memoryMode = "balanced"

    private var dark: Bool { style == "amoled" }
    private let originalSkins = [
        StrataNxBuiltInSkin(id: "pearl", title: "Pearl Light"),
        StrataNxBuiltInSkin(id: "amoled", title: "AMOLED Dark")
    ]

    private var availableSkins: [StrataNxBuiltInSkin] { originalSkins + StrataNxBuiltInSkin.all }
    private var activeTheme: StrataNxBuiltInSkin {
        availableSkins.first { $0.id == themeID } ?? originalSkins[dark ? 1 : 0]
    }
    private var finishSelection: Binding<String> {
        Binding(get: { style }, set: { finish in
            // Preserve the old default shell before changing the global keys.
            if themeID.isEmpty { themeID = activeTheme.id }
            style = finish
        })
    }
    private let themeGridColumns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        Form {
            Section {
                Toggle("Enable NxNative Skin", isOn: $enabled)
                    .accessibilityIdentifier("settings.nxnative.skinEnabled")
            } footer: {
                Text(StrataNxPhotoSkinsBundled()
                     ? "Exact photo-based Pearl Light and AMOLED Dark skins are packaged in this build. Restart NxNative to apply."
                     : "Photo assets are not yet embedded in this build. The previous vector fallback is temporary until all four skin images are added to the repository and rebuilt.")
            }

            Section {
                NavigationLink(destination: ZNRealControllerSettings()) {
                    Label("ZN Real Controller Engine", systemImage: "gamecontroller.fill")
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("settings.nxnative.realControllerEngine")
            } footer: {
                Text("Customize button animation, haptic feedback, mechanical click sounds and physical controller auto-hide.")
            }

            Section {
                NavigationLink(destination: StrataNxCustomLayoutEditor(displayLayout: displayLayout, dark: dark, theme: activeTheme)) {
                    Label("Custom Layout", systemImage: "arrow.up.left.and.arrow.down.right")
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("settings.nxnative.customLayout")
                .disabled(displayLayout == "full")
            } footer: {
                Text(displayLayout == "full"
                     ? "Choose Classic or Wide to customize on-screen skin buttons."
                     : "Move and resize individual skin buttons. Portrait and Landscape layouts are saved separately. Restart NxNative to apply.")
            }

            Section {
                VStack(spacing: 6) {
                    skinChoices([("Classic", "classic"), ("Wide", "wide")], selection: $displayLayout)
                    skinChoices([("Full Screen", "full")], selection: $displayLayout)
                }
                .accessibilityIdentifier("settings.nxnative.displayLayout")
            } header: {
                Text("Game Display")
            } footer: {
                Text("Classic and Wide use themed shells. Full Screen fits the original 16:9 picture while retaining native touch controls. Relaunch NxNative to apply. Render scale is unchanged.")
            }

            Section {
                Picker("RAM Optimization", selection: $memoryMode) {
                    Text("Performance").tag("performance")
                    Text("Balanced").tag("balanced")
                    Text("Quality").tag("quality")
                }
            } footer: {
                Text("Performance uses the existing low-memory shell artwork path. Balanced respects the previous low-memory preference. Quality uses full-resolution shell artwork. All modes keep Real Controller effects and native touch input. Relaunch the game to apply.")
            }
            Section("Portrait & Landscape") {
                Group {
                if displayLayout == "full" {
                    Label("Full Screen keeps the original picture ratio, native control positions and touch mapping. The selected theme still colors press feedback; shell artwork stays hidden.", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                HStack(alignment: .center, spacing: 16) {
                    VStack(spacing: 6) {
                        StrataNxBuiltInSkinPreview(dark: dark, landscape: false, layout: displayLayout, theme: activeTheme)
                            .frame(width: 96, height: 208)
                        Text("Portrait")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 6) {
                        StrataNxBuiltInSkinPreview(dark: dark, landscape: true, layout: displayLayout, theme: activeTheme)
                            .frame(maxWidth: 232)
                            .aspectRatio(displayLayout == "wide" ? 852.0/393.0 : 1792.0/1008.0, contentMode: .fit)
                        Text("Landscape")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                }
                }
                .frame(height: 240)
            }

            Section {
                Text("Button Style").font(.subheadline.weight(.semibold))
                skinChoices([("Pearl Light", "pearl"), ("AMOLED Dark", "amoled")], selection: finishSelection)
                .accessibilityIdentifier("settings.nxnative.builtinStyle")

                HStack {
                    Text("\(availableSkins.count) built-in skins")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Selected: \(activeTheme.title)")
                        .font(.caption).foregroundStyle(.secondary)
                }

                LazyVGrid(columns: themeGridColumns, spacing: 10) {
                    ForEach(availableSkins) { item in
                        builtInThemeCard(item)
                    }
                }

                Label("Touch mapping and press effects are shared by all built-in skins. Full Screen keeps native touch mapping and themed press feedback.",
                      systemImage: "gamecontroller.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Built-in Skin")
            } footer: {
                Text("Button Style applies to all built-in skins without changing their artwork. Choose a picture to change the shell independently. Restart NxNative to apply.")
            }
        }
        .navigationTitle("NxNative Controller Skins")
        .onAppear {
            // Migrate previously selected themes that are no longer offered
            // to the closest retained original finish.
            if !availableSkins.contains(where: { $0.id == themeID }) {
                themeID = style == "amoled" ? "amoled" : "pearl"
            }
            // Migrate any legacy unsupported display value to Full Screen.
            if displayLayout == "edge" { displayLayout = "full" }
        }
    }

    private func skinChoices(_ options: [(String, String)], selection: Binding<String>) -> some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { index in
                let (label, value) = options[index]
                let selected = selection.wrappedValue == value
                Button {
                    selection.wrappedValue = value
                } label: {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func builtInThemeCard(_ theme: StrataNxBuiltInSkin) -> some View {
        let cardDark = dark
        let selected = activeTheme.id == theme.id
        Button {
            themeID = theme.id
            enabled = true
        } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    HStack(spacing: 5) {
                        StrataNxBuiltInSkinPreview(dark: cardDark, landscape: false, layout: "classic",
                                                  theme: theme)
                            .aspectRatio(923.0 / 2000.0, contentMode: .fit)
                        StrataNxBuiltInSkinPreview(dark: cardDark, landscape: true, layout: "classic", theme: theme)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    }
                    .padding(5)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .padding(7)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .background(Color.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

                Text(theme.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
            }
            .padding(9)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.accentColor : Color.gray.opacity(0.20), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.nxnative.theme." + theme.id)
    }
}


private struct StrataNxCustomLayoutEditor: View {
    private struct ButtonLayout: Equatable {
        var x: Double
        var y: Double
        var scale: Double
        var moved: Bool
    }
    private struct ControlItem: Identifiable {
        let key: String
        let title: String
        var id: String { key }
    }

    @State private var orientation = "portrait"
    @State private var selectedKey = "role2"
    @State private var layouts: [String: ButtonLayout] = [:]
    @State private var saved = false

    let displayLayout: String
    let dark: Bool
    let theme: StrataNxBuiltInSkin
    private let controls = [
        ControlItem(key: "role5", title: "L"),
        ControlItem(key: "role6", title: "ZL"),
        ControlItem(key: "role8", title: "R"),
        ControlItem(key: "role7", title: "ZR"),
        ControlItem(key: "role9", title: "−"),
        ControlItem(key: "role10", title: "+"),
        ControlItem(key: "role2", title: "D-Pad"),
        ControlItem(key: "role3", title: "Left Stick"),
        ControlItem(key: "role4", title: "Right Stick"),
        ControlItem(key: "face0", title: "A"),
        ControlItem(key: "face1", title: "B"),
        ControlItem(key: "face2", title: "X"),
        ControlItem(key: "face3", title: "Y")
    ]

    private var profileKey: String { "\(orientation).\(displayLayout == "classic" ? "classic" : "wide")" }
    private var selectedLayout: Binding<ButtonLayout> {
        Binding(
            get: { layouts[selectedKey] ?? Self.defaultLayout(for: selectedKey, orientation: orientation, displayLayout: displayLayout) },
            set: { layouts[selectedKey] = $0; saved = false }
        )
    }
    private var positionX: Binding<Double> {
        Binding(get: { selectedLayout.wrappedValue.x }, set: {
            var value = selectedLayout.wrappedValue
            value.x = $0
            value.moved = true
            layouts[selectedKey] = value
            saved = false
        })
    }
    private var positionY: Binding<Double> {
        Binding(get: { selectedLayout.wrappedValue.y }, set: {
            var value = selectedLayout.wrappedValue
            value.y = $0
            value.moved = true
            layouts[selectedKey] = value
            saved = false
        })
    }
    private var sizeScale: Binding<Double> {
        Binding(get: { selectedLayout.wrappedValue.scale }, set: {
            var value = selectedLayout.wrappedValue
            value.scale = $0
            layouts[selectedKey] = value
            saved = false
        })
    }

    var body: some View {
        Form {
            Section("Skin Preview") {
                VStack(spacing: 12) {
                    Picker("Orientation", selection: $orientation) {
                        Text("Portrait").tag("portrait")
                        Text("Landscape").tag("landscape")
                    }
                    .pickerStyle(.segmented)
                    controllerPreview
                        .frame(height: orientation == "portrait" ? 260 : 150)
                        .frame(maxWidth: .infinity)
                }
                .onChange(of: orientation) { _ in loadProfile() }
            }

            Section("Select Button") {
                Picker("Button", selection: $selectedKey) {
                    ForEach(controls) { item in
                        Text(item.title).tag(item.key)
                    }
                }
                .onChange(of: selectedKey) { _ in saved = false }
            }

            Section("Position") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Horizontal"); Spacer(); Text("\(Int(selectedLayout.wrappedValue.x * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                    Slider(value: positionX, in: 0.04...0.96)
                    HStack { Text("Vertical"); Spacer(); Text("\(Int(selectedLayout.wrappedValue.y * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                    Slider(value: positionY, in: 0.04...0.96)
                }
            }

            Section("Size") {
                HStack {
                    Text("Button Size")
                    Spacer()
                    Text("\(Int(selectedLayout.wrappedValue.scale * 100))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: sizeScale, in: 0.5...1.5)
            }

            Section {
                Button("Reset Selected Button", role: .destructive) {
                    layouts.removeValue(forKey: selectedKey)
                    saved = false
                }
                Button {
                    saveProfile()
                } label: {
                    Label(saved ? "Saved" : "Save Layout", systemImage: saved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } footer: {
                Text("Only the selected skin button's visual position and size change. Native button actions and mapping remain unchanged. Portrait and Landscape are stored independently. Restart NxNative after saving.")
            }
        }
        .navigationTitle("Custom Layout")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadProfile)
    }

    private var controllerPreview: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let aspect: CGFloat = orientation == "portrait" ? 923.0 / 2000.0
                : (displayLayout == "wide" ? 852.0 / 393.0 : 1792.0 / 1008.0)
            let artWidth = min(width, height * aspect)
            let artHeight = min(height, width / aspect)
            let originX = (width - artWidth) * 0.5
            let originY = (height - artHeight) * 0.5
            ZStack {
                StrataNxBuiltInSkinPreview(dark: dark, landscape: orientation == "landscape",
                                           layout: displayLayout, theme: theme)
                    .frame(width: artWidth, height: artHeight)
                    .position(x: originX + artWidth * 0.5, y: originY + artHeight * 0.5)
                ForEach(controls) { item in
                    let value = layouts[item.key] ?? Self.defaultLayout(for: item.key, orientation: orientation, displayLayout: displayLayout)
                    let isSelected = selectedKey == item.key
                    Circle()
                        .fill(isSelected ? Color.accentColor.opacity(0.88) : Color.black.opacity(0.52))
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: isSelected ? 2 : 1))
                        .overlay(Text(item.title).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).lineLimit(1))
                        .frame(width: CGFloat(max(18.0, 22.0 * value.scale)),
                               height: CGFloat(max(18.0, 22.0 * value.scale)))
                        .position(x: originX + artWidth * CGFloat(value.x),
                                  y: originY + artHeight * CGFloat(value.y))
                }
            }
        }
    }

    private func loadProfile() {
        let defaults = LCUtils.appGroupUserDefault
        guard let data = defaults.data(forKey: "ZNCustomControlLayoutsV1"),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              let profile = all[profileKey] else {
            layouts = [:]
            saved = false
            return
        }
        var loaded: [String: ButtonLayout] = [:]
        for (key, rawValue) in profile {
            guard let raw = rawValue as? [String: Any],
                  let x = raw["x"] as? Double,
                  let y = raw["y"] as? Double,
                  let scale = raw["scale"] as? Double else { continue }
            let moved = raw["moved"] as? Bool ?? true
            loaded[key] = ButtonLayout(x: x, y: y, scale: scale, moved: moved)
        }
        layouts = loaded
        saved = false
    }

    private func saveProfile() {
        let defaults = LCUtils.appGroupUserDefault
        var all = (defaults.data(forKey: "ZNCustomControlLayoutsV1")
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] }) ?? [:]
        var profile = all[profileKey] ?? [:]
        for item in controls {
            guard let value = layouts[item.key] else {
                profile.removeValue(forKey: item.key)
                continue
            }
            profile[item.key] = [
                "x": min(0.96, max(0.04, value.x)),
                "y": min(0.96, max(0.04, value.y)),
                "scale": min(1.5, max(0.5, value.scale)),
                "opacity": 1.0,
                "moved": value.moved
            ]
        }
        all[profileKey] = profile
        guard JSONSerialization.isValidJSONObject(all),
              let data = try? JSONSerialization.data(withJSONObject: all) else { return }
        defaults.set(data, forKey: "ZNCustomControlLayoutsV1")
        saved = true
    }

    private static func defaultLayout(for key: String, orientation: String, displayLayout: String) -> ButtonLayout {
        let portrait: [String: (Double, Double)] = [
            "role5": (0.119, 0.504), "role6": (0.283, 0.504),
            "role8": (0.719, 0.504), "role7": (0.879, 0.504),
            "role9": (0.3452, 0.9357), "role10": (0.6559, 0.9339),
            "role2": (0.249, 0.646), "role3": (0.2438, 0.8379),
            "role4": (0.7466, 0.6449),
            "face0": (0.857, 0.817), "face1": (0.747, 0.868),
            "face2": (0.748, 0.766), "face3": (0.638, 0.817)
        ]
        let landscape: [String: (Double, Double)] = [
            "role5": (0.1318, 0.1827), "role6": (0.2038, 0.1827),
            "role8": (0.8006, 0.1827), "role7": (0.8757, 0.1827),
            "role9": (0.4122, 0.7982), "role10": (0.5869, 0.7994),
            "role2": (0.159, 0.362), "role3": (0.159, 0.6161),
            "role4": (0.8401, 0.3613),
            "face0": (0.8836, 0.6185), "face1": (0.8381, 0.6983),
            "face2": (0.8381, 0.5376), "face3": (0.7925, 0.6185)
        ]
        var point = (orientation == "portrait" ? portrait : landscape)[key] ?? (0.5, 0.5)
        if orientation == "landscape" {
            if displayLayout == "wide" {
                if ["role5", "role6", "role2", "role3"].contains(key) {
                    point = (0.17 * (point.0 - 0.068) / 0.179,
                             (point.1 - 0.135) / 0.620)
                } else if ["role8", "role7", "role4", "face0", "face1", "face2", "face3"].contains(key) {
                    point = (0.83 + 0.17 * (point.0 - 0.748) / 0.194,
                             (point.1 - 0.135) / 0.620)
                } else if key == "role9" || key == "role10" {
                    point = (0.5 + (point.0 - 0.5) * 0.786,
                             0.1687 + point.1 * 0.959)
                }
            } else {
                point = (-0.06 + 1.12 * point.0,
                         -0.183 + 1.365 * point.1)
            }
        }
        return ButtonLayout(x: min(0.96, max(0.04, point.0)),
                            y: min(0.96, max(0.04, point.1)),
                            scale: 1, moved: false)
    }
}

private struct StrataNxBuiltInSkinPreview: View {
    let dark: Bool
    let landscape: Bool
    let layout: String
    let theme: StrataNxBuiltInSkin

    var body: some View {
        Group {
            if let image = StrataNxSkinPreviewImageForTheme(!landscape, dark, layout, theme.id) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(dark ? Color.black : Color(white: 0.96))
                    .overlay(Text("Skin image unavailable")
                        .font(.caption2)
                        .foregroundStyle(.secondary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(theme.title), \(landscape ? "Landscape" : "Portrait") controller skin preview")
    }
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
    @AppStorage("ZNCompactPerformanceHUD", store: LCUtils.appGroupUserDefault) private var compactHUD = true
    var body: some View {
        Form {
            Section {
                Toggle("Button Animation", isOn: $animate)
                Toggle("Haptic Feedback", isOn: $haptic)
                HStack { Text("Haptic Intensity"); Spacer(); Text("\(Int(intensity * 100))%").monospacedDigit() }
                Slider(value: $intensity, in: 0...1).disabled(!haptic)
            } header: { Text("Touch feedback") } footer: {
                Text("Classic and Wide use independent moving buttons and analog caps. Full Screen keeps native controls with press feedback. Native input is sent first. Turn off the game's own haptics if you notice duplicate feedback.")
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
                Text("Enabled by default. When a supported physical gamepad connects, Classic and Wide hide the independent buttons while preserving the selected shell and Settings gear; Full Screen hides the native touch controls. Touch controls return after the last controller disconnects. Relaunch NxNative to apply changed settings.")
            }
            Section {
                Toggle("Compact Performance HUD", isOn: $compactHUD)
                    .accessibilityIdentifier("settings.nxnative.compactHUD")
            } header: { Text("Performance HUD") } footer: {
                Text("Show Metal presented FPS and available process RAM, independently of the game's FPS toggle. Uses the black strip on supported skins or a safe-corner overlay. Native FPS is a fallback when available; unsupported renderers show —. Tap for source, RAM usage and thermal state. Restart the game to apply. Apple Metal HUD remains disabled.")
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
    @AppStorage("ZNAdaptiveSkinMemoryV1", store: LCUtils.appGroupUserDefault) private var adaptive = false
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
                    Toggle("Auto Cache Cleanup", isOn: $cleanup)
                    Button("Clean ZN Cache Now") { ZNGameOptimization.cleanNow() }
                } footer: { Text("Clears recreatable launcher caches and removes switcher previews older than 7 days. Game data, saves, shader caches, installed apps and artwork originals are not deleted. Existing safety cleanup still runs when this option is off.") }
                Section {
                    Toggle("Auto Request iOS Game Mode", isOn: $requestGameMode)
                    Toggle("Adaptive Skin Memory", isOn: $adaptive)
                } footer: { Text("Game Mode uses the existing iOS request path, may change the launch mode, and is not guaranteed to activate. Adaptive Skin Memory is optional and only lowers shell artwork resolution under pressure at load time in Stable mode, unless Quality is selected. Real Controller effects are preserved.") }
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
