import SwiftUI
import UIKit
import Darwin
import UniformTypeIdentifiers
import Network
import Combine

struct StrataSwitchboard: View {
    let apps: [LCAppModel]
    let launch: (LCAppModel) -> Void
    let manage: (LCAppModel) -> Void
    let openInterface: () -> Void
    let openManagement: () -> Void
    var canAddGame: Bool = true
    var orientationActive: Bool = true
    private let addGameKey = "__zn_library_add_game__"
    var launchWithJIT: ((LCAppModel) -> Void)? = nil
    var launchMultitask: ((LCAppModel) -> Void)? = nil
    var launchInGameMode: ((LCAppModel) -> Void)? = nil
    var launchInGameModeWithJIT: ((LCAppModel) -> Void)? = nil
    var launchWithMetalHUD: ((LCAppModel) -> Void)? = nil
    @StateObject private var controller = LiveBoardControllerInput()
    @StateObject private var networkStatus = LiveBoardNetworkStatus()
    @StateObject private var artwork = LiveBoardArtworkStore()
    @State private var statusBatteryLevel: Float = -1
    @State private var statusBatteryState: UIDevice.BatteryState = .unknown
    @State private var donorProviderConnected = false
    @State private var donorStatusExpanded = false
    private let donorStatusTimer = Timer.publish(every: 5, tolerance: 1, on: .main, in: .common).autoconnect()
    @ObservedObject private var customization = LiveBoardAppCustomization.shared
    @AppStorage("LiveBoardModeLibraries", store: LCUtils.appGroupUserDefault) private var savedLibrary = "{}"
    @AppStorage("ZNLibraryPresentation", store: LCUtils.appGroupUserDefault) private var presentation = "Switchboard"
    @AppStorage("ZNHomeScreenMode", store: LCUtils.appGroupUserDefault) private var homeScreenMode = "landscape"
    @State private var selectedKey = ""
    @State private var selectionHighlightVisible = true
    @State private var selectionHighlightToken = UUID()
    @State private var gridPage = 0
    @AppStorage(StrataLauncherOrder.key, store: LCUtils.appGroupUserDefault) private var launcherOrder = "[]"
    @State private var category = "Game"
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
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var libraries: [String: LiveBoardModeLibrary] { LiveBoardLibraryCache.decode(savedLibrary) }
    @AppStorage(LiveBoardSharedCategories.enabledKey, store: LCUtils.appGroupUserDefault) private var universalCategories = true
    @AppStorage("LiveBoardConsoleSounds", store: LCUtils.appGroupUserDefault) private var sounds = true
    @AppStorage("ZNBetaLowMemory", store: LCUtils.appGroupUserDefault) private var lowMemory = false
    private let darkMode = false
    @AppStorage("StrataLanguage", store: LCUtils.appGroupUserDefault) private var strataLanguage = "en"
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) private var jitProvider = JITEnablerType.BuiltIn.rawValue
    @AppStorage("StrataFrameGenApps", store: LCUtils.appGroupUserDefault) private var frameGenSettings = "{}"
    @AppStorage("ZN_GAME_MODE_ENABLED", store: LCUtils.appGroupUserDefault) private var gameModeEnabled = false
    private var builtInJITEnabled: Bool { _ = dockRefreshToken; return jitProvider == JITEnablerType.BuiltIn.rawValue && (selected?.uiIsJITNeeded ?? false) }
    private var frameGenEnabled: Bool {
        guard let app = selected else { return false }
        let settings = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(frameGenSettings.utf8))) ?? [:]
        return settings[liveBoardAppKey(app)]?["mode"].map { $0 != "off" } ?? false
    }
    private var ramDonorEnabled: Bool {
        guard let app = selected else { return false }
        // Match LCAppSettingsView's per-guest App Group preference. Read the
        // persisted dictionary directly so the ON state survives guest exits.
        let settings = LCUtils.appGroupUserDefault.dictionary(forKey: "ZN_RAM_DONOR_APPS") as? [String: Bool] ?? [:]
        let guestBundleID = app.appInfo.bundleIdentifier() ?? app.bundleIdentifier
        return settings[guestBundleID] ?? false
    }
    private func refreshDonorProviderStatus() {
        guard let group = LCSharedUtils.appGroupID(),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            donorProviderConnected = false
            return
        }
        let file = root.appendingPathComponent("Library/StrataDiagnostics/donor-provider-status.json")
        guard let data = try? Data(contentsOf: file),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let timestamp = (value["timestamp"] as? NSNumber)?.doubleValue else {
            donorProviderConnected = false
            return
        }
        let now = Date().timeIntervalSince1970
        donorProviderConnected = now >= timestamp && now - timestamp <= 15 &&
            (value["status"] as? String) == "REGISTERED_WITH_LIBRARY" &&
            (value["providerListenerReady"] as? Bool) == true
    }

    private func donorDiagnosticRecord(_ filename: String) -> [String: Any]? {
        guard let group = LCSharedUtils.appGroupID(),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let file = root.appendingPathComponent("Library/StrataDiagnostics").appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: file),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return value
    }

    private func donorRecordIsFresh(_ record: [String: Any]?, key: String, maxAge: TimeInterval) -> Bool {
        guard let timestamp = (record?[key] as? NSNumber)?.doubleValue else { return false }
        let now = Date().timeIntervalSince1970
        return timestamp > 0 && now >= timestamp && now - timestamp <= maxAge
    }

    private func donorMetric(_ value: Any?) -> String {
        guard let bytes = value as? NSNumber, bytes.uint64Value > 0 else { return "Not reported" }
        return "\(bytes.uint64Value / (1024 * 1024)) MB"
    }

    private var donorDiagnosticRows: [(String, String)] {
        let provider = donorDiagnosticRecord("donor-provider-status.json")
        let providerFresh = donorRecordIsFresh(provider, key: "timestamp", maxAge: 15)
        let connected = providerFresh && (provider?["status"] as? String) == "REGISTERED_WITH_LIBRARY" &&
            (provider?["providerListenerReady"] as? Bool) == true
        let providerLimit = connected ? donorMetric(provider?["providerLimitBytes"]) : "Not reported"

        let runtime = donorDiagnosticRecord("donor-runtime-status.json")
        let runtimeFresh = donorRecordIsFresh(runtime, key: "timestamp", maxAge: 35)
        let heapMapped = runtimeFresh && (runtime?["guestHeapBackingAttached"] as? Bool) == true
        let regionMapped = runtimeFresh && (runtime?["regionMapped"] as? Bool) == true
        let mappedBytes = heapMapped ? (runtime?["guestHeapBackingBytes"] ?? runtime?["mappedBytes"]) :
            (regionMapped ? runtime?["mappedBytes"] : nil)
        let gameMapped = donorMetric(mappedBytes) == "Not reported" ? "Not mapped" : donorMetric(mappedBytes)

        let guest = donorDiagnosticRecord("guest-memory.json")
        let guestFresh = donorRecordIsFresh(guest, key: "sampledAt", maxAge: 35)
        let gameUsed = guestFresh && (guest?["footprintReported"] as? Bool) == true
            ? donorMetric(guest?["footprintBytes"]) : "Not reported"
        let availableBytes = guestFresh && (guest?["availableReported"] as? Bool) == true
            ? (guest?["availableBytes"] as? NSNumber)?.uint64Value ?? 0 : 0
        let available = availableBytes > 0 ? "\(availableBytes / (1024 * 1024)) MB" : "Waiting..."

        let donorUsage = donorDiagnosticRecord("donor-guest-memory.json")
        let donorUsageFresh = donorRecordIsFresh(donorUsage, key: "sampledAt", maxAge: 35)
        let dirty = donorUsageFresh && (donorUsage?["telemetryValid"] as? Bool) == true
            ? donorMetric(donorUsage?["dirtyBytes"]) : "Not reported"
        let pressure = availableBytes == 0 ? "UNKNOWN" :
            (availableBytes < 256 * 1024 * 1024 ? "CRITICAL" :
                (availableBytes < 768 * 1024 * 1024 ? "WARNING" : "NORMAL"))

        return [
            ("Provider Limit", providerLimit),
            ("Game Mapped", gameMapped),
            ("Game RAM Used", gameUsed),
            ("Donor Dirty", dirty),
            ("Available RAM", available),
            ("Memory Pressure", pressure)
        ]
    }

    private func refreshStatusBattery() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        statusBatteryLevel = UIDevice.current.batteryLevel
        statusBatteryState = UIDevice.current.batteryState
    }

    private func scheduleSelectionHighlight(for key: String) {
        guard !key.isEmpty else { return }
        let token = UUID()
        selectionHighlightToken = token
        selectionHighlightVisible = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            guard selectionHighlightToken == token, selectedKey == key else { return }
            withAnimation(.easeOut(duration: 0.35)) { selectionHighlightVisible = false }
        }
    }

    private func selectTile(_ key: String) {
        selectionHighlightVisible = true
        selectedKey = key
        scheduleSelectionHighlight(for: key)
    }

    private func clockLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    private var statusIndicators: some View {
        VStack(alignment: .trailing, spacing: 5) {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    HStack(spacing: 7) {
                        Text(clockLabel(timeline.date))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Image(systemName: networkStatus.wifiAvailable ? "wifi" : "wifi.slash")
                            .font(.system(size: 12, weight: .semibold))
                        HStack(spacing: 3) {
                            Image(systemName: (statusBatteryState == .charging || statusBatteryState == .full) ? "battery.100percent.bolt" : statusBatteryLevel < 0 ? "battery.0percent" : statusBatteryLevel < 0.2 ? "battery.25percent" : statusBatteryLevel < 0.5 ? "battery.50percent" : statusBatteryLevel < 0.8 ? "battery.75percent" : "battery.100percent")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle((statusBatteryState == .charging || statusBatteryState == .full) ? Color.green : Color.white)
                            Text(statusBatteryLevel >= 0 ? "\(Int((statusBatteryLevel * 100).rounded()))%" : "--%")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                        Image(systemName: controller.connected ? "gamecontroller.fill" : "gamecontroller")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(controller.connected ? Color.green : Color.white.opacity(0.8))
                    }
                    .foregroundStyle(.white)
                }
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) { donorStatusExpanded.toggle() }
                    refreshDonorProviderStatus()
                } label: {
                    HStack(spacing: 6) {
                        Text("Donor Status").fontWeight(.semibold)
                        Text(donorProviderConnected ? "CONNECTED" : "DISCONNECTED").fontWeight(.bold)
                        Image(systemName: donorStatusExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                    }
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(donorProviderConnected ? Color.green : Color.red)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("switchboard.donorStatusToggle")
        }
        // overlay does not participate in layout, so expanding diagnostics
        // cannot increase the header height or move the Home Screen content.
        .overlay(alignment: .topTrailing) {
            if donorStatusExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(donorDiagnosticRows.enumerated()), id: \.offset) { item in
                        HStack(spacing: 8) {
                            Text(item.element.0).frame(width: 91, alignment: .leading).lineLimit(1)
                            Text(item.element.1).fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.black)
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 9)
                .frame(width: 224, alignment: .leading)
                .background(Color.white.opacity(0.97), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
                .offset(y: 48)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .zIndex(40)
                .accessibilityIdentifier("switchboard.donorDiagnosticsPanel")
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
        .onAppear { refreshStatusBattery(); refreshDonorProviderStatus() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in refreshStatusBattery() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in refreshStatusBattery() }
        .onReceive(donorStatusTimer) { _ in refreshDonorProviderStatus() }
    }

    private var portraitStatusIndicators: some View {
        VStack(alignment: .leading, spacing: 3) {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                HStack(spacing: 10) {
                    Image(systemName: networkStatus.wifiAvailable ? "wifi" : "wifi.slash")
                        .font(.system(size: 13, weight: .semibold))
                    ZStack {
                        Image(systemName: "battery.100percent")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle((statusBatteryState == .charging || statusBatteryState == .full) ? Color.green : Color.white)
                        Text(statusBatteryLevel >= 0 ? "\(Int((statusBatteryLevel * 100).rounded()))" : "--")
                            .font(.system(size: 7, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .offset(x: -1)
                    }
                    .frame(width: 27, height: 16)
                    Image(systemName: controller.connected ? "gamecontroller.fill" : "gamecontroller")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(controller.connected ? Color.green : Color.white.opacity(0.85))
                    Spacer(minLength: 8)
                    Text(clockLabel(timeline.date))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
            }
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) { donorStatusExpanded.toggle() }
                refreshDonorProviderStatus()
            } label: {
                HStack(spacing: 6) {
                    Text("Donor Status").fontWeight(.semibold)
                    Text(donorProviderConnected ? "CONNECTED" : "DISCONNECTED").fontWeight(.bold)
                    Image(systemName: donorStatusExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(donorProviderConnected ? Color.green : Color.red)
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("switchboard.donorStatusToggle")
        }
        .overlay(alignment: .topLeading) {
            if donorStatusExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(donorDiagnosticRows.enumerated()), id: \.offset) { item in
                        HStack(spacing: 8) {
                            Text(item.element.0).frame(width: 91, alignment: .leading).lineLimit(1)
                            Text(item.element.1).fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.black)
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 9)
                .frame(width: 224, alignment: .leading)
                .background(Color.white.opacity(0.97), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
                .offset(y: 48)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .zIndex(40)
                .accessibilityIdentifier("switchboard.donorDiagnosticsPanel")
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
        .onAppear { refreshStatusBattery(); refreshDonorProviderStatus() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in refreshStatusBattery() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in refreshStatusBattery() }
        .onReceive(donorStatusTimer) { _ in refreshDonorProviderStatus() }
    }

    private var foreground: Color { darkMode ? .white : .black }
    private var background: Color { darkMode ? .black : .white }
    private var buttonSurface: Color { darkMode ? Color(white: 0.13) : Color(white: 0.92) }
    private var tilePlaceholder: Color { darkMode ? Color(white: 0.10) : Color(white: 0.95) }
    private var wiiUAccent: Color { Color(red: 0.02, green: 0.48, blue: 0.78) }
    private var wiiUSelection: Color { Color(red: 0.18, green: 0.91, blue: 1.0) }
    private var wiiUWallpaper: some View {
        ZStack {
            LinearGradient(colors: darkMode
                ? [Color(red: 0.015, green: 0.08, blue: 0.19), Color(red: 0.02, green: 0.23, blue: 0.39), Color(red: 0.03, green: 0.36, blue: 0.48)]
                : [Color(red: 0.035, green: 0.30, blue: 0.58), Color(red: 0.04, green: 0.52, blue: 0.76), Color(red: 0.20, green: 0.72, blue: 0.86)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.075)).frame(width: 210).offset(x: -145, y: -250)
            Circle().fill(.white.opacity(0.06)).frame(width: 145).offset(x: 155, y: -110)
            Circle().fill(.white.opacity(0.065)).frame(width: 280).offset(x: 170, y: 280)
            Circle().fill(.white.opacity(0.045)).frame(width: 110).offset(x: -150, y: 330)
        }.ignoresSafeArea()
    }
    @StateObject private var audio = LiveBoardNavigationAudio()
    private var library: LiveBoardModeLibrary { _ = universalCategories; return LiveBoardSharedCategories.library(libraries, mode: "switchboard") }
    /// Keep the built-in Settings app visible in the App category even when it
    /// is not part of the user's installed guest-app list.
    private var launcherApps: [LCAppModel] {
        var result = apps
        if let settings = StrataBuiltInSettings.model,
           !result.contains(where: { liveBoardAppKey($0) == liveBoardAppKey(settings) }) {
            result.append(settings)
        }
        return result
    }
    private var filtered: [LCAppModel] {
        let state = library
        let ordered = StrataLauncherOrder.apply(launcherApps, order: launcherOrder)
        return ordered.filter { !state.hidden.contains(liveBoardAppKey($0)) && state.assignments[liveBoardAppKey($0)] == category }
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
    /// Assign newly discovered guests once so the default Game/App tabs never hide the whole library.
    private func ensureCategoryAssignments() {
        var state = library
        var changed = false
        for app in launcherApps {
            let key = liveBoardAppKey(app)
            guard state.assignments[key] == nil else { continue }
            state.assignments[key] = (app.appInfo is StrataPhoneAppInfo || app.appInfo is BuiltInSideStoreAppInfo) ? "App" : "Game"
            changed = true
        }
        guard changed else { return }
        var all = libraries
        LiveBoardSharedCategories.store(state, mode: "switchboard", into: &all)
        if let data = try? JSONEncoder().encode(all), let value = String(data: data, encoding: .utf8) {
            savedLibrary = value
        }
    }

    private func addGame() {
        guard canAddGame, !busy else { return }
        selectedKey = addGameKey
        gridPage = max(0, (filtered.count - 1) / 8)
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(category, forKey: "StrataPendingInstallCategory")
        defaults.set(apps.map(liveBoardAppKey), forKey: "StrataPendingInstallBaseline")
        controller.stop()
        openManagement()
    }
    private func update(_ change: (inout LiveBoardModeLibrary) -> Void) {
        var all = libraries; var state = library; change(&state); LiveBoardSharedCategories.store(state, mode: "switchboard", into: &all)
        if let data = try? JSONEncoder().encode(all), let value = String(data: data, encoding: .utf8) { savedLibrary = value }
    }
    private func switchboardMainView(_ geo: GeometryProxy) -> AnyView {
            // Nintendo Switch-style horizontal game shelf. Swipe to navigate games.
            // Derive layout metrics from the actual available window size.
            // The selected orientation controls the host; derive layout from the
            // actual window size so both phone orientations and multitasking widths adapt.
            let compactHeight = geo.size.height < 390
            let portrait = geo.size.height > geo.size.width
            let margin = min(20, max(10, geo.size.width * 0.022))
            let usableWidth = max(240, geo.size.width - margin * 2)
            let tile = max(84, min(geo.size.height * (compactHeight ? 0.30 : 0.43), usableWidth * 0.30))
            let items = filtered
        return AnyView(
            ZStack(alignment: .top) {
                // Pure black OLED pixels in dark mode, pure white in light mode.
                wiiUWallpaper
                VStack(alignment: .leading, spacing: 0) {
                    libraryHeader(portrait: portrait).padding(.horizontal, margin).padding(.top, 6).zIndex(20)
                    categoryStrip
                        .padding(.horizontal, margin)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                    libraryContent(items: items, tile: tile, width: geo.size.width - margin * 2, portrait: portrait)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(0)
                    if selectionHighlightVisible, let app = selected {
                        selectedAppInfoPanel(app)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(2)
                            .padding(.horizontal, margin)
                            .padding(.bottom, 26)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if filtered.isEmpty && !canAddGame {
                        Text("No apps here. Add apps or change this category.")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, margin)
                    }
                    if controller.connected {
                        HStack(spacing: 14) {
                            Text("\(controller.confirmLabel)  Play")
                            Text("\(controller.backLabel)  Back")
                            Text("\(controller.detailsLabel)  Option")
                            Text("\(controller.nextSectionLabel)  Next category")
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
        }
        // Present Options from the stable root host using SwiftUI's sheet
        // presenter. The previous GeometryReader overlay could be lost when
        // the Switchboard rebuilt/re-laid out after selection or controller stop.
        .sheet(item: $appOptionsApp, onDismiss: bind) { selection in
            if #available(iOS 16.0, *) {
                appOptionsSheet(selection)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            } else {
                appOptionsSheet(selection)
            }
        }
        // Keep the same SwiftUI hierarchy while the window rotates.
        // Recreating the root here tears down the old orientation observer,
        // which can release the lock while the new observer is applying it.
        .foregroundStyle(foreground)
        .environment(\.locale, Locale(identifier: strataLanguage))
        .preferredColorScheme(.light)
        .statusBarHidden(false)
        // The Switchboard is always Landscape-locked. The same Landscape policy
        // is applied to guest scenes launched in Multitask mode.
        .background(
            LiveBoardOrientationLock(mask: homeScreenMode == "portrait" ? .portrait : .landscape, active: orientationActive)
        )
        .onChange(of: selectedKey) { key in
            scheduleSelectionHighlight(for: key)
            if sounds && phase == .active && visible && !busy { audio.play() }
            if let index = filtered.firstIndex(where: { liveBoardAppKey($0) == key }) { gridPage = index / 8 }
            else if key == addGameKey { gridPage = max(0, (filtered.count - 1) / 8) }
        }
        .onAppear {
            // The launcher now uses the permanent light appearance.
            if presentation != "Switchboard" { presentation = "Switchboard" }
            visible = true
            LiveBoardOrientation.setGuestOrientation(mode: "library", window: nil)
            if !busy && phase == .active { artwork.resumeDecoding() }
            ensureCategoryAssignments()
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
            gridPage = min(gridPage, max(0, (keys.count + 7) / 8 - 1))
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
        // Present App Options from the stable root host, not from an individual
        // game tile. Landscape's horizontal shelf can recycle/re-layout tiles
        // while the Option button is presenting the sheet.
        .alert("Artwork", isPresented: Binding(get: { artworkError != nil }, set: { if !$0 { artworkError = nil } })) { Button("OK") { artworkError = nil } } message: { Text(artworkError ?? "") }
        .onChange(of: launcherApps.map(liveBoardAppKey)) { _ in
            ensureCategoryAssignments()
            reconcileSelection(filtered.map(liveBoardAppKey))
        }
        .onChange(of: canAddGame) { _ in reconcileSelection(filtered.map(liveBoardAppKey)) }
        .sheet(isPresented: $editingLibrary, onDismiss: bind) {
            NavigationView {
                Form {
                    Section("Categories") {
                        Text("Game")
                        Text("App")
                    }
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
    /// Portrait launcher uses a vertical scrolling grid; Landscape keeps its horizontal game shelf.
    @ViewBuilder private func libraryContent(items: [LCAppModel], tile: CGFloat, width: CGFloat, portrait: Bool) -> some View {
        let iconSide = portrait
            ? min(96, max(68, (width - 40) / 3))
            : min(148, max(84, min(width * 0.24, tile)))
        if portrait {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(items, id: \.self) { app in
                        appTile(app, iconSide: iconSide)
                    }
                    if canAddGame {
                        addGameTile(iconSide: iconSide)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("switchboard.portraitGrid")
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .center, spacing: min(22, max(10, width * 0.025))) {
                        ForEach(items, id: \.self) { app in appTile(app, iconSide: iconSide).id(liveBoardAppKey(app)) }
                        if canAddGame { addGameTile(iconSide: iconSide).id(addGameKey) }
                    }
                    .padding(.horizontal, max(12, (width - iconSide) / 2))
                    .frame(minHeight: max(150, iconSide + 54))
                    .animation(.spring(response: 0.38, dampingFraction: 0.78), value: launcherOrder)
                }
                .onAppear { if !selectedKey.isEmpty { proxy.scrollTo(selectedKey, anchor: .center) } }
                .onChange(of: selectedKey) { key in
                    guard !key.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.22)) { proxy.scrollTo(key, anchor: .center) }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.25 else { return }
                    let keys = items.map(liveBoardAppKey)
                    guard let current = keys.firstIndex(of: selectedKey), !keys.isEmpty else { return }
                    let next = current + (value.translation.width < 0 ? 1 : -1)
                    guard keys.indices.contains(next) else { return }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { selectTile(keys[next]) }
                })
            }
            .accessibilityIdentifier("switchboard.gameShelf")
        }
    }

    private func selectedAppInfoPanel(_ app: LCAppModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(customization.name(app))
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text("Version \(app.version)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                guard !busy else { return }
                playHaptic(.light)
                controller.stop()
                appOptionsApp = LiveBoardAppearanceSelection(app: app)
            } label: {
                Label("Option", systemImage: "ellipsis")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.30), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("switchboard.selectedAppOption")
            Button {
                activate(app)
            } label: {
                Label("Play", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.20), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.34), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("switchboard.selectedAppPlay")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial.opacity(0.72), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 1))
        .accessibilityIdentifier("switchboard.selectedAppInfo")
    }

    private func addGameTile(iconSide: CGFloat) -> some View {
        VStack(spacing: 9) {
            Button(action: addGame) {
                Image(systemName: "plus")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(foreground)
                    .frame(width: iconSide, height: iconSide)
                    .background(buttonSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(foreground.opacity(0.16), lineWidth: 1))
            }
            .buttonStyle(.plain)
            Text("Add")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
        }
    }

    private func gameTile(_ app: LCAppModel, size tile: CGFloat) -> some View {
        let key = liveBoardAppKey(app)
        let isSelected = selected.map(liveBoardAppKey) == key
        let highlightSelected = isSelected && selectionHighlightVisible
        let radius = tile * 0.035

        // App names are shown only in the Bottom App Info Panel.
        // Keep the artwork row label-free to avoid duplicate titles beneath icons.
        return VStack(spacing: 8) {
            // Use mutually exclusive tap/hold recognition so a long press
            // opens options without also firing the launch action.
            Button {} label: {
                ZStack {
                    tilePlaceholder
                    LiveBoardCoverImage(store: artwork, key: key, app: app, darkMode: darkMode)
                }
                .frame(width: tile, height: tile)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(highlightSelected ? Color.blue : .clear, lineWidth: highlightSelected ? 2 : 0)
                )
                .padding(5)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                .scaleEffect(highlightSelected ? 1.06 : 0.93)
                .offset(y: highlightSelected ? -4 : 0)
                .opacity(isSelected ? 1.0 : 0.80)
                .animation((reduceMotion || lowMemory || thermalConstrained) ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(customization.name(app))
            .accessibilityIdentifier("switchboard.tile." + key)
            .onTapGesture {
                guard !busy else { return }
                playHaptic(.light)
                selectTile(key)
            }
            .accessibilityHint("Tap to select this app. Long-press for options.")
            .contextMenu {
                appOptions(app, perform: { action in action() })
            }

            // Compact v0.1.1-style page HUD below the selected app artwork.
            let pageIndex = (filtered.firstIndex(where: { liveBoardAppKey($0) == key }) ?? 0) + 1
            let pageTotal = max(1, filtered.count + (canAddGame ? 1 : 0))
            HStack(spacing: 5) {
                Circle()
                    .fill(isSelected ? Color.accentColor : foreground.opacity(0.35))
                    .frame(width: 4, height: 4)
                Text("PAGE \(String(format: "%02d", pageIndex)) / \(String(format: "%02d", pageTotal))")
            }
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(foreground.opacity(isSelected ? 0.9 : 0.55))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(buttonSurface.opacity(0.75), in: Capsule())
            .accessibilityIdentifier("switchboard.pageHUD." + key)
        }
        .frame(width: tile + 10)
    }

    @ViewBuilder private func appOptions(_ app: LCAppModel, perform: @escaping (@escaping () -> Void) -> Void) -> some View {
                if !(app.appInfo is StrataPhoneAppInfo) && !(app.appInfo is BuiltInSideStoreAppInfo) {
                    Button("Search SteamGridDB", systemImage: "sparkle.magnifyingglass") {
                        perform {
                            onlineArtwork = StrataArtworkOnlineRequest(
                                key: liveBoardAppKey(app),
                                title: customization.name(app),
                                kind: .cover,
                                mode: "switchboard"
                            )
                        }
                    }
                    Button("App Settings", systemImage: "gearshape.fill") {
                        perform { appSettingsApp = LiveBoardAppearanceSelection(app: app) }
                    }
                    if let launchWithJIT {
                        Button("Launch with JIT", systemImage: "bolt.fill") {
                            perform { prepareForLaunch(app, using: launchWithJIT) }
                        }
                    }
                    if let launchMultitask {
                        Button("Launch with Multitask", systemImage: "rectangle.on.rectangle") {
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
                    Menu("Move App Icon", systemImage: "arrow.left.and.right") {
                        Button("Move to First", systemImage: "arrow.left.to.line") {
                            perform { StrataLauncherOrder.move(app, by: Int.min, visible: filtered, all: launcherApps) }
                        }
                        Button("Move Earlier", systemImage: "arrow.left") {
                            perform { StrataLauncherOrder.move(app, by: -1, visible: filtered, all: launcherApps) }
                        }
                        Button("Move Later", systemImage: "arrow.right") {
                            perform { StrataLauncherOrder.move(app, by: 1, visible: filtered, all: launcherApps) }
                        }
                        Button("Move to Last", systemImage: "arrow.right.to.line") {
                            perform { StrataLauncherOrder.move(app, by: Int.max, visible: filtered, all: launcherApps) }
                        }
                    }
                }
    }

    private var libraryBrand: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.white.opacity(0.14))
                Image("ZNLibraryLogo")
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            }
            .frame(width: 40, height: 40)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
            .accessibilityHidden(true)
            .accessibilityIdentifier("switchboard.currentAppIcon")
            VStack(alignment: .leading, spacing: 1) {
                Text("ZN’s Library")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("switchboard.libraryWordmark")
                Text("Your Library, Your Game").font(.system(size: 9, weight: .heavy, design: .rounded)).tracking(1.4).foregroundStyle(.white.opacity(0.76))
            }
        }
    }

    @ViewBuilder private func libraryHeader(portrait: Bool) -> some View {
        if portrait {
            VStack(alignment: .leading, spacing: 7) {
                portraitStatusIndicators
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    libraryBrand
                    Spacer(minLength: 0)
                }
            }
        } else {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(0.14))
                    Image("ZNLibraryLogo")
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                }
                .frame(width: 40, height: 40)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                .accessibilityHidden(true)
                .accessibilityIdentifier("switchboard.currentAppIcon")
                VStack(alignment: .leading, spacing: 1) {
                    Text("ZN’s Library")
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("switchboard.libraryWordmark")
                    Text("Your Library, Your Game").font(.system(size: 9, weight: .heavy, design: .rounded)).tracking(1.4).foregroundStyle(.white.opacity(0.76))
                }
                Spacer(minLength: 0)
                statusIndicators
            }
        }
    }

    @ViewBuilder private func appOptionsSheet(_ selection: LiveBoardAppearanceSelection) -> some View {
        let panel = VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                LiveBoardIconImage(app: selection.app, dark: darkMode)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(customization.name(selection.app))
                        .font(.headline.weight(.bold))
                        .lineLimit(1)
                    Text("GAME & APP CONTROLS")
                        .font(.caption2.weight(.bold))
                        .tracking(1.0)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Done") { closeAppOptions() }
                    .font(.subheadline.weight(.bold))
            }
            Divider().overlay(foreground.opacity(0.12))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    appOptions(selection.app, perform: { action in
                        closeAppOptions(then: action)
                    })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(foreground.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.30), radius: 28, y: 12)
        .preferredColorScheme(darkMode ? .dark : .light)

        // Return the constructed panel from this ViewBuilder. Without this
        // expression the sheet presents an empty white hosting view.
        panel
    }

    private func closeAppOptions(then action: (() -> Void)? = nil) {
        playHaptic(.light)
        appOptionsApp = nil
        DispatchQueue.main.async {
            if let action { action() } else { bind() }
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

    private func playHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    private var categoryStrip: some View {
        HStack(spacing: 5) {
            ForEach(library.categories, id: \.self) { value in
                let isSelected = category == value
                Button {
                    guard category != value else { return }
                    withAnimation(.easeInOut(duration: 0.18)) {
                        category = value
                        gridPage = 0
                        reconcileSelection(filtered.map(liveBoardAppKey))
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: value.lowercased() == "game" ? "gamecontroller.fill" : "square.grid.2x2.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text(value).font(.system(size: 15, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(isSelected ? wiiUAccent : Color.white.opacity(0.94))
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background { if isSelected { Capsule().fill(Color.white).shadow(color: .black.opacity(0.10), radius: 5, y: 2) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("switchboard.category.\(value.lowercased())")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(5)
        .background(Color.white.opacity(darkMode ? 0.10 : 0.19), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.26), lineWidth: 1))
        .accessibilityIdentifier("switchboard.categorySelector")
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
    private func toggleRAMDonor() {
        guard let app = selected else { return }
        // Keep the dock toggle in sync with LCAppSettingsView's per-guest
        // App Group preference. Use the guest bundle ID, not the container ID.
        let guestBundleID = app.appInfo.bundleIdentifier() ?? app.bundleIdentifier
        var preferences = LCUtils.appGroupUserDefault.dictionary(forKey: "ZN_RAM_DONOR_APPS") as? [String: Bool] ?? [:]
        preferences[guestBundleID] = !(preferences[guestBundleID] ?? false)
        LCUtils.appGroupUserDefault.set(preferences, forKey: "ZN_RAM_DONOR_APPS")
        dockRefreshToken &+= 1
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
        // The launcher has no per-game or universal rotation controls.
        // Release the host's forced landscape mask so each guest follows its own policy.
        LiveBoardOrientation.setGuestOrientation(mode: "library", window: nil)
        if app.bundleIdentifier.localizedCaseInsensitiveContains("nxnative") {
            unsetenv("DM_ROTATION")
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
        let categories = library.visibleCategories(launcherApps)
        let count = categories.count + 1
        guard !categories.isEmpty else { return }
        let current = categories.firstIndex(of: category) ?? 0
        let index = (current + delta + categories.count) % categories.count
        category = categories[index]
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
            case .left: if index > 0 { selectTile(keys[index - 1]) }
            case .right: if index + 1 < keys.count { selectTile(keys[index + 1]) }
            case .confirm:
                if selectedKey == addGameKey { addGame() }
                else if let app = selected { activate(app) }
            case .details:
                audio.play(.confirm)
                if let app = selected { appOptionsApp = LiveBoardAppearanceSelection(app: app) }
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




/// Live network path indicators for the Switchboard status row.
final class LiveBoardNetworkStatus: ObservableObject {
    @Published private(set) var wifiAvailable = false
    @Published private(set) var cellularAvailable = false
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.strata.switchboard.network-status")
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            let cellular = path.status == .satisfied && path.usesInterfaceType(.cellular)
            DispatchQueue.main.async {
                self?.wifiAvailable = wifi
                self?.cellularAvailable = cellular
            }
        }
        monitor.start(queue: queue)
    }
    deinit { monitor.cancel() }
}
