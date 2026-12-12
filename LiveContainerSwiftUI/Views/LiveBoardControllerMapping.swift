import SwiftUI
import GameController

/// Launcher-only mappings. Guest apps keep their native GameController input unchanged.
enum LiveBoardControllerMapping {
    static let storageKey = "LiveBoardControllerProfiles"
    static let actions = ["confirm", "back", "details", "previousSection", "nextSection"]
    static func title(_ action: String) -> String {
        switch action {
        case "confirm": return "Confirm"
        case "back": return "Back"
        case "details": return "Options"
        case "favorite": return "Next category"
        case "previousSection": return "Previous category"
        default: return "Next category"
        }
    }
    static func profileName(for controller: GCController) -> String {
        let name = (controller.vendorName ?? controller.productCategory).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Default" : String(name.prefix(64))
    }
    static func profiles(_ defaults: UserDefaults = LCUtils.appGroupUserDefault) -> [String: [String: String]] {
        defaults.dictionary(forKey: storageKey) as? [String: [String: String]] ?? [:]
    }
    static func command(_ button: String, profile: String, defaults: UserDefaults = LCUtils.appGroupUserDefault) -> String? {
        profiles(defaults)[profile]?[button]
    }
    static func set(_ action: String?, button: String, profile: String, defaults: UserDefaults = LCUtils.appGroupUserDefault) {
        var all = profiles(defaults)
        var map = all[profile] ?? [:]
        map[button] = action
        if map.isEmpty { all.removeValue(forKey: profile) } else { all[profile] = map }
        defaults.set(all, forKey: storageKey)
    }
    static func remove(_ profile: String, defaults: UserDefaults = LCUtils.appGroupUserDefault) {
        var all = profiles(defaults); all.removeValue(forKey: profile); defaults.set(all, forKey: storageKey)
    }
}

struct LiveBoardControllerMappingSettings: View {
    @AppStorage("ZNBetaSwapAB", store: LCUtils.appGroupUserDefault) private var swapAB = false
    @AppStorage("ZNBetaSwapXY", store: LCUtils.appGroupUserDefault) private var swapXY = false
    @AppStorage("ZNBetaControllerPlayStationLabels", store: LCUtils.appGroupUserDefault) private var playStationLabels = false
    @State private var profile = "Default"
    @State private var revision = 0
    @State private var controllerFocusIndex = 0
    @State private var controllerFocusActive = false
    private let buttons = ["A", "B", "X", "Y", "L", "R", "Menu"]
    private var knownProfiles: [String] { ["Default"] + LiveBoardControllerMapping.profiles().keys.filter { $0 != "Default" }.sorted() }

    var body: some View {
        Form {
            Section {
                Picker("Button layout", selection: $playStationLabels) {
                    Text("ABXY").tag(false)
                    Text("△ □ ○ ×").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(focusBackground(0))
                Toggle("Swap A / B", isOn: $swapAB)
                    .listRowBackground(focusBackground(1))
                Toggle("Swap X / Y", isOn: $swapXY)
                    .listRowBackground(focusBackground(2))
            } header: {
                Text("Default button mapping")
            } footer: {
                Text("These swaps apply to library navigation when a controller profile does not override the button.")
            }
            Section("Controller profile") {
                Picker("Profile", selection: $profile) { ForEach(knownProfiles, id: \.self) { Text($0).tag($0) } }
                    .listRowBackground(focusBackground(3))
                TextField("Controller vendor name", text: Binding(get: { profile == "Default" ? "" : profile }, set: { profile = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Default" : String($0.prefix(64)) }))
                    .textInputAutocapitalization(.words)
                    .listRowBackground(focusBackground(4))
                Text("A controller uses the profile matching its GameController vendor name. Create a separate name for each model; use Default as the fallback.").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                ForEach(buttons.indices, id: \.self) { index in
                    let button = buttons[index]
                    Picker(buttonTitle(button), selection: actionBinding(button)) {
                        Text(defaultTitle(button)).tag("")
                        ForEach(LiveBoardControllerMapping.actions, id: \.self) { Text(LiveBoardControllerMapping.title($0)).tag($0) }
                    }
                    .listRowBackground(focusBackground(5 + index))
                }
            } header: {
                Text("Library buttons")
            } footer: {
                Text("These mappings only control Strata library navigation. The running guest keeps its original button layout. Existing A/B and X/Y swap settings remain the fallback when a profile has no custom mapping.")
            }
            Section {
                Button("Restore this profile") { LiveBoardControllerMapping.remove(profile); revision += 1 }
                    .disabled(LiveBoardControllerMapping.profiles()[profile] == nil)
                    .listRowBackground(focusBackground(12))
            }
        }
        .navigationTitle("Controller Mapping")
        .onChange(of: profile) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .strataControllerMoveFocus)) { notification in
            guard controllerFocusActive, let direction = notification.object as? String else { return }
            if direction == "up" {
                controllerFocusIndex = controllerFocusIndex == 5 ? 3 : max(0, controllerFocusIndex - 1)
            }
            if direction == "down" {
                controllerFocusIndex = controllerFocusIndex == 3 ? 5 : min(12, controllerFocusIndex + 1)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .strataControllerEnterFocus)) { _ in
            controllerFocusActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .strataControllerActivateFocus)) { _ in
            controllerFocusActive = true
            activateFocusedControl()
        }
        .onReceive(NotificationCenter.default.publisher(for: .strataControllerDeactivateFocus)) { _ in
            controllerFocusActive = false
        }
    }

    private func focusBackground(_ index: Int) -> Color {
        controllerFocusActive && controllerFocusIndex == index ? Color.accentColor.opacity(0.20) : Color.clear
    }

    private func activateFocusedControl() {
        switch controllerFocusIndex {
        case 0: playStationLabels.toggle()
        case 1: swapAB.toggle()
        case 2: swapXY.toggle()
        case 3:
            let profiles = knownProfiles
            if !profiles.isEmpty {
                let current = profiles.firstIndex(of: profile) ?? 0
                profile = profiles[(current + 1) % profiles.count]
            }
        case 5...11:
            let button = buttons[controllerFocusIndex - 5]
            let actions = [""] + LiveBoardControllerMapping.actions
            let current = actionBinding(button).wrappedValue
            let index = actions.firstIndex(of: current) ?? 0
            actionBinding(button).wrappedValue = actions[(index + 1) % actions.count]
        case 12:
            if LiveBoardControllerMapping.profiles()[profile] != nil {
                LiveBoardControllerMapping.remove(profile)
                revision += 1
            }
        default:
            break // Text entry remains available through the on-screen keyboard.
        }
    }

    private func buttonTitle(_ button: String) -> String {
        guard playStationLabels else { return button }
        switch button {
        case "A": return "× (A)"
        case "B": return "○ (B)"
        case "X": return "□ (X)"
        case "Y": return "△ (Y)"
        default: return button
        }
    }
    private func defaultTitle(_ button: String) -> String {
        let swapAB = LCUtils.appGroupUserDefault.bool(forKey: "ZNBetaSwapAB")
        let swapXY = LCUtils.appGroupUserDefault.bool(forKey: "ZNBetaSwapXY")
        switch button {
        case "A": return swapAB ? "Back (A/B swap)" : "Confirm (A/B swap)"
        case "B": return swapAB ? "Confirm (A/B swap)" : "Back (A/B swap)"
        case "X": return swapXY ? "Next category (X/Y swap)" : "Options (X/Y swap)"
        case "Y": return swapXY ? "Options (X/Y swap)" : "Next category (X/Y swap)"
        case "L": return "Previous category"
        case "R": return "Next category"
        default: return "Options"
        }
    }
    private func actionBinding(_ button: String) -> Binding<String> {
        Binding(get: { LiveBoardControllerMapping.command(button, profile: profile) ?? "" }, set: { LiveBoardControllerMapping.set($0.isEmpty ? nil : $0, button: button, profile: profile); revision += 1 })
    }
}
