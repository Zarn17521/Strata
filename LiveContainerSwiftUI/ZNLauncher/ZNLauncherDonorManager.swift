import Combine
import Foundation

/// The built-in launcher reads the existing Host memory telemetry but does not
/// infer a live donor session from a snapshot. A production XPC session adapter
/// must be injected before this state can report connected.
enum ZNLauncherDonorState: Equatable {
    case unavailable(String)
    case connecting
    case connected(sessionID: String)
    case failed(String)
}

@MainActor
protocol ZNLauncherDonorControlling: AnyObject {
    var state: ZNLauncherDonorState { get }
    func connect(to guestBundleIdentifier: String) async -> ZNLauncherDonorState
    func disconnect() async
}

@MainActor
final class ZNLauncherDonorManager: ObservableObject {
    @Published private(set) var state: ZNLauncherDonorState =
        .unavailable("The production Host-to-Guest XPC session adapter is not integrated yet.")

    private let controller: ZNLauncherDonorControlling?

    init(controller: ZNLauncherDonorControlling? = nil) {
        self.controller = controller
    }

    func connect(to guestBundleIdentifier: String) {
        guard let controller, !guestBundleIdentifier.isEmpty else { return }
        state = .connecting
        Task { state = await controller.connect(to: guestBundleIdentifier) }
    }

    func disconnect() {
        guard let controller else { return }
        Task {
            await controller.disconnect()
            state = controller.state
        }
    }
}
