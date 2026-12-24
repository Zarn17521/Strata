import SwiftUI
import UniformTypeIdentifiers

// Shared liquid-glass treatment for the Settings dashboard surfaces.
private extension View {
    @ViewBuilder
    func strataDetailHeaderGlass<S: Shape>(in shape: S, enabled: Bool) -> some View {
        if enabled { self.strataLiquidGlass(in: shape) } else { self }
    }

    func strataLiquidGlass<S: Shape>(in shape: S) -> some View {
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape.stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.88),
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.52)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: Color(red: 0.02, green: 0.12, blue: 0.25).opacity(0.16), radius: 12, x: 0, y: 5)
    }
}

// Keep Forms transparent where supported without raising the deployment target.
private extension View {
    @ViewBuilder
    func strataTransparentScrollBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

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
    /// D-pad navigation requests to move within the active Settings detail pane.
    static let strataControllerMoveFocus = Notification.Name("StrataControllerMoveFocus")
    /// D-pad enters the detail pane without activating its first control.
    static let strataControllerEnterFocus = Notification.Name("StrataControllerEnterFocus")
    /// D-pad confirm requests to activate the focused Settings detail pane.
    static let strataControllerActivateFocus = Notification.Name("StrataControllerActivateFocus")
    /// Settings leaves the detail pane and returns controller focus to the sidebar.
    static let strataControllerDeactivateFocus = Notification.Name("StrataControllerDeactivateFocus")
}

/// One place for Strata settings: search and grouped sections that open
/// the existing settings screens, without an intermediate Interface page.
struct StrataSettingsApp: View {
    let close: () -> Void
    var initialDestination: String? = nil
    @EnvironmentObject private var sharedModel: SharedModel
    @StateObject private var settingsController = LiveBoardControllerInput()
    @State private var query = ""
    @State private var errorInfo: String?
    @AppStorage("LiveBoardConsoleSounds", store: LCUtils.appGroupUserDefault) private var sounds = true
    @AppStorage("StrataResumeAfterSystemClose", store: LCUtils.appGroupUserDefault) private var resumeAfterSystemClose = false
    @AppStorage("StrataKeepGuestAlive", store: LCUtils.appGroupUserDefault) private var keepGuestAlive = false
    @AppStorage("StrataSeamlessSwitching", store: LCUtils.appGroupUserDefault) private var seamlessSwitching = true
    @AppStorage("ZNBetaLowMemory", store: LCUtils.appGroupUserDefault) private var lowMemory = false
    @AppStorage("StrataLanguage", store: LCUtils.appGroupUserDefault) private var strataLanguage = "en"
    @AppStorage("ZNHomeScreenMode", store: LCUtils.appGroupUserDefault) private var homeScreenMode = "landscape"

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
            Entry(id: "language", title: "Language", symbol: "globe", tint: .blue, section: "General", keywords: "language english burmese မြန်မာ") { AnyView(languageDetail) },
            Entry(id: "multitasking", title: "Multitasking", symbol: "rectangle.stack.fill", tint: .indigo, section: "General", keywords: "multitasking keep running seamless switching resume close") { AnyView(multitaskingDetail) },
            Entry(id: "homeScreenMode", title: "Home Screen Mode", symbol: "rectangle.portrait.and.landscape", tint: .cyan, section: "General", keywords: "home screen portrait landscape orientation rotate") { AnyView(homeScreenModeDetail) },
            Entry(id: "jit", title: "JIT Settings", symbol: "bolt.fill", tint: .yellow, section: "System", keywords: "jit enabler stikjit debugger script universal localdevvpn pairing") { AnyView(LiveBoardJITSetup()) },
            Entry(id: "memory", title: "Memory & Signing", symbol: "memorychip", tint: .green, section: "System", keywords: "ram memory donor provider signing limit bypass entitlement increased capability apple id") { AnyView(StrataMemorySettings()) },
            Entry(id: "phase1test", title: "Phase 1 Test", symbol: "checklist", tint: .orange, section: "System", keywords: "project zn x astra 6.3 phase 1 donor audit xpc shared memory allocation telemetry jetsam logs") { AnyView(Phase1TestView()) },
            Entry(id: "gameoptimization", title: "Game Optimization", symbol: "speedometer", tint: .green, section: "Gaming", keywords: "gaming profile ram cache cleanup thermal stable") { AnyView(ZNGameOptimizationSettings()) },
            Entry(id: "framegen", title: "Frame Generation", symbol: "square.3.layers.3d", tint: .purple, section: "Gaming", keywords: "fps frame generation metal 120hz") { AnyView(StrataFrameGenSettings(apps: sharedModel.apps)) },
            Entry(id: "storage", title: "Storage", symbol: "internaldrive", tint: .gray, section: "System", keywords: "storage space size cache data") { AnyView(LCStorageManagementView()) },
            Entry(id: "sounds", title: "Navigation Sounds", symbol: "speaker.wave.2.fill", tint: .pink, section: "General", keywords: "classic soft arcade selection confirm back preview sound effects") { AnyView(StrataNavigationSoundSettings()) },
            Entry(id: "categories", title: "Category Settings", symbol: "square.grid.2x2.fill", tint: .orange, section: "Gaming", keywords: "custom category game app rename edit install assign") { AnyView(LiveBoardCategorySettings(apps: allApps)) },
            Entry(id: "controller", title: "Controller Settings", symbol: "gamecontroller.fill", tint: .blue, section: "Gaming", keywords: "controller bluetooth gamepad ABXY triangle square circle mapping") { AnyView(LiveBoardControllerMappingSettings()) },
            Entry(id: "znhud", title: "ZN HUD", symbol: "rectangle.dashed", tint: .green, section: "Gaming", keywords: "floating guest game FPS RAM donor status draggable overlay") { AnyView(StrataHUDSettingsView()) },
            Entry(id: "steamgriddb", title: "SteamGridDB", symbol: "square.stack.3d.up", tint: .indigo, section: "Gaming", keywords: "artwork covers backgrounds api key automatic search steam grid") { AnyView(StrataSteamGridDBKeySettings()) },

            Entry(id: "extensions", title: "App Extensions", symbol: "puzzlepiece.extension", tint: .teal, section: "System", keywords: "extensions share widgets plugins helper") { AnyView(StrataExtensionsView(apps: sharedModel.apps)) },
            Entry(id: "sources", title: "Sources", symbol: "books.vertical", tint: .orange, section: "System", keywords: "sources repositories install altstore") { AnyView(LCSourcesView()) },
            Entry(id: "tweaks", title: "Tweaks", symbol: "wrench.and.screwdriver", tint: .pink, section: "System", keywords: "tweaks dylib inject") { AnyView(LCTweaksView()) },
            Entry(id: "libraryrepair", title: "Library Repair", symbol: "cross.case", tint: .orange, section: "System", keywords: "repair scan damaged broken apps orphan data library integrity") { AnyView(StrataLibraryRepairView()) },
            Entry(id: "runtime", title: "Runtime Manager", symbol: "shippingbox.fill", tint: .brown, section: "System", keywords: "runtime guests files backups restore containers hostjit") { if #available(iOS 16.0, *) { return AnyView(runtimeCenter) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "refresh", title: "Refresh", symbol: "arrow.triangle.2.circlepath", tint: .cyan, section: "System", keywords: "refresh sidestore expiry certificate vpn shortcut automation") { AnyView(StrataAutoRefreshSettings()) },
            Entry(id: "identity", title: "Signing Identity", symbol: "signature", tint: .mint, section: "System", keywords: "signing identity certificate localsigner keychain") { if #available(iOS 16.0, *) { return AnyView(StrataIdentitySettings()) } else { return AnyView(Text("Requires iOS 16 or later.")) } },
            Entry(id: "advanced", title: "Advanced", symbol: "gearshape.2", tint: .gray, section: "General", keywords: "advanced appearance silent switching hidden apps signing compatibility developer options") { AnyView(StrataAdvancedSettingsView()) },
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
        return entries.filter {
            $0.title.localizedCaseInsensitiveContains(text)
                || $0.keywords.localizedCaseInsensitiveContains(text)
                || $0.section.localizedCaseInsensitiveContains(text)
        }
    }

    @State private var selectedID: String? = "language"
    @State private var selectedSection = "General"
    @State private var controllerFocus = "dashboard"
    @State private var showingDetail = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                StrataSettingsBlueBackdrop()
                if showingDetail, let selectedID, entries.contains(where: { $0.id == selectedID }) {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Button {
                                showingDetail = false
                                controllerFocus = "dashboard"
                            } label: {
                                Label("Settings", systemImage: "chevron.left")
                                    .font(.system(size: 15, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Text(entries.first(where: { $0.id == selectedID })?.title ?? "Settings")
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            Button("Done", action: close)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.black)
                                .tint(Color.black)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .strataDetailHeaderGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), enabled: selectedID == "storage")
                        Divider().overlay(Color.white.opacity(0.42))
                        detailPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    dashboard
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onAppear {
            if let initialDestination, let entry = entries.first(where: { $0.id == initialDestination }) {
                selectedID = initialDestination
                selectedSection = entry.section
                showingDetail = true
            }
            bindSettingsController()
        }
        .onDisappear { settingsController.stop() }
        .environment(\.locale, Locale(identifier: strataLanguage))
        .environment(\.colorScheme, .light)
        // Settings typography: make inherited labels consistently stronger and easier to read.
        .environment(\.font, .body.weight(.semibold))
        .preferredColorScheme(.light)
        .background(LiveBoardOrientationLock(mask: homeScreenMode == "portrait" ? .portrait : .landscape, active: true))
        .alert("Launch", isPresented: Binding(get: { errorInfo != nil }, set: { if !$0 { errorInfo = nil } })) { Button("OK") { errorInfo = nil } } message: { Text(errorInfo ?? "") }
    }

    private var dashboard: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 600
            VStack(alignment: .leading, spacing: 12) {
                settingsHeader(compact: compact)

                if compact {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(sectionNames, id: \\.self) { section in
                                settingsCategoryTab(section, compact: true)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                } else {
                    HStack(spacing: 10) {
                        ForEach(sectionNames, id: \\.self) { section in
                            settingsCategoryTab(section, compact: false)
                        }
                    }
                    .padding(.horizontal, 22)
                }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(matches.filter { query.isEmpty ? $0.section == selectedSection : true }) { entry in
                            dashboardRow(entry)
                        }
                        if matches.filter({ query.isEmpty ? $0.section == selectedSection : true }).isEmpty {
                            Text(query.isEmpty ? "No settings in this category." : "No settings match “\\(query)”.")
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.78))
                                .frame(maxWidth: .infinity).padding(28)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 22)
                    .padding(.top, 4)
                    .padding(.bottom, 18)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.bottom, 8)
        }
    }

    private func settingsHeader(compact: Bool) -> some View {
        let identity = HStack(spacing: 12) {
            StrataSettingsIcon.image.resizable()
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(.title2.weight(.bold))
                Text("ZN’s Library · " + StrataVersion.display)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.78))
            }
        }
        let search = HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.black)
            TextField("Search settings", text: $query)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .accessibilityIdentifier("settings.search")
                .frame(maxWidth: compact ? .infinity : 250)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .strataLiquidGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        let done = Button { close() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.black)
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Done")
        .accessibilityIdentifier("settings.done")

        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        identity
                        Spacer(minLength: 4)
                        done
                    }
                    search.frame(maxWidth: .infinity)
                }
            } else {
                HStack(spacing: 12) {
                    identity
                    Spacer(minLength: 8)
                    search.frame(maxWidth: 300)
                    done
                }
            }
        }
        .padding(.horizontal, compact ? 16 : 22)
        .padding(.top, compact ? 10 : 16)
    }

    private func settingsCategoryTab(_ section: String, compact: Bool) -> some View {
        let active = selectedSection == section
        return Button {
            selectedSection = section
            query = ""
            controllerFocus = "dashboard"
        } label: {
            Text(section)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(active ? Color.white : Color(red: 0.06, green: 0.13, blue: 0.22))
                .frame(maxWidth: compact ? nil : .infinity)
                .frame(minWidth: compact ? 92 : 0)
                .padding(.vertical, 10)
                .background(active ? Color(red: 0.08, green: 0.30, blue: 0.53).opacity(0.76) : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(active ? 0.72 : 0.48), lineWidth: 1))
                .shadow(color: .black.opacity(active ? 0.16 : 0.07), radius: 7, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.category." + section.lowercased())
    }

    private var sectionNames: [String] { ["General", "Gaming", "System", "About"] }

    private func dashboardRow(_ entry: Entry) -> some View {
        Button {
            selectedID = entry.id
            selectedSection = entry.section
            showingDetail = true
            controllerFocus = "detail"
        } label: {
            HStack(spacing: 14) {
                Image(systemName: entry.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(entry.tint)
                    .frame(width: 42, height: 42)
                    .background(entry.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color(red: 0.04, green: 0.10, blue: 0.18))
                    Text(entry.section)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.20, green: 0.29, blue: 0.39))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .strataLiquidGlass(in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.row." + entry.id)
    }

    private var detailPane: some View {
        Group {
            if let selectedID,
               ["storage", "runtime", "framegen", "jit"].contains(selectedID),
               entries.contains(where: { $0.id == selectedID }) {
                // Preserve nested navigation for settings screens that contain NavigationLinks.
                NavigationView {
                    destination(selectedID).id(selectedID)
                }
                .navigationViewStyle(StackNavigationViewStyle())
            } else {
                destination(selectedID ?? "")
                    .id(selectedID ?? "settings")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .strataTransparentScrollBackground()
    }

    private var languageDetail: some View {
        Form {
            Section("Language") {
                Picker("Language", selection: $strataLanguage) {
                    Text("English").tag("en")
                    Text("မြန်မာ").tag("my")
                }.pickerStyle(.segmented).accessibilityIdentifier("settings.language")
            }
        }
        .strataTransparentScrollBackground()
    }

    private var multitaskingDetail: some View {
        Form {
            Section("Multitasking") {
                Toggle(isOn: $keepGuestAlive) { row("Keep running app alive", symbol: "moon.zzz.fill", tint: .teal) }
                Toggle(isOn: $seamlessSwitching) { row("Seamless app switching", symbol: "rectangle.stack.fill", tint: .indigo) }
                Toggle(isOn: $resumeAfterSystemClose) { row("Reopen app after iOS closes it", symbol: "arrow.uturn.backward.circle.fill", tint: .green) }
            }
        }
        .strataTransparentScrollBackground()
    }

    private var homeScreenModeDetail: some View {
        Form {
            Section("Home Screen Mode") {
                Picker("Orientation", selection: $homeScreenMode) {
                    Text("Landscape").tag("landscape")
                    Text("Portrait").tag("portrait")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.homeScreenMode.orientation")
                Text("Applies the selected orientation to the Home Screen, Live Board and Multitask interface. The setting is saved automatically.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .strataTransparentScrollBackground()
        .onAppear { LiveBoardOrientation.setGuestOrientation(mode: "library", window: nil) }
        .onChange(of: homeScreenMode) { _ in
            LiveBoardOrientation.setGuestOrientation(mode: "library", window: nil)
        }
    }

    @ViewBuilder private func destination(_ id: String) -> some View {
        if let entry = entries.first(where: { $0.id == id }) { entry.destination() }
    }

    /// D-pad navigation moves through Settings dashboard entries while this sheet is active.
    private func bindSettingsController() {
        settingsController.onCommand = { command in
            let ids = entries.map { $0.id }
            let index = ids.firstIndex(of: selectedID ?? "") ?? 0
            switch command {
            case .up:
                if controllerFocus == "dashboard" {
                    selectedID = ids[max(0, index - 1)]
                    selectedSection = entries[max(0, index - 1)].section
                } else {
                    NotificationCenter.default.post(name: .strataControllerMoveFocus, object: "up")
                }
            case .down:
                if controllerFocus == "dashboard" {
                    selectedID = ids[min(ids.count - 1, index + 1)]
                    selectedSection = entries[min(ids.count - 1, index + 1)].section
                } else {
                    NotificationCenter.default.post(name: .strataControllerMoveFocus, object: "down")
                }
            case .left:
                controllerFocus = "dashboard"
                showingDetail = false
                NotificationCenter.default.post(name: .strataControllerDeactivateFocus, object: nil)
            case .right:
                if controllerFocus == "dashboard" {
                    controllerFocus = "detail"
                    showingDetail = true
                    NotificationCenter.default.post(name: .strataControllerEnterFocus, object: selectedID)
                }
            case .confirm:
                if controllerFocus == "dashboard" {
                    controllerFocus = "detail"
                    showingDetail = true
                    NotificationCenter.default.post(name: .strataControllerEnterFocus, object: selectedID)
                } else {
                    NotificationCenter.default.post(name: .strataControllerActivateFocus, object: selectedID)
                }
            case .back:
                if controllerFocus == "detail" {
                    controllerFocus = "dashboard"
                    showingDetail = false
                    NotificationCenter.default.post(name: .strataControllerDeactivateFocus, object: nil)
                } else { close() }
            default:
                break
            }
        }
        settingsController.start()
    }

    private func openManagement() {
        close()
        NotificationCenter.default.post(name: .strataOpenAppManagement, object: nil)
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

/// A dedicated iOS-style Settings gear icon shared by the Settings header
/// and the built-in Settings app tile. It is intentionally not the ZN app icon.
enum StrataSettingsIcon {
    static let uiImage: UIImage = {
        let size = CGSize(width: 180, height: 180)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [
                UIColor(red: 0.72, green: 0.75, blue: 0.79, alpha: 1).cgColor,
                UIColor(red: 0.39, green: 0.42, blue: 0.47, alpha: 1).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let configuration = UIImage.SymbolConfiguration(pointSize: 112, weight: .medium)
            if let gear = UIImage(systemName: "gearshape.fill", withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                gear.draw(in: CGRect(x: 34, y: 34, width: 112, height: 112))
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

 
// ZN Game Optimization — host-only policy and allowlisted cache maintenance.
// No guest renderer, game files, saves, JIT or shader cache mutation.
@MainActor enum ZNGameOptimization {
    static let profileKey = "ZNGameOptimizationProfileV1"
    static let overridesKey = "ZNGameOptimizationOverridesV1"
    static let cleanupKey = "ZNAutoCacheCleanupV1"
    static let requestKey = "ZNOptimizationAutoGameModeV1"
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
        sweepOldSnapshots()
    }
    static func cleanNow() {
        NotificationCenter.default.post(name: LiveBoardArtworkStore.trimNotification, object: nil)
        LiveBoardIconStore.invalidate()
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
            Section { Text("iOS manages application memory dynamically. Frame Generation remains available for compatible Metal surfaces; no FPS or memory-limit increase is guaranteed.") }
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

/// Advanced-only preferences. Core JIT, memory, storage, certificate and signing
/// controls live in their dedicated Settings destinations to avoid duplicate rows.
private struct StrataAdvancedSettingsView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage("LCFrameShortcutIcons") private var frameShortIcons = false
    @AppStorage("LCSwitchAppWithoutAsking") private var silentSwitchApp = false
    @AppStorage("LCOpenWebPageWithoutAsking") private var silentOpenWebPage = false
    @AppStorage("LCDontSignApp", store: LCUtils.appGroupUserDefault) private var dontSignApp = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) private var strictHiding = false
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @AppStorage("LCSelected32BitEmulator", store: LCUtils.appGroupUserDefault) private var selected32BitEmulator = ""

    var body: some View {
        Form {
            Section("Interface") {
                Toggle("Dynamic app icon colors", isOn: $dynamicColors)
                if #available(iOS 18.0, *) {
                    Toggle("Dark mode app icon", isOn: $darkModeIcon)
                }
                Toggle("Frame shortcut icons", isOn: $frameShortIcons)
            }
            Section("App behavior") {
                Toggle("Switch apps without asking", isOn: $silentSwitchApp)
                Toggle("Open web pages without asking", isOn: $silentOpenWebPage)
                Toggle("Don't sign apps", isOn: $dontSignApp)
                if sharedModel.isHiddenAppUnlocked {
                    Toggle("Strict app hiding", isOn: $strictHiding)
                }
            }
            Section("Compatibility") {
                Picker("32-bit emulator", selection: $selected32BitEmulator) {
                    Text("Default").tag("")
                    ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                        Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath ?? "")
                    }
                }
            }
            Section {
                Text("JIT, Memory & Signing, Storage, Certificates, and App Identity are managed in their dedicated Settings pages.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Organized settings")
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}


/// Light Wii U-inspired blue wallpaper shared visually with the Switchboard.
private struct StrataSettingsBlueBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [
                Color(red: 0.035, green: 0.30, blue: 0.58),
                Color(red: 0.04, green: 0.52, blue: 0.76),
                Color(red: 0.20, green: 0.72, blue: 0.86)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.075)).frame(width: 210).offset(x: -145, y: -250)
            Circle().fill(.white.opacity(0.06)).frame(width: 145).offset(x: 155, y: -110)
            Circle().fill(.white.opacity(0.065)).frame(width: 280).offset(x: 170, y: 280)
            Circle().fill(.white.opacity(0.045)).frame(width: 110).offset(x: -150, y: 330)
            LinearGradient(colors: [.white.opacity(0.16), .clear, .white.opacity(0.035)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .ignoresSafeArea()
    }
}
