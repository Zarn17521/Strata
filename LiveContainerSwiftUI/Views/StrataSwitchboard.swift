import SwiftUI
import Darwin

struct StrataSwitchboard: View {
    let apps: [LCAppModel]
    let launch: (LCAppModel) -> Void
    let manage: (LCAppModel) -> Void
    let openInterface: () -> Void
    let openManagement: () -> Void
    var canAddGame: Bool = true
    private let addGameKey = "__zn_library_add_game__"
    var launchWithJIT: ((LCAppModel) -> Void)? = nil
    var launchMultitask: ((LCAppModel) -> Void)? = nil
    var launchInGameMode: ((LCAppModel) -> Void)? = nil
    var launchInGameModeWithJIT: ((LCAppModel) -> Void)? = nil
    var launchWithMetalHUD: ((LCAppModel) -> Void)? = nil
    @StateObject private var controller = LiveBoardControllerInput()
    @StateObject private var artwork = LiveBoardArtworkStore()
    @ObservedObject private var customization = LiveBoardAppCustomization.shared
    @AppStorage("LiveBoardModeLibraries", store: LCUtils.appGroupUserDefault) private var savedLibrary = "{}"
    @AppStorage("ZNLibraryPresentation", store: LCUtils.appGroupUserDefault) private var presentation = "Switchboard"
    @State private var selectedKey = ""
    @AppStorage(StrataLauncherOrder.key, store: LCUtils.appGroupUserDefault) private var launcherOrder = "[]"
    @AppStorage("StrataSwitchboardGameRotation", store: LCUtils.appGroupUserDefault) private var gameRotationEnabled = false
    @AppStorage("StrataGameRotationPerApp", store: LCUtils.appGroupUserDefault) private var gameRotationPerApp = "{}"
    @State private var category: String?
    @State private var editingLibrary = false
    @State private var newCategory = ""
    @State private var visible = false
    @AppStorage("ZNLastSeenWhatsNew", store: LCUtils.appGroupUserDefault) private var lastSeenWhatsNew = ""
    @State private var showingWhatsNew = false
    @State private var busy = false
    @State private var dockRefreshToken = 0
    @State private var pendingLaunch: Task<Void, Never>?
    @State private var thermalConstrained = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    @State private var showingJITSettings = false
    @State private var showingFrameGenSettings = false
    @State private var showingMemorySettings = false
    @State private var informationPage: ZNLibraryInformationPage?
    @State private var choosingCover = false
    @State private var onlineArtwork: StrataArtworkOnlineRequest?
    @State private var coverKey = ""
    @State private var artworkError: String?
    @State private var appOptionsApp: LiveBoardAppearanceSelection?
    @State private var appSettingsApp: LiveBoardAppearanceSelection?
    @State private var pendingAppOptionsAction: (() -> Void)?
    @State private var shortcutProfilesApp: LiveBoardAppearanceSelection?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var libraries: [String: LiveBoardModeLibrary] { LiveBoardLibraryCache.decode(savedLibrary) }
    @AppStorage(LiveBoardSharedCategories.enabledKey, store: LCUtils.appGroupUserDefault) private var universalCategories = true
    @AppStorage("LiveBoardConsoleSounds", store: LCUtils.appGroupUserDefault) private var sounds = true
    @AppStorage("ZNBetaLowMemory", store: LCUtils.appGroupUserDefault) private var lowMemory = false
    @AppStorage("StrataSwitchboardAMOLEDDark", store: LCUtils.appGroupUserDefault) private var darkMode = false
    @AppStorage("StrataLanguage", store: LCUtils.appGroupUserDefault) private var strataLanguage = "en"
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) private var jitProvider = JITEnablerType.BuiltIn.rawValue
    @AppStorage("StrataFrameGenApps", store: LCUtils.appGroupUserDefault) private var frameGenSettings = "{}"
    @AppStorage("ZN_RAM_DONOR_APPS", store: LCUtils.appGroupUserDefault) private var ramDonorApps = "{}"
    @AppStorage("ZN_GAME_MODE_ENABLED", store: LCUtils.appGroupUserDefault) private var gameModeEnabled = false
    private var builtInJITEnabled: Bool { _ = dockRefreshToken; return jitProvider == JITEnablerType.BuiltIn.rawValue && (selected?.uiIsJITNeeded ?? false) }
    private var frameGenEnabled: Bool {
        guard let app = selected else { return false }
        let settings = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(frameGenSettings.utf8))) ?? [:]
        return settings[liveBoardAppKey(app)]?["mode"].map { $0 != "off" } ?? false
    }
    private var ramDonorEnabled: Bool {
        guard let app = selected else { return false }
        let settings = (try? JSONDecoder().decode([String: Bool].self, from: Data(ramDonorApps.utf8))) ?? [:]
        return settings[app.bundleIdentifier] ?? false
    }
    private var foreground: Color { darkMode ? .white : .black }
    private var background: Color { darkMode ? .black : .white }
    private var buttonSurface: Color { darkMode ? Color(white: 0.13) : Color(white: 0.92) }
    private var tilePlaceholder: Color { darkMode ? Color(white: 0.10) : Color(white: 0.95) }
    @StateObject private var audio = LiveBoardNavigationAudio()
    private var library: LiveBoardModeLibrary { _ = universalCategories; return LiveBoardSharedCategories.library(libraries, mode: "switchboard") }
    private var filtered: [LCAppModel] {
        let state = library
        let ordered = StrataLauncherOrder.apply(apps, order: launcherOrder)
        return ordered.filter { !state.hidden.contains(liveBoardAppKey($0)) && (category == nil || state.assignments[liveBoardAppKey($0)] == category) }
    }
    private var selected: LCAppModel? {
        if selectedKey == addGameKey { return nil }
        return filtered.first { liveBoardAppKey($0) == selectedKey } ?? filtered.first
    }
    private func orderedPageKeys(_ items: [LCAppModel]) -> [String] {
        let games = items.map(liveBoardAppKey)
        // Match the visual grid: Launcher first, then games, then Add Game.
        return games + (canAddGame ? [addGameKey] : [])
    }
    private func reconcileSelection(_ keys: [String], preferNewGame: Bool = false) {
        let orderedKeys = keys + (canAddGame ? [addGameKey] : [])
        if !keys.contains(selectedKey) && !(canAddGame && selectedKey == addGameKey) {
            selectedKey = orderedKeys.first ?? ""
        }
    }
    private func addGame() {
        guard canAddGame, !busy else { return }
        controller.stop()
        openManagement()
    }
    private func update(_ change: (inout LiveBoardModeLibrary) -> Void) {
        var all = libraries; var state = library; change(&state); LiveBoardSharedCategories.store(state, mode: "switchboard", into: &all)
        if let data = try? JSONEncoder().encode(all), let value = String(data: data, encoding: .utf8) { savedLibrary = value }
    }
    private func switchboardMainView(_ geo: GeometryProxy) -> AnyView {
            // Nintendo Switch-style horizontal game shelf. Swipe to navigate games.
            let landscape = geo.size.width > geo.size.height
            let margin = landscape ? CGFloat(16) : max(16, geo.safeAreaInsets.leading + 12)
            let tile = max(96, min(geo.size.height * 0.46, geo.size.width - margin * 2 - 10))
            let items = filtered
        return AnyView(
            ZStack {
                // Pure black OLED pixels in dark mode, pure white in light mode.
                background.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 0) {
                    statusBar.padding(.horizontal, margin).padding(.top, 10)
                    // Optional library categories sit directly below the system header.
                    categoryStrip.padding(.horizontal, margin).padding(.top, 4)
                    Spacer(minLength: 4)
                    libraryContent(items: items, tile: tile, width: geo.size.width - margin * 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if filtered.isEmpty && !canAddGame {
                        Text("No apps here. Add apps or change this category.")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, margin)
                    }
                    Spacer(minLength: 4)
                    Divider().overlay(foreground.opacity(0.15))
                    HStack(spacing: 5) {
                        dockAction("Frame Gen", symbol: "square.stack.3d.up.fill", tint: Color.blue, isOn: frameGenEnabled) { toggleFrameGeneration() }
                        dockAction("JIT", symbol: "bolt.fill", tint: Color.orange, isOn: builtInJITEnabled) { toggleBuiltInJIT() }
                        dockAction("Game Mode", symbol: "gamecontroller.fill", tint: Color.green, isOn: gameModeEnabled) { gameModeEnabled.toggle() }
                        dockAction("RAM Donor", symbol: "memorychip.fill", tint: Color.purple, isOn: ramDonorEnabled) { toggleRAMDonor() }
                        dockAction("Game Rotation", symbol: selected.map { rotationMode(for: $0) == "landscape" ? "iphone.landscape" : "iphone" } ?? "iphone", tint: Color.pink, isOn: selected.map { rotationMode(for: $0) == "landscape" } ?? false) { if let app = selected { setRotationMode(rotationMode(for: app) == "landscape" ? "auto" : "landscape", for: app) } }
                        Spacer(minLength: 3)
                        Button { if let app = selected { activate(app) } } label: {
                            Label("Launch Game", systemImage: "rocket.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 46)
                                .background(LinearGradient(colors: [Color.blue, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                                .shadow(color: Color.blue.opacity(0.3), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain)
                        .disabled(selected == nil || busy)
                        .accessibilityIdentifier("switchboard.launchGame")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, margin)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(foreground.opacity(0.12), lineWidth: 1))
                    .padding(.horizontal, margin)
                    .animation(.spring(response: 0.32, dampingFraction: 0.78), value: launcherOrder)

                    if controller.connected {
                        HStack(spacing: 18) {
                            Label("Options", systemImage: controller.detailsSymbol)
                            Label("Open", systemImage: controller.confirmSymbol)
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, margin)
                        .padding(.bottom, 4)
                    }
                }

            }
        )
    }

    var body: some View {
        GeometryReader { geo in
            switchboardMainView(geo)
        }.foregroundStyle(foreground)
        .environment(\.locale, Locale(identifier: strataLanguage))
        .preferredColorScheme(darkMode ? .dark : .light)
        .onChange(of: selectedKey) { _ in
            if sounds && phase == .active && visible && !busy { audio.play() }
        }
        .onAppear {
            if presentation != "Switchboard" { presentation = "Switchboard" }
            visible = true
            if !busy && phase == .active { artwork.resumeDecoding() }
            reconcileSelection(filtered.map(liveBoardAppKey))
            if lastSeenWhatsNew != ZNWhatsNewView.releaseID { showingWhatsNew = true } else { bind() }
        }
        .onDisappear {
            visible = false
            cancelPendingLaunch()
            controller.stop()
            audio.stop()
            trimPresentationCaches(pause: true)
        }
        .onChange(of: phase) { value in
            if value == .active { busy = false; artwork.resumeDecoding(); bind() }
            else {
                cancelPendingLaunch()
                controller.stop()
                audio.stop()
                trimPresentationCaches(pause: true)
                ZNGameOptimization.sweepOldSnapshots()
            }
        }
        .onChange(of: lowMemory) { _ in trimPresentationCaches(pause: busy || !visible || phase != .active) }
        .onChange(of: filtered.map(liveBoardAppKey)) { keys in
            reconcileSelection(keys)
        }
        .onReceive(Timer.publish(every: 5, tolerance: 1, on: .main, in: .common).autoconnect()) { _ in
            // Poll only while the launcher is foregrounded; guest-game RAM is not controlled here.
            guard visible && phase == .active && !busy else { return }
            artwork.refreshMemoryPressure()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalConstrained = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            if thermalConstrained {
                if ProcessInfo.processInfo.thermalState == .critical { audio.stop() }
                trimPresentationCaches(pause: busy || !visible || phase != .active)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // Evict transient launcher data and invalidate queued decode results.
            // Keep the visible library usable so it can reload artwork on demand.
            controller.stop()
            audio.stop()
            trimPresentationCaches(pause: busy || !visible || phase != .active)
            if visible && phase == .active && !busy { bind() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveBoardArtworkStore.trimNotification)) { _ in
            trimPresentationCaches(pause: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveBoardControllerInput.pauseNotification)) { _ in controller.stop() }
        .onReceive(NotificationCenter.default.publisher(for: LiveBoardControllerInput.resumeNotification)) { _ in
            cancelPendingLaunch()
            busy = false
            if visible && phase == .active { artwork.resumeDecoding(); bind() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveBoardControllerInput.launchFailedNotification)) { _ in
            cancelPendingLaunch()
            busy = false
            if visible && phase == .active { artwork.resumeDecoding(); bind() }
        }
        .sheet(isPresented: $showingWhatsNew, onDismiss: {
            lastSeenWhatsNew = ZNWhatsNewView.releaseID
            bind()
        }) {
            NavigationView {
                ZNWhatsNewView().toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Continue") { showingWhatsNew = false }
                    }
                }
            }.navigationViewStyle(.stack)
        }
        .fullScreenCover(item: $informationPage, onDismiss: bind) { page in
            ZNLibraryInformationView(page: page, darkMode: darkMode)
                .preferredColorScheme(darkMode ? .dark : .light)
        }
        .fullScreenCover(isPresented: $showingJITSettings, onDismiss: bind) {
            LiveBoardJITSetup()
                .preferredColorScheme(darkMode ? .dark : .light)
        }
        .sheet(isPresented: $showingFrameGenSettings, onDismiss: bind) {
            NavigationView {
                StrataFrameGenSettings(apps: apps, selected: selected)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingFrameGenSettings = false } } }
            }.navigationViewStyle(.stack)
                .preferredColorScheme(darkMode ? .dark : .light)
        }
        .sheet(isPresented: $showingMemorySettings, onDismiss: bind) {
            NavigationView {
                StrataMemorySettings()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingMemorySettings = false } } }
            }.navigationViewStyle(.stack)
                .preferredColorScheme(darkMode ? .dark : .light)
        }
        .sheet(isPresented: $choosingCover, onDismiss: bind) {
            LiveBoardWallpaperPicker { image in
                if let image { do { try artwork.save(image, for: coverKey, kind: .cover, mode: "switchboard") } catch { artworkError = error.localizedDescription } }
                choosingCover = false
            }
        }
        .sheet(item: $onlineArtwork, onDismiss: bind) { request in
            StrataSteamGridDBArtworkSearch(title: request.title, background: false) { image in
                do { try artwork.save(image, for: request.key, kind: .cover, mode: "switchboard") }
                catch { artworkError = error.localizedDescription }
                onlineArtwork = nil
            }
        }
        .sheet(item: $appSettingsApp, onDismiss: bind) { selection in
            appSettingsSheet(selection)
        }
        .sheet(item: $appOptionsApp, onDismiss: {
            let action = pendingAppOptionsAction
            pendingAppOptionsAction = nil
            if let action { action() } else { bind() }
        }) { selection in
            appOptionsSheet(selection)
        }
        .sheet(item: $shortcutProfilesApp, onDismiss: bind) { selection in
            LiveBoardShortcutProfilesSheet(app: selection.app) { action in
                launchShortcut(selection.app, action)
            }
        }
        .alert("Artwork", isPresented: Binding(get: { artworkError != nil }, set: { if !$0 { artworkError = nil } })) { Button("OK") { artworkError = nil } } message: { Text(artworkError ?? "") }
        .onChange(of: canAddGame) { _ in reconcileSelection(filtered.map(liveBoardAppKey)) }
        .sheet(isPresented: $editingLibrary, onDismiss: bind) {
            NavigationView {
                Form {
                    Section("Categories") {
                        HStack { TextField("New category", text: $newCategory); Button("Add") { update { _ = $0.addCategory(newCategory) }; newCategory = "" } }
                        ForEach(library.categories, id: \.self) { value in HStack { Text(value); Spacer(); Button("Remove") { update { $0.removeCategory(value) }; if category == value { category = nil } } } }
                    }
                    Section { Toggle("Navigation sounds", isOn: $sounds) }
                    Section("Hidden apps") {
                        ForEach(apps.filter { library.hidden.contains(liveBoardAppKey($0)) }, id: \.self) { app in
                            Button("Show \(customization.name(app))") { update { _ = $0.hidden.remove(liveBoardAppKey(app)) } }
                        }
                    }
                }.navigationTitle("Switchboard Library")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editingLibrary = false } } }
            }
        }.onChange(of: editingLibrary) { value in if value { controller.stop() } }
    }
    /// Nintendo Switch-style horizontal game shelf.
    @ViewBuilder private func libraryContent(items: [LCAppModel], tile: CGFloat, width: CGFloat) -> some View {
        // Double the previous 104–148 pt shelf artwork while keeping it scrollable.
        let iconSide = min(148, max(104, width * 0.24))
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: 22) {
                ForEach(items, id: \.self) { app in
                    let key = liveBoardAppKey(app)
                    let isSelected = selectedKey == key
                    VStack(spacing: 9) {
                        LiveBoardIconImage(app: app, dark: darkMode)
                            .frame(width: iconSide, height: iconSide)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : foreground.opacity(0.12),
                                                  lineWidth: isSelected ? 4 : 1)
                            }
                            .shadow(color: isSelected ? Color.accentColor.opacity(0.34) : .black.opacity(0.16),
                                    radius: isSelected ? 14 : 8, y: isSelected ? 6 : 4)
                            .scaleEffect(isSelected ? 1.045 : 1)
                            .overlay {
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(colors: [Color.accentColor.opacity(0.95), Color.accentColor.opacity(0.28)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                        lineWidth: isSelected ? 2 : 0
                                    )
                                    .shadow(color: Color.accentColor.opacity(isSelected ? 0.38 : 0), radius: 9)
                            }
                            .animation(.spring(response: 0.34, dampingFraction: 0.72), value: isSelected)
                            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .gesture(
                                LongPressGesture(minimumDuration: 0.48)
                                    .exclusively(before: TapGesture())
                                    .onEnded { result in
                                        guard !busy else { return }
                                        selectedKey = key
                                        switch result {
                                        case .first:
                                            controller.stop()
                                            appOptionsApp = LiveBoardAppearanceSelection(app: app)
                                        case .second:
                                            break
                                        }
                                    }
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel(customization.name(app))
                            .accessibilityHint("Tap to select. Drag to reorder. Touch and hold for app options.")
                            .accessibilityAction { selectedKey = key }
                        Text(customization.name(app))
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: iconSide + 8)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("switchboard.gameTile." + key)
                }
                if canAddGame {
                    VStack(spacing: 9) {
                        Button(action: addGame) {
                            Image(systemName: "plus")
                                .font(.system(size: 34, weight: .medium))
                                .foregroundStyle(foreground)
                                .frame(width: iconSide, height: iconSide)
                                .background(buttonSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(foreground.opacity(0.16), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        Text("Add Game")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(foreground)
                    }
                }
            }
            .padding(.horizontal, max(18, (width - iconSide) / 2))
            .frame(minHeight: max(190, iconSide + 54))
            .animation(.spring(response: 0.38, dampingFraction: 0.78), value: launcherOrder)
        }
        .accessibilityIdentifier("switchboard.gameShelf")
    }

    private func gameTile(_ app: LCAppModel, size tile: CGFloat) -> some View {
        let key = liveBoardAppKey(app)
        let isSelected = selected.map(liveBoardAppKey) == key
        let radius = tile * 0.035

        // The title must stay outside the context-menu source view.
        // Otherwise UIKit lifts the title together with the artwork, causing
        // the duplicated title to overlap STRATA during a long press.
        return VStack(spacing: 8) {
            Text(customization.name(app))
                .font(.system(size: max(15, tile * 0.075), weight: .bold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: tile + 10)
                .opacity(isSelected ? 1 : 0)

            // Long press raises only this cover button (including its border).
            Button {
                if selectedKey == key { activate(app) } else { selectedKey = key }
            } label: {
                ZStack {
                    tilePlaceholder
                    LiveBoardCoverImage(store: artwork, key: key, app: app, darkMode: darkMode)
                }
                .frame(width: tile, height: tile)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .padding(5)
                .overlay(
                    RoundedRectangle(cornerRadius: radius + 5, style: .continuous)
                        .strokeBorder(foreground, lineWidth: isSelected ? 3 : 0)
                )
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                .scaleEffect(isSelected ? 1.0 : 0.93)
                .opacity(isSelected ? 1.0 : 0.80)
                .animation((reduceMotion || lowMemory || thermalConstrained) ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(customization.name(app))
            .accessibilityIdentifier("switchboard.tile." + key)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                    guard !busy else { return }
                    controller.stop()
                    selectedKey = key
                    appOptionsApp = LiveBoardAppearanceSelection(app: app)
                }
            )
            .accessibilityHint("Tap to launch or select. Touch and hold for app options.")
        }
        .frame(width: tile + 10)
    }

    @ViewBuilder private func appOptions(_ app: LCAppModel, perform: @escaping (@escaping () -> Void) -> Void) -> some View {
        let key = liveBoardAppKey(app)
                Section("Game Rotation") {
                    Picker("Orientation", selection: Binding(
                        get: { rotationMode(for: app) },
                        set: { setRotationMode($0, for: app) }
                    )) {
                        Text("Auto").tag("auto")
                        Text("Portrait").tag("portrait")
                        Text("Landscape").tag("landscape")
                    }
                    .pickerStyle(.segmented)
                }
                Button("Launch default shortcut", systemImage: "play.fill") {
                    perform { launchShortcut(app, LiveBoardShortcutProfiles.defaultProfile(for: app)?.action ?? .normal) }
                }
                if !(app.appInfo is StrataPhoneAppInfo) && !(app.appInfo is BuiltInSideStoreAppInfo) {
                    Button("Shortcut Profiles…", systemImage: "square.stack.3d.up") { perform { controller.stop(); shortcutProfilesApp = LiveBoardAppearanceSelection(app: app) } }
                    if let launchWithJIT {
                        Button("Launch with JIT", systemImage: "bolt.fill") {
                            perform { prepareForLaunch(app, using: launchWithJIT) }
                        }
                    }
                    if let launchMultitask {
                        Button("Multitask", systemImage: "rectangle.on.rectangle") {
                            perform { prepareForLaunch(app, using: launchMultitask) }
                        }
                    }
                    if let launchInGameMode {
                        Button("Request Game Mode", systemImage: "gamecontroller.fill") {
                            perform { prepareForLaunch(app, using: launchInGameMode) }
                        }
                    }
                    if let launchInGameModeWithJIT {
                        Button("Request Game Mode + JIT", systemImage: "bolt.circle.fill") {
                            perform { prepareForLaunch(app, using: launchInGameModeWithJIT) }
                        }
                    }
                    if let launchWithMetalHUD {
                        Button("Launch with Metal HUD", systemImage: "gauge.with.dots.needle.67percent") {
                            perform { prepareForLaunch(app, using: launchWithMetalHUD) }
                        }
                    }
                }
                Button("App settings", systemImage: "gearshape") {
                    perform { controller.stop(); appSettingsApp = LiveBoardAppearanceSelection(app: app) }
                }
                Button("Choose cover artwork", systemImage: "photo") {
                    perform { coverKey = key; choosingCover = true; controller.stop() }
                }
                Button("Search cover on SteamGridDB", systemImage: "sparkles") {
                    perform { onlineArtwork = StrataArtworkOnlineRequest(key: key, title: customization.name(app), kind: .cover, mode: "switchboard"); controller.stop() }
                }
                StrataArrangeMenus(
                    app: app, visible: filtered, all: apps,
                    categories: library.categories, current: library.assignments[key]
                ) { value in update { $0.assignments[key] = value } }
                Button("Hide", systemImage: "eye.slash") {
                    perform { update { _ = $0.hidden.insert(key) } }
                }
    }

    private var statusBar: some View {
        HStack(spacing: 4) {
            // Match the monochrome app branding; the launcher wordmark
            // scales within its own space, leaving all three shortcuts tappable.
            HStack(spacing: 7) { Text("Zn’s Library") }
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(foreground)
                .frame(height: 44, alignment: .leading)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("switchboard.libraryWordmark")
            Spacer(minLength: 0)
            // Header shortcuts: Settings, appearance, then About Me.
            Button {
                controller.stop()
                NotificationCenter.default.post(name: .strataOpenSettings, object: nil)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 27, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(foreground)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open ZN Settings")
            .accessibilityIdentifier("switchboard.open.settings")
            Button {
                darkMode.toggle()
            } label: {
                Image(systemName: darkMode ? "moon.fill" : "sun.max.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(foreground)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(darkMode ? "Switch to Light Mode" : "Switch to Dark Mode")
            .accessibilityIdentifier("switchboard.toggle.darkMode")
            Button {
                openInformation(.about)
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 25, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(foreground)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel("About Me")
            .accessibilityIdentifier("switchboard.open.aboutMe")
        }
    }
    @ViewBuilder private func appOptionsSheet(_ selection: LiveBoardAppearanceSelection) -> some View {
        let content = NavigationView {
            ZStack {
                background.ignoresSafeArea()
                Form {
                    Section {
                        HStack(spacing: 14) {
                            LiveBoardIconImage(app: selection.app, dark: darkMode)
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(customization.name(selection.app))
                                    .font(.title3.weight(.bold))
                                Text("GAME & APP CONTROLS")
                                    .font(.caption2.weight(.semibold))
                                    .tracking(1.1)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        .listRowBackground(buttonSurface.opacity(0.55))
                    }
                    appOptions(selection.app, perform: { action in
                        pendingAppOptionsAction = action
                        appOptionsApp = nil
                    })
                }
                .background(background)
                .tint(darkMode ? .white : .black)
            }
            .navigationTitle("App Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { appOptionsApp = nil }
                }
            }
        }.navigationViewStyle(.stack)
            .preferredColorScheme(darkMode ? .dark : .light)
        if #available(iOS 16.0, *) {
            content.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        } else {
            content
        }
    }

    @ViewBuilder private func appSettingsSheet(_ selection: LiveBoardAppearanceSelection) -> some View {
        let content = NavigationView {
            LCAppSettingsView(model: selection.app)
                .navigationTitle(customization.name(selection.app))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { appSettingsApp = nil } } }
        }.navigationViewStyle(.stack)
            .preferredColorScheme(darkMode ? .dark : .light)
        if #available(iOS 16.0, *) {
            content.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        } else {
            content
        }
    }

    private func dockAction(_ title: String, symbol: String, tint: Color, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .bold)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isOn ? tint : foreground.opacity(0.48))
                Text(title).font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.72)
                    .foregroundStyle(foreground.opacity(isOn ? 1 : 0.58))
            }
            .frame(minWidth: 55, maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isOn ? tint.opacity(darkMode ? 0.22 : 0.13) : buttonSurface.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isOn ? tint.opacity(0.75) : foreground.opacity(0.07), lineWidth: isOn ? 1.2 : 0.7))
            .shadow(color: isOn ? tint.opacity(0.22) : .clear, radius: 7, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "On" : "Off")
        .disabled(busy)
    }

    private var categoryStrip: some View {
        // Categories retain their own row; AMOLED controls live in the header.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                Button("All") { category = nil }.opacity(category == nil ? 1 : 0.55)
                ForEach(library.visibleCategories(apps), id: \.self) { value in
                    Button(value) { category = value }.opacity(category == value ? 1 : 0.55)
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
        }
    }
    private func toggleBuiltInJIT() {
        guard let app = selected else { openJITSettings(); return }
        if builtInJITEnabled {
            app.uiIsJITNeeded = false
        } else {
            jitProvider = JITEnablerType.BuiltIn.rawValue
            app.uiIsJITNeeded = true
        }
        // LCAppModel is not observed directly by the switchboard; explicitly
        // invalidate the dock so its active state updates immediately.
        dockRefreshToken &+= 1
    }
    private func rotationMode(for app: LCAppModel) -> String {
        let settings = (try? JSONDecoder().decode([String: String].self, from: Data(gameRotationPerApp.utf8))) ?? [:]
        return settings[liveBoardAppKey(app)] ?? "auto"
    }
    private func setRotationMode(_ mode: String, for app: LCAppModel) {
        var settings = (try? JSONDecoder().decode([String: String].self, from: Data(gameRotationPerApp.utf8))) ?? [:]
        settings[liveBoardAppKey(app)] = mode
        if let data = try? JSONEncoder().encode(settings), let value = String(data: data, encoding: .utf8) {
            gameRotationPerApp = value
        }
    }
    private func toggleRAMDonor() {
        guard let app = selected else { return }
        var settings = (try? JSONDecoder().decode([String: Bool].self, from: Data(ramDonorApps.utf8))) ?? [:]
        settings[app.bundleIdentifier] = !(settings[app.bundleIdentifier] ?? false)
        if let data = try? JSONEncoder().encode(settings), let value = String(data: data, encoding: .utf8) {
            ramDonorApps = value
        }
    }
    private func toggleFrameGeneration() {
        guard let app = selected else { return }
        var all = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(frameGenSettings.utf8))) ?? [:]
        let key = liveBoardAppKey(app)
        var entry = all[key] ?? [:]
        entry["mode"] = frameGenEnabled ? "off" : "2x"
        if entry["sourceFPS"] == nil { entry["sourceFPS"] = "0" }
        if entry["adaptive"] == nil { entry["adaptive"] = "1" }
        all[key] = entry
        if let data = try? JSONEncoder().encode(all), let value = String(data: data, encoding: .utf8) { frameGenSettings = value }
    }
    private func openJITSettings() {
        controller.stop()
        showingJITSettings = true
    }
    private var jitShortcut: some View {
        Image(systemName: builtInJITEnabled ? "bolt.fill" : "bolt.slash")
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(builtInJITEnabled ? foreground : foreground.opacity(0.4))
            .frame(width: 50, height: 50)
            .background(Circle().fill(buttonSurface))
            .contentShape(Circle())
            .gesture(
                LongPressGesture(minimumDuration: 0.55)
                    .exclusively(before: TapGesture())
                    .onEnded { result in
                        switch result {
                        case .first(let held): if held { openJITSettings() }
                        case .second: toggleBuiltInJIT()
                        }
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Automatic built-in JIT")
            .accessibilityValue(builtInJITEnabled ? "On" : "Off")
            .accessibilityHint("Tap to toggle automatic JIT. Hold for JIT setup.")
            .accessibilityAction { toggleBuiltInJIT() }
            .accessibilityAction(named: Text("Open JIT settings")) { openJITSettings() }
            .accessibilityIdentifier("switchboard.toggle.builtInJIT")
    }
    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 21, weight: .semibold)).foregroundStyle(foreground)
                .frame(width: 50, height: 50)
                .background(Circle().fill(buttonSurface))
        }.accessibilityLabel(label)
    }

    private func trimPresentationCaches(pause: Bool) {
        artwork.trimTransientImages(pause: pause)
        LiveBoardIconStore.invalidate()
        customization.trimTransientImages()
    }
    private func activate(_ app: LCAppModel) {
        // Game Mode is a persistent dock toggle; it never launches by itself.
        if gameModeEnabled, let launchInGameMode {
            prepareForLaunch(app, using: launchInGameMode)
        } else {
            prepareForLaunch(app, using: launch)
        }
    }
    private func launchShortcut(_ app: LCAppModel, _ action: LiveBoardShortcutAction) {
        switch action {
        case .normal: prepareForLaunch(app, using: launch)
        case .jit: if let launchWithJIT { prepareForLaunch(app, using: launchWithJIT) }
        case .multitask: if let launchMultitask { prepareForLaunch(app, using: launchMultitask) }
        case .gameMode: if let launchInGameMode { prepareForLaunch(app, using: launchInGameMode) }
        case .gameModeJIT: if let launchInGameModeWithJIT { prepareForLaunch(app, using: launchInGameModeWithJIT) }
        case .metalHUD: prepareForLaunch(app, using: launch) // Legacy profile fallback
        }
    }
    private func cancelPendingLaunch() {
        guard let pendingLaunch else { return }
        pendingLaunch.cancel()
        self.pendingLaunch = nil
        busy = false
    }

    private func prepareForLaunch(_ app: LCAppModel, using action: @escaping (LCAppModel) -> Void) {
        guard !busy, visible, phase == .active else { return }
        // Per-game orientation is saved by bundle/app key and applied to every
        // guest launched through LiveContainer. Auto releases the forced mask.
        let rotation = rotationMode(for: app)
        LiveBoardOrientation.setGuestOrientation(mode: rotation, window: nil)
        if app.bundleIdentifier.localizedCaseInsensitiveContains("nxnative") {
            if rotation == "auto" { unsetenv("DM_ROTATION") }
            else { setenv("DM_ROTATION", rotation, 1) }
        }
        busy = true
        controller.stop()
        audio.stop()
        let before = LCUtils.strataLauncherMemorySample()
        trimPresentationCaches(pause: true)
        pendingLaunch = Task { @MainActor in
            let remaining = await artwork.waitForLaunchDecodeDrain()
            guard !Task.isCancelled else { return }
            pendingLaunch = nil
            let after = LCUtils.strataLauncherMemorySample()
            saveLaunchMemorySample(before: before, after: after, pendingDecodes: remaining)
            // Decode stays paused until the existing return or failure signal.
            action(app)
        }
    }

    private func saveLaunchMemorySample(before: [AnyHashable: Any],
                                        after: [AnyHashable: Any], pendingDecodes: Int) {
        guard let root = LCSharedUtils.appGroupPath() else { return }
        let directory = root.appendingPathComponent("Library/StrataDiagnostics", isDirectory: true)
        let sample: [String: Any] = [
            "schema": 1, "sampledAt": Date().timeIntervalSince1970,
            "beforeTrim": before, "beforeHandoff": after, "pendingDecodes": pendingDecodes
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: sample) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent("launcher-memory.json"), options: .atomic)
    }

    private func changeCategory(_ delta: Int) {
        let categories = library.visibleCategories(apps)
        let count = categories.count + 1
        let current = category.flatMap { categories.firstIndex(of: $0).map { $0 + 1 } } ?? 0
        let index = (current + delta + count) % count
        category = index > 0 ? categories[index - 1] : nil
    }
    private func openInformation(_ page: ZNLibraryInformationPage) {
        guard !busy else { return }
        controller.stop()
        audio.stop()
        informationPage = page
    }
    private func bind() {
        guard visible, informationPage == nil, !showingWhatsNew, !showingJITSettings, !editingLibrary, !choosingCover, !busy else { return }
        controller.onCommand = { command in
            let items = filtered
            let keys = orderedPageKeys(items)
            let index = keys.firstIndex(of: selectedKey) ?? 0
            switch command {
            case .left: if index > 0 { selectedKey = keys[index - 1] }
            case .right: if index + 1 < keys.count { selectedKey = keys[index + 1] }
            case .confirm:
                if selectedKey == addGameKey { addGame() }
                else if let app = selected { activate(app) }
            case .details: audio.play(.confirm); if let app = selected { controller.stop(); manage(app) }
            case .previousSection: changeCategory(-1)
            case .nextSection: changeCategory(1)
            case .back: audio.play(.back); openInterface()
            default: break
            }
        }; controller.start()
    }
}

/// Keeps the currently displayed cover alive while a newly selected cover is
/// being decoded. A mapped image uses a neutral placeholder instead of briefly
/// falling back to the app icon, which caused the visible cover/icon flicker.
private struct LiveBoardCoverImage: View {
    @ObservedObject var store: LiveBoardArtworkStore
    let key: String
    let app: LCAppModel
    let darkMode: Bool
    var thumbnail = false
    var shelf = false
    @State private var lastReady: UIImage?

    var body: some View {
        let loaded = store.image(for: key, kind: .cover, mode: "switchboard", thumbnail: thumbnail, shelf: shelf)
        Group {
            if let image = loaded ?? lastReady {
                Image(uiImage: image).resizable().scaledToFill()
            } else if store.hasArtwork(for: key, kind: .cover, mode: "switchboard", thumbnail: thumbnail, shelf: shelf) {
                Rectangle().fill(darkMode ? Color(white: 0.10) : Color(white: 0.95))
            } else {
                LiveBoardIconImage(app: app, dark: darkMode).scaledToFit()
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: key) { _ in refresh() }
        .onChange(of: store.revision) { _ in refresh() }
    }

    private func refresh() {
        if let image = store.cachedImage(for: key, kind: .cover, mode: "switchboard", thumbnail: thumbnail, shelf: shelf) {
            lastReady = image
        } else if !store.hasArtwork(for: key, kind: .cover, mode: "switchboard", thumbnail: thumbnail, shelf: shelf) {
            // The app icon is already an available replacement when the game
            // has no custom image, so don't retain the previous game's cover.
            lastReady = nil
        }
    }
}



// MARK: - ZN's Library hand-drawn vector initials
private func znScaledPath(_ p: Path, in rect: CGRect) -> Path {
    p.applying(CGAffineTransform(a: rect.width / 100, b: 0, c: 0,
                                d: rect.height / 100, tx: rect.minX, ty: rect.minY))
}

struct ZNInitials: View {
    let darkMode: Bool
    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            ZStack(alignment: .topLeading) {
                ZNFantasyZ()
                    .fill(LinearGradient(
                        colors: darkMode
                            ? [Color(red: 1, green: 0.90, blue: 0.61),
                               Color(red: 0.85, green: 0.58, blue: 0.20)]
                            : [Color(red: 0.76, green: 0.45, blue: 0.09),
                               Color(red: 0.51, green: 0.29, blue: 0.06)],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: FillStyle(eoFill: true))
                    .frame(width: 32, height: 30)
                    .offset(x: 3, y: 12)
                ZNLinkCap()
                    .fill(LinearGradient(
                        colors: [Color(red: 0.32, green: 0.82, blue: 0.30),
                                 Color(red: 0.07, green: 0.42, blue: 0.18)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 19)
                    .rotationEffect(.degrees(-10))
                    .offset(x: -1, y: 0)
                Capsule()
                    .fill(Color(red: 0.95, green: 0.76, blue: 0.30))
                    .frame(width: 21, height: 2.5)
                    .rotationEffect(.degrees(-10))
                    .offset(x: 6, y: 14)
            }
            .frame(width: 38, height: 43, alignment: .topLeading)
            ZNFantasyN()
                .fill(LinearGradient(
                    colors: darkMode
                        ? [Color(red: 0.59, green: 0.96, blue: 0.78),
                           Color(red: 0.16, green: 0.67, blue: 0.46)]
                        : [Color(red: 0.11, green: 0.55, blue: 0.40),
                           Color(red: 0.04, green: 0.34, blue: 0.23)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 32, height: 30)
                .padding(.bottom, 1)
        }
        .accessibilityHidden(true)
    }
}

private struct ZNFantasyZ: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 5, y: 36))
        p.addQuadCurve(to: CGPoint(x: 20, y: 6), control: CGPoint(x: 14, y: 25))
        p.addLine(to: CGPoint(x: 91, y: 6))
        p.addLine(to: CGPoint(x: 100, y: 0))
        p.addLine(to: CGPoint(x: 91, y: 29))
        p.addLine(to: CGPoint(x: 85, y: 29))
        p.addLine(to: CGPoint(x: 87, y: 18))
        p.addLine(to: CGPoint(x: 77, y: 18))
        p.addLine(to: CGPoint(x: 28, y: 87))
        p.addLine(to: CGPoint(x: 91, y: 87))
        p.addLine(to: CGPoint(x: 99, y: 74))
        p.addLine(to: CGPoint(x: 97, y: 100))
        p.addLine(to: CGPoint(x: 4, y: 100))
        p.addLine(to: CGPoint(x: 11, y: 86))
        p.addLine(to: CGPoint(x: 66, y: 18))
        p.addLine(to: CGPoint(x: 29, y: 18))
        p.closeSubpath()
        // Small carved cuts like the supplied angular Z reference.
        p.move(to: CGPoint(x: 63, y: 51))
        p.addLine(to: CGPoint(x: 70, y: 45))
        p.addLine(to: CGPoint(x: 66, y: 59))
        p.closeSubpath()
        p.move(to: CGPoint(x: 50, y: 71))
        p.addLine(to: CGPoint(x: 56, y: 63))
        p.addLine(to: CGPoint(x: 55, y: 76))
        p.closeSubpath()
        return znScaledPath(p, in: rect)
    }
}

private struct ZNFantasyN: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addRect(CGRect(x: 10, y: 10, width: 14, height: 80))
        p.addRect(CGRect(x: 76, y: 10, width: 14, height: 80))
        p.move(to: CGPoint(x: 19, y: 10))
        p.addLine(to: CGPoint(x: 35, y: 10))
        p.addLine(to: CGPoint(x: 83, y: 89))
        p.addLine(to: CGPoint(x: 66, y: 89))
        p.closeSubpath()
        p.addRect(CGRect(x: 2, y: 5, width: 31, height: 8))
        p.addRect(CGRect(x: 3, y: 88, width: 31, height: 9))
        p.addRect(CGRect(x: 67, y: 5, width: 31, height: 8))
        p.addRect(CGRect(x: 67, y: 88, width: 31, height: 9))
        return znScaledPath(p, in: rect)
    }
}

private struct ZNLinkCap: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 14, y: 69))
        p.addCurve(to: CGPoint(x: 57, y: 18),
                   control1: CGPoint(x: 23, y: 38),
                   control2: CGPoint(x: 43, y: 14))
        p.addCurve(to: CGPoint(x: 92, y: 63),
                   control1: CGPoint(x: 73, y: 19),
                   control2: CGPoint(x: 89, y: 46))
        p.addQuadCurve(to: CGPoint(x: 73, y: 77),
                       control: CGPoint(x: 90, y: 78))
        p.addQuadCurve(to: CGPoint(x: 21, y: 78),
                       control: CGPoint(x: 44, y: 68))
        p.addQuadCurve(to: CGPoint(x: 4, y: 34),
                       control: CGPoint(x: 5, y: 65))
        p.addQuadCurve(to: CGPoint(x: 28, y: 52),
                       control: CGPoint(x: 18, y: 41))
        p.addLine(to: CGPoint(x: 14, y: 69))
        p.closeSubpath()
        return znScaledPath(p, in: rect)
    }
}


