import SwiftUI

// The existing list stays mounted to retain install, deep-link and JIT delegates.
struct LiveBoardRootView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage("LiveBoardMode", store: LCUtils.appGroupUserDefault) private var mode = "switchboard"
    @AppStorage("StrataSwitchboardAMOLEDDark", store: LCUtils.appGroupUserDefault) private var switchboardDark = false
    @State private var settingsPresented = false
    @State private var settingsInitialDestination: String? = nil
    @State private var destinationPresented = false
    @State private var launcherPresented = false

    var body: some View {
        LCAppListView(openInterface: { presentSettings(destination: nil) })
        .onAppear { if mode != "switchboard" { mode = "switchboard" }; StrataMemoryOverlay.shared.apply() }
        .overlay(alignment: .topTrailing) {
            Button {
                launcherPresented = true
            } label: {
                Label("ZN Launcher", systemImage: "gamecontroller.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.top, 8)
            .padding(.trailing, 14)
            .zIndex(20)
        }
        .sheet(isPresented: $launcherPresented) {
            ZNLauncherView()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ZNLauncherOpenRequested"))) { _ in
            launcherPresented = true
        }
        .preferredColorScheme(switchboardDark ? .dark : .light)
        .sheet(isPresented: $destinationPresented, onDismiss: { sharedModel.selectedTab = .apps; NotificationCenter.default.post(name: LiveBoardControllerInput.resumeNotification, object: nil) }) {
            VStack(spacing: 0) {
                HStack { Spacer(); Button("Done") { destinationPresented = false }.padding() }
                switch sharedModel.selectedTab {
                case .sources: LCSourcesView()
                case .tweaks: LCTweaksView()
                case .settings: LCSettingsView()
                case .apps: EmptyView()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .strataOpenSettings)) { _ in
            presentSettings(destination: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: .strataOpenNxNativeSkinSettings)) { _ in
            presentSettings(destination: "portraitskin")
        }
        .fullScreenCover(isPresented: $settingsPresented, onDismiss: { NotificationCenter.default.post(name: LiveBoardControllerInput.resumeNotification, object: nil) }) {
            StrataSettingsApp(close: { settingsPresented = false },
                              initialDestination: settingsInitialDestination)
                .environmentObject(sharedModel)
        }
        .onChange(of: sharedModel.selectedTab) { tab in
            if tab != .apps { NotificationCenter.default.post(name: LiveBoardControllerInput.pauseNotification, object: nil) }
            if tab == .apps {
                destinationPresented = false
            } else {
                destinationPresented = true
            }
        }
    }

    private func presentSettings(destination: String?) {
        settingsInitialDestination = destination
        NotificationCenter.default.post(name: LiveBoardControllerInput.pauseNotification, object: nil)
        settingsPresented = true
    }
}
