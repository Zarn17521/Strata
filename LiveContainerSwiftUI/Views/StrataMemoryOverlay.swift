import SwiftUI
import Combine
import UIKit
import CoreFoundation

/// Floating memory readout above everything (including full-screen apps). Touches pass through.
/// Rows come from per-process samples written by StrataStartMemoryOverlaySampler.
@MainActor final class StrataMemoryOverlay {
    static let shared = StrataMemoryOverlay()
    static let key = "StrataMemoryOverlay"
    private var windows: [String: UIWindow] = [:]

    /// Install an overlay in each active Strata scene. The library and hosted
    /// game can use different scenes, so selecting the first scene is unreliable.
    func apply() {
        let inGame: Bool
        if #available(iOS 16.0, *) {
            inGame = MultitaskDockManager.immersiveOrientationActive
        } else {
            inGame = false
        }
        // The floating memory panel belongs to the immersive guest only.
        // Never create a host overlay over the Library, Settings, or launcher.
        guard LCUtils.appGroupUserDefault.bool(forKey: Self.key), inGame else {
            windows.values.forEach { $0.isHidden = true }
            windows.removeAll()
            return
        }

        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let activeIDs = Set(activeScenes.map { $0.session.persistentIdentifier })
        let staleIDs = windows.keys.filter { !activeIDs.contains($0) }
        for identifier in staleIDs {
            windows[identifier]?.isHidden = true
            windows.removeValue(forKey: identifier)
        }

        for scene in activeScenes {
            let identifier = scene.session.persistentIdentifier
            if let existing = windows[identifier], existing.windowScene === scene {
                existing.isHidden = false
                continue
            }

            windows[identifier]?.isHidden = true
            let overlay = StrataMemoryOverlayWindow(windowScene: scene)
            overlay.windowLevel = .alert + 3
            overlay.isUserInteractionEnabled = true
            overlay.backgroundColor = .clear
            let host = UIHostingController(rootView: StrataMemoryOverlayView())
            host.view.backgroundColor = .clear
            overlay.rootViewController = host
            overlay.isHidden = false
            windows[identifier] = overlay
        }
    }
}
private final class StrataMemoryOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let defaults = LCUtils.appGroupUserDefault
        let x = defaults.object(forKey: "StrataMemoryOverlayOffsetX") == nil ? 12.0 : defaults.double(forKey: "StrataMemoryOverlayOffsetX")
        let y = defaults.object(forKey: "StrataMemoryOverlayOffsetY") == nil ? 54.0 : defaults.double(forKey: "StrataMemoryOverlayOffsetY")
        // Only the HUD rectangle captures touches. Everything outside it remains
        // transparent to the game, while touches on the HUD reach SwiftUI's drag gesture.
        guard CGRect(x: x, y: y, width: 198, height: 120).contains(point) else { return nil }
        return super.hitTest(point, with: event) ?? rootViewController?.view
    }
}

private struct StrataMemorySample: Identifiable, Equatable {
    let pid: Int
    let role: String
    let name: String
    let footprint: UInt64?
    let footprintLabel: String
    let available: UInt64
    var id: Int { pid }
}

struct StrataMemoryOverlayView: View {
    @State private var samples: [StrataMemorySample] = []
    @State private var peaks: [Int: UInt64] = [:]
    @State private var peakTotal: UInt64 = 0
    @State private var bridgeSnapshot: ZNMemorySnapshot?
    @State private var donorConnected = false
    @State private var providerLimitBytes: UInt64?
    @State private var guestMappedStatus: String?
    @State private var guestHeapStatus = "UNKNOWN"
    @State private var donorUsedBytes: UInt64?
    private let timer = Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()

    @AppStorage("StrataMemoryOverlayOffsetX", store: LCUtils.appGroupUserDefault) private var offsetX = 12.0
    @AppStorage("StrataMemoryOverlayOffsetY", store: LCUtils.appGroupUserDefault) private var offsetY = 54.0
    @AppStorage("ZN_RAM_DONOR_AUTO", store: LCUtils.appGroupUserDefault) private var donorAuto = true
    @AppStorage("ZN_RAM_DONOR_MAX_MIB", store: LCUtils.appGroupUserDefault) private var donorLimitMiB = 768
    @State private var dragOrigin = CGPoint.zero
    @State private var displayOffset = CGPoint(x: 12, y: 54)
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(donorConnected ? Color.green : Color.red).frame(width: 7, height: 7)
                    Text("Provider Link")
                    Spacer(minLength: 4)
                    Text(donorConnected ? "CONNECTED" : "DISCONNECTED")
                        .foregroundStyle(donorConnected ? Color.green : Color.red)
                }
                metric("Provider Limit", providerLimitBytes.map { mb($0) } ?? "Not reported")
                metric("Region", guestMappedStatus ?? "Not mapped")
                metric("Heap", guestHeapStatus)
                metric("Game Process RAM", primarySample?.footprint.map { mb($0) } ?? "Not reported")
                metric("Donor Dirty", donorUsedBytes.map { mb($0) } ?? "Not reported")
                metric("Available · Pressure", availableBytes > 0 ? gb(availableBytes) + " · " + pressureLabel(availableBytes) : "Waiting…")
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.white)
            .monospacedDigit()
            .padding(.horizontal, 7).padding(.vertical, 6)
            .frame(width: 198, height: 120, alignment: .leading)
            .background(Color.black.opacity(0.90), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if !isDragging {
                        dragOrigin = displayOffset
                        isDragging = true
                    }
                    // Keep drag updates in view state; writing AppStorage on every
                    // touch event causes synchronous disk work and visible stutter.
                    displayOffset = CGPoint(
                        x: min(max(0, dragOrigin.x + value.translation.width), max(0, geometry.size.width - 198)),
                        y: min(max(0, dragOrigin.y + value.translation.height), max(0, geometry.size.height - 120))
                    )
                }
                .onEnded { _ in
                    offsetX = displayOffset.x
                    offsetY = displayOffset.y
                    isDragging = false
                })
            .offset(x: displayOffset.x, y: displayOffset.y)
        }
        // Match the overlay window's full-screen coordinate space so its touch
        // rectangle and the visible HUD remain aligned in portrait/landscape.
        .ignoresSafeArea()
        .background(Color.clear)
        .onReceive(timer) { _ in if !isDragging { refresh() } }
        .onAppear {
            displayOffset = CGPoint(x: offsetX, y: offsetY)
            refresh()
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 4)
            Text(value).lineLimit(1).minimumScaleFactor(0.65).multilineTextAlignment(.trailing)
        }
    }

    private var primarySample: StrataMemorySample? {
        samples.first(where: { $0.role == "guest" }) ?? samples.first(where: { $0.role == "helper" || $0.role == "app" }) ?? samples.first
    }
    private var availableBytes: UInt64 {
        primarySample?.available ?? samples.map { $0.available }.max() ?? 0
    }
    private var effectiveDonorLimitMiB: Int {
        let deviceCeiling = Int(ProcessInfo.processInfo.physicalMemory / 6 / 1_048_576)
        let configured = min(donorLimitMiB, max(0, deviceCeiling))
        guard donorAuto else { return configured }
        let reserve: UInt64 = 768 * 1_048_576
        guard availableBytes > reserve else { return 0 }
        let liveBudget = Int((availableBytes - reserve) / 2 / 1_048_576)
        return min(configured, liveBudget)
    }
    private var mainPeak: UInt64? {
        guard let sample = primarySample else { return nil }
        return peaks[sample.pid]
    }
    private func shortName(_ value: String) -> String {
        if value.contains("01007ef00011e000") { return "BOTW" }
        if value.lowercased().contains("nxnative") { return "NxNative Game" }
        return value.components(separatedBy: ".").last ?? value
    }

    private func refresh() {
        let captured = ZNMemoryProbe.capture(
            origin: "Memory Overlay",
            statusNote: "Resident set size for this process; physical memory is device RAM."
        )
        // Keep HUD samples local: they must not overwrite the LiveProcess heartbeat
        // shared with Settings through the App Group container.
        bridgeSnapshot = captured

        guard let group = LCSharedUtils.appGroupID(), let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            donorConnected = false
            providerLimitBytes = nil
            guestMappedStatus = nil
            guestHeapStatus = "UNKNOWN"
            donorUsedBytes = nil
            return
        }
        let now = Date().timeIntervalSince1970

        // Provider heartbeat is refreshed every five seconds by SideStore. A stale
        // registration must never remain green after SideStore exits or disconnects.
        let providerFile = root.appendingPathComponent("Library/StrataDiagnostics/donor-provider-status.json")
        if let data = try? Data(contentsOf: providerFile),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let timestamp = (value["timestamp"] as? NSNumber)?.doubleValue {
            let fresh = now >= timestamp && now - timestamp <= 15
            let registered = (value["status"] as? String) == "REGISTERED_WITH_LIBRARY"
            donorConnected = fresh && registered && ((value["providerListenerReady"] as? Bool) == true)
            providerLimitBytes = fresh ? (value["providerLimitBytes"] as? NSNumber)?.uint64Value : nil
        } else {
            donorConnected = false
            providerLimitBytes = nil
        }

        // Mapping is reported by the Host runtime lifecycle record, not the
        // Guest process heartbeat. A requested quota alone is never shown as mapped.
        let runtimeFile = root.appendingPathComponent("Library/StrataDiagnostics/donor-runtime-status.json")
        if let data = try? Data(contentsOf: runtimeFile),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let timestamp = (value["timestamp"] as? NSNumber)?.doubleValue,
           now >= timestamp && now - timestamp <= 35 {
            let heapAttached = (value["guestHeapBackingAttached"] as? Bool) == true
            let mapAcknowledged = (value["guestHeapBackingMapAcknowledged"] as? Bool) == true
            let regionMapped = (value["regionMapped"] as? Bool) == true
            let bytes = heapAttached
                ? ((value["guestHeapBackingBytes"] as? NSNumber)?.uint64Value ?? (value["mappedBytes"] as? NSNumber)?.uint64Value ?? 0)
                : ((value["mappedBytes"] as? NSNumber)?.uint64Value ?? (value["guestHeapBackingClaimedBytes"] as? NSNumber)?.uint64Value ?? 0)
            if heapAttached && bytes > 0 {
                guestHeapStatus = "Heap attached · " + mb(bytes)
            } else if value["guestHeapBackingAttached"] is Bool {
                guestHeapStatus = "NOT ATTACHED"
            } else {
                guestHeapStatus = "UNKNOWN"
            }
            if heapAttached && bytes > 0 {
                guestMappedStatus = "Mapped · " + mb(bytes)
            } else if mapAcknowledged && bytes > 0 {
                guestMappedStatus = "Map ACK only · " + mb(bytes)
            } else if regionMapped && bytes > 0 {
                guestMappedStatus = "Region mapped · unverified"
            } else {
                guestMappedStatus = nil
            }
        } else {
            guestMappedStatus = nil
            guestHeapStatus = "UNKNOWN"
        }

        // This field is populated only by verified Guest-side dirty-page telemetry.
        let usageFile = root.appendingPathComponent("Library/StrataDiagnostics/donor-guest-memory.json")
        if let data = try? Data(contentsOf: usageFile),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sampledAt = (value["sampledAt"] as? NSNumber)?.doubleValue,
           now >= sampledAt && now - sampledAt <= 35,
           (value["telemetryValid"] as? Bool) == true {
            donorUsedBytes = (value["dirtyBytes"] as? NSNumber)?.uint64Value
        } else {
            donorUsedBytes = nil
        }

        let directory = root.appendingPathComponent("Library/StrataDiagnostics/Live", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var byPID: [Int: StrataMemorySample] = [:]
        for file in files where file.lastPathComponent.hasPrefix("proc-") {
            guard let data = try? Data(contentsOf: file), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = value["pid"] as? Int, let time = value["time"] as? Double else { continue }
            if now - time > 4 { try? FileManager.default.removeItem(at: file); continue }
            byPID[pid] = StrataMemorySample(
                pid: pid, role: value["role"] as? String ?? "process",
                name: value["name"] as? String ?? "",
                footprint: (value["footprint"] as? NSNumber)?.uint64Value,
                footprintLabel: "process used",
                available: (value["available"] as? NSNumber)?.uint64Value ?? 0
            )
        }

        // Guest telemetry is authoritative for Guest-only footprint. Merge by PID
        // so an in-process Guest and Host/Helper process are represented only once.
        let guestMemoryFile = root.appendingPathComponent("Library/StrataDiagnostics/guest-memory.json")
        if let data = try? Data(contentsOf: guestMemoryFile),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let pid = (value["guestPid"] as? Int) ?? (value["pid"] as? Int),
           let sampledAt = value["sampledAt"] as? Double,
           now - sampledAt <= 35 {
            let guestFootprint = (value["footprintBytes"] as? NSNumber)?.uint64Value
            let processFootprint = (value["processFootprintBytes"] as? NSNumber)?.uint64Value
            let available = (value["availableBytes"] as? NSNumber)?.uint64Value ?? byPID[pid]?.available ?? 0
            let guestName = value["guest"] as? String ?? "Guest"
            if let guestFootprint {
                byPID[pid] = StrataMemorySample(
                    pid: pid, role: "guest", name: guestName,
                    footprint: guestFootprint, footprintLabel: "guest used",
                    available: available
                )
            } else if byPID[pid] == nil {
                byPID[pid] = StrataMemorySample(
                    pid: pid, role: "guest", name: guestName,
                    footprint: nil, footprintLabel: "process used",
                    available: available
                )
            }
        }
        let next = Array(byPID.values)
        let order = ["Strata": 0, "Strata + app": 0, "app": 1, "helper": 2]
        let sorted = next.sorted { (order[$0.role] ?? 3, $0.pid) < (order[$1.role] ?? 3, $1.pid) }
        if samples != sorted { samples = sorted }
        var nextPeaks: [Int: UInt64] = [:]
        for sample in sorted {
            if let footprint = sample.footprint {
                nextPeaks[sample.pid] = max(peaks[sample.pid] ?? 0, footprint)
            }
        }
        if peaks != nextPeaks { peaks = nextPeaks }
        let total = sorted.reduce(UInt64(0)) { $0 + ($1.footprint ?? 0) }
        if total > peakTotal { peakTotal = total }
    }
    private func label(_ s: StrataMemorySample) -> String {
        switch s.role {
        case "helper": return "Helper · " + s.name
        case "app": return s.name.isEmpty ? "App" : s.name
        case "guest": return "Guest · " + s.name
        default: return s.name.isEmpty || s.name == "Strata" || s.name == "ZN" ? "ZN" : "ZN · " + s.name
        }
    }
    private func color(_ role: String) -> Color { role == "helper" ? .orange : role == "app" ? .green : role == "guest" ? .purple : .cyan }
    // os_proc_available_memory() reports current system headroom, not an app memory limit.
    // Keep the HUD aligned with the sampler's 256 MB / 768 MB pressure thresholds.
    private func pressureColor(_ available: UInt64) -> Color {
        guard available > 0 else { return .white.opacity(0.6) }
        if available < 256 * 1024 * 1024 { return .red }
        if available < 768 * 1024 * 1024 { return .orange }
        return .green
    }
    private func mb(_ bytes: UInt64) -> String { bytes >= 1 << 30 ? String(format: "%.2f GB", Double(bytes) / 1_073_741_824) : "\(bytes >> 20) MB" }
    private func gb(_ bytes: UInt64) -> String { String(format: "%.1f GB", Double(bytes) / 1_073_741_824) }
    private func pressureLabel(_ available: UInt64) -> String {
        guard available > 0 else { return "UNKNOWN" }
        if available < 256 * 1024 * 1024 { return "CRITICAL" }
        if available < 768 * 1024 * 1024 { return "WARNING" }
        return "NORMAL"
    }
}


/// Small control sheet for the floating ZN HUD.
struct StrataHUDSettingsView: View {
    @AppStorage("ZNHUDEnabled", store: LCUtils.appGroupUserDefault)
    private var enabled = false

    private func hudMeasurement(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    var body: some View {
        Form {
            Section("Floating HUD") {
                Toggle("Show ZN's HUD", isOn: $enabled)
                    .accessibilityIdentifier("zn.hud.enabled")
                Text("The ZN guest HUD appears only inside a running game. iOS Available is estimated memory headroom, not guaranteed free RAM.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Measurements") {
                hudMeasurement("Donor Mode", "AUTO or MANUAL")
                hudMeasurement("Donor Limit", "Effective region quota; capped by device and available memory")
                hudMeasurement("Available RAM", "iOS estimated memory headroom; not guaranteed free RAM")
                hudMeasurement("RAM Used", "Resident memory of the process hosting this HUD")
                hudMeasurement("Donor Dirty Pages", "mincore modified-page estimate in the Donor window; not allocator live-bytes")
                hudMeasurement("Memory Pressure", "Estimated from available RAM thresholds")
            }
        }
        .onChange(of: enabled) { _ in
            LCUtils.appGroupUserDefault.synchronize()
            let notificationName = CFNotificationName(rawValue: "com.zarn17521.znlibrary.znhud.changed" as CFString)
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                notificationName, nil, nil, true
            )
        }
    }
}
