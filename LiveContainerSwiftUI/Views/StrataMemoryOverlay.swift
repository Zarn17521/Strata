import SwiftUI
import UIKit

/// Floating memory readout above everything (including full-screen apps). Touches pass through.
/// Rows come from per-process samples written by StrataStartMemoryOverlaySampler.
@MainActor final class StrataMemoryOverlay {
    static let shared = StrataMemoryOverlay()
    static let key = "StrataMemoryOverlay"
    private var window: UIWindow?
    func apply() {
        let enabled = LCUtils.appGroupUserDefault.bool(forKey: Self.key)
        if !enabled { window?.isHidden = true; window = nil; return }
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let overlay = UIWindow(windowScene: scene)
        overlay.windowLevel = .alert + 3
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        let host = UIHostingController(rootView: StrataMemoryOverlayView())
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        overlay.isHidden = false
        window = overlay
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
    private let timer = Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "memorychip").foregroundStyle(.cyan)
                Text("ZN MEMORY").font(.system(size: 10, weight: .bold, design: .rounded)).tracking(0.8)
                Spacer()
                Circle().fill(.green).frame(width: 6, height: 6)
                Text("LIVE").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            }
            if let main = primarySample {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(main.name.isEmpty ? "Game Process" : shortName(main.name))
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.8))
                        Text(main.footprint.map { mb($0) } ?? "—")
                            .font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("USED").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                        Text(main.footprint == nil ? "Not available" : "Process RAM")
                            .font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.75))
                    }
                }
            } else {
                Text("Waiting for game memory…").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            }
            Divider().overlay(Color.white.opacity(0.25))
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DEVICE AVAILABLE").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                    Text(availableBytes > 0 ? mb(availableBytes) : "—")
                        .font(.system(size: 16, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(pressureColor(availableBytes))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("PEAK USED").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                    Text(mainPeak.map { mb($0) } ?? "—")
                        .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            }
            if let snapshot = bridgeSnapshot {
                HStack {
                    Text("ZN App")
                    Spacer()
                    Text("Resident \(Int(snapshot.residentMB)) MB").monospacedDigit()
                }
                .font(.system(size: 8, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.55))
            }
        }
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .foregroundStyle(.white)
        .padding(9)
        .frame(width: 190)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .padding(.top, 44).padding(.leading, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(timer) { _ in refresh() }
        .onAppear(perform: refresh)
    }

    private var primarySample: StrataMemorySample? {
        samples.first(where: { $0.role == "guest" }) ?? samples.first(where: { $0.role == "helper" || $0.role == "app" }) ?? samples.first
    }
    private var availableBytes: UInt64 {
        primarySample?.available ?? samples.map { $0.available }.max() ?? 0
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
            origin: "ZN HUD",
            statusNote: "Resident set size for this process; physical memory is device RAM."
        )
        // Keep HUD samples local: they must not overwrite the LiveProcess heartbeat
        // shared with Settings through the App Group container.
        bridgeSnapshot = captured

        guard let group = LCSharedUtils.appGroupID(), let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return }
        let directory = root.appendingPathComponent("Library/StrataDiagnostics/Live", isDirectory: true)
        let now = Date().timeIntervalSince1970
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
        let guestFile = root.appendingPathComponent("Library/StrataDiagnostics/guest-memory.json")
        if let data = try? Data(contentsOf: guestFile),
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
            } else if let processFootprint {
                // Show process footprint without labeling it as Guest-only memory.
                byPID[pid] = StrataMemorySample(
                    pid: pid, role: "guest", name: guestName,
                    footprint: processFootprint, footprintLabel: "process used",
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
}
