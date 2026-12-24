import SwiftUI

// The existing list stays mounted to retain install, deep-link and JIT delegates.
struct LiveBoardRootView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage("LiveBoardMode", store: LCUtils.appGroupUserDefault) private var mode = "switchboard"
    @AppStorage("StrataSwitchboardAMOLEDDark", store: LCUtils.appGroupUserDefault) private var switchboardDark = false
    @AppStorage("ZNHomeScreenMode", store: LCUtils.appGroupUserDefault) private var homeScreenMode = "landscape"
    @State private var settingsPresented = false
    @State private var settingsInitialDestination: String? = nil
    @State private var destinationPresented = false

    var body: some View {
        LCAppListView(openInterface: { presentSettings(destination: nil) })
        .onAppear {
            if mode != "switchboard" { mode = "switchboard" }
            LiveBoardOrientation.setGuestOrientation(mode: "library", window: nil)
        }
        .preferredColorScheme(switchboardDark ? .dark : .light)
        // Keep the Library status-bar policy at the root so Multitask handoff
        // cannot restore UIKit’s native bar while Portrait mode is selected.
        .statusBarHidden(homeScreenMode == "portrait")
        .background(LiveBoardOrientationLock(mask: homeScreenMode == "portrait" ? .portrait : .landscape, active: true))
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
        .sheet(isPresented: $settingsPresented, onDismiss: { NotificationCenter.default.post(name: LiveBoardControllerInput.resumeNotification, object: nil) }) {
            StrataSettingsApp(close: { settingsPresented = false },
                              initialDestination: settingsInitialDestination)
                .environmentObject(sharedModel)
                .statusBarHidden(homeScreenMode == "portrait")
                .ifAvailableSettingsPresentation()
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

private extension View {
    @ViewBuilder func ifAvailableSettingsPresentation() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationDetents([.large]).presentationDragIndicator(.visible).presentationCornerRadius(22)
        } else if #available(iOS 16.0, *) {
            self.presentationDetents([.large]).presentationDragIndicator(.visible)
        } else { self }
    }
}
