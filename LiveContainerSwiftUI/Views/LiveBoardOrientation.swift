import SwiftUI
import UIKit

@MainActor enum LiveBoardOrientation {
    static var mask: UIInterfaceOrientationMask = .landscape
    static var owner: UUID?
    static var libraryMask: UIInterfaceOrientationMask {
        LCUtils.appGroupUserDefault.string(forKey: "ZNHomeScreenMode") == "portrait" ? .portrait : .landscape
    }
    // Global guest orientation selected in the Strata dock. Applied whenever
    // any LiveContainer app is handed the shared window, not only NxNative.
    static var guestMask: UIInterfaceOrientationMask = .landscape
    // Invalidate queued orientation requests when ownership or target changes.
    static var handoffGeneration: UInt64 = 0
    private static var requestGeneration: UInt64 = 0
    static func setGlobalGuestOrientation(landscape: Bool, window: UIWindow?) {
        guestMask = landscape ? .landscape : .allButUpsideDown
        handoffGeneration &+= 1
        // Keep the current observer owner until its release callback runs;
        // that callback has the real UIWindow and applies guestMask there.
        apply(guestMask, window: window)
    }
    static func setGuestOrientation(mode: String, window: UIWindow?) {
        // Keep the Library Home and Settings locked while allowing a Multitask
        // guest to follow the selected orientation policy.
        switch mode.lowercased() {
        case "auto": guestMask = .allButUpsideDown
        case "portrait": guestMask = .portrait
        case "landscape": guestMask = .landscape
        case "library": guestMask = libraryMask
        default: guestMask = libraryMask
        }
        handoffGeneration &+= 1
        apply(guestMask, window: window)
    }
    static func releaseForGuestLaunch(window: UIWindow?) {
        handoffGeneration &+= 1
        owner = nil
        // The same host-window policy applies to every guest, not only NxNative.
        apply(guestMask, window: window)
    }
    static func releaseForManagement(window: UIWindow?) {
        handoffGeneration &+= 1
        owner = nil
        // Return to the user's selected Library orientation after guest handoff.
        apply(libraryMask, window: window)
    }
    static func apply(_ requestedMask: UIInterfaceOrientationMask, window: UIWindow?) {
        // Home, Settings, and Multitask follow the persistent Library orientation policy.
        let next = requestedMask
        let changed = mask != next
        mask = next
        // A guest launch can request rotation before SwiftUI's window observer
        // is dismantled. Resolve the foreground key window instead of silently
        // dropping the request when the caller has no UIWindow reference.
        let targetWindow = window ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow })
        guard let targetWindow, let scene = targetWindow.windowScene else { return }
        let wrongOrientation = next == .allButUpsideDown
            ? scene.interfaceOrientation == .portraitUpsideDown
            : (next == .portrait && scene.interfaceOrientation != .portrait)
                || (next == .landscape && !scene.interfaceOrientation.isLandscape)
        guard changed || wrongOrientation else { return }
        requestGeneration &+= 1
        let generation = requestGeneration
        requestOrientation(next, scene: scene, window: targetWindow, generation: generation, attempt: 0)
    }
    private static func requestOrientation(
        _ next: UIInterfaceOrientationMask,
        scene: UIWindowScene,
        window: UIWindow?,
        generation: UInt64,
        attempt: Int
    ) {
        guard generation == requestGeneration else { return }
        if #available(iOS 16.0, *) {
            window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: next)) { _ in
                guard generation == requestGeneration, attempt < 3 else { return }
                let delays: [TimeInterval] = [0.15, 0.45, 1.0]
                DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) {
                    requestOrientation(next, scene: scene, window: window, generation: generation, attempt: attempt + 1)
                }
            }
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
    static func setLandscape(_ enabled: Bool, window: UIWindow?) {
        handoffGeneration &+= 1
        owner = nil
        apply(.landscape, window: window)
    }
}

// Called only while an NxNative guest is being installed in the active
// UIWindow. Keep the app-delegate mask aligned with the enforced Landscape
// orientation before UIKit processes the window-scene geometry request.
@objc(StrataNxGameOrientationBridge)
@MainActor final class StrataNxGameOrientationBridge: NSObject {
    @objc class func apply(_ landscape: NSNumber) {
        LiveBoardOrientation.handoffGeneration &+= 1
        LiveBoardOrientation.owner = nil
        LiveBoardOrientation.mask = .landscape
    }

    @objc class func applyAuto() {
        // Keep NxNative guests aligned with the Library-wide Landscape lock.
        // Do not release the host into portrait or automatic rotation.
        LiveBoardOrientation.handoffGeneration &+= 1
        LiveBoardOrientation.owner = nil
        LiveBoardOrientation.mask = .landscape
    }
}

struct LiveBoardOrientationLock: UIViewRepresentable {
    let mask: UIInterfaceOrientationMask
    var active: Bool = true
    final class WindowObserver: UIView {
        let token = UUID()
        var requestedMask: UIInterfaceOrientationMask = .landscape
        var enabled = false
        var applied = false
        var retired = false
        var revision: UInt64 = 0
        func apply() {
            guard window != nil, enabled, !retired else { return }
            applied = true
            LiveBoardOrientation.owner = token
            LiveBoardOrientation.apply(requestedMask, window: window)
        }
        func release() {
            revision &+= 1
            applied = false
            guard LiveBoardOrientation.owner == token else { return }
            LiveBoardOrientation.releaseForGuestLaunch(window: window)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            revision &+= 1
            applied = false
            if window == nil { release() } else { apply() }
        }
    }
    func makeUIView(context: Context) -> WindowObserver { WindowObserver() }
    func updateUIView(_ view: WindowObserver, context: Context) {
        guard !view.retired else { return }
        if view.requestedMask != mask || view.enabled != active {
            view.revision &+= 1
            view.applied = false
        }
        view.requestedMask = mask
        view.enabled = active
        guard active else {
            if LiveBoardOrientation.owner == view.token {
                LiveBoardOrientation.releaseForManagement(window: view.window)
            }
            view.applied = false
            return
        }
        guard !view.applied else { return }
        let revision = view.revision
        let generation = LiveBoardOrientation.handoffGeneration
        DispatchQueue.main.async { [weak view] in
            guard let view, view.revision == revision,
                  LiveBoardOrientation.handoffGeneration == generation else { return }
            view.apply()
        }
    }
    static func dismantleUIView(_ view: WindowObserver, coordinator: ()) {
        view.retired = true
        view.enabled = false
        view.release()
    }
}
struct LiveBoardLandscapeLock: View {
    let enabled: Bool
    var body: some View { LiveBoardOrientationLock(mask: .landscape, active: enabled) }
}
