import SwiftUI
import UIKit
import StosSign_API
import StosSign_Auth
import StosSign_Common
import StosSign_Anisette
import SideStoreSupport

/// Own credentials entered by the user remain in memory for this sheet's session only.
@MainActor final class StrataMemoryCapabilities: ObservableObject {
    @Published var appleID = ""
    @Published var password = ""
    @Published var code = ""
    @Published var needsCode = false
    @Published var status = ""
    @Published private(set) var busy = false
    @Published private(set) var signedIn = false
    @Published private(set) var registrations: [AppID] = []
    @Published var selectedHost = ""
    @Published var selectedGuest = ""
    @Published private(set) var expectedHost = ""
    @Published private(set) var expectedGuest = ""
    private var registeredTargets: Set<String>? {
        StrataMemoryRequestPolicy.selectedTargets(host: selectedHost, guest: selectedGuest, registered: Set(registrations.map(\.identifier)))
    }
    var canApply: Bool { signedIn && !busy && registeredTargets != nil }
    private var session: AppleAPISession?
    private var team: Team?
    private var anisette: AnisetteManager?
    private var verification: ((String?) -> Void)?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func signIn(server: String, signingTeam: String, hostID: String, guestID: String) {
        guard !busy else { return }
        guard let url = URL(string: server), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            status = "Enter the HTTPS anisette server you use with SideStore."; return
        }
        guard !appleID.isEmpty, !password.isEmpty, !signingTeam.isEmpty, !hostID.isEmpty, !guestID.isEmpty else {
            status = "Enter your signing Apple ID and password. This installation must have a valid signing team."; return
        }
        expectedHost = hostID; expectedGuest = guestID
        registrations = []; selectedHost = ""; selectedGuest = ""
        busy = true; status = "Connecting…"
        let operation = UUID(); generation = operation
        let manager = AnisetteManager(); anisette = manager
        let email = appleID, secret = password
        task = Task {
            defer { if generation == operation { password = ""; code = ""; busy = false; task = nil } }
            do {
                let data = try await manager.getAnisetteData(anisetteURL: url)
                try Task.checkCancellation()
                let (account, authenticated) = try await AppleAPI.shared.authenticate(appleID: email, password: secret, anisetteData: data.anisette) { [weak self] callback in
                    await MainActor.run {
                        guard let self, self.generation == operation, !Task.isCancelled else { callback(nil); return }
                        self.verification = callback; self.code = ""; self.needsCode = true
                    }
                }
                try Task.checkCancellation()
                let teams = try await AppleAPI.shared.fetchTeamsForAccount(account: account, session: authenticated)
                guard let currentTeam = teams.first(where: { $0.identifier == signingTeam }) else {
                    throw NSError(domain: "StrataMemory", code: 1, userInfo: [NSLocalizedDescriptionKey: "This account does not contain ZN's signing team. Use the same Apple ID as SideStore."])
                }
                let registered = try await AppleAPI.shared.fetchAppIDsForTeam(team: currentTeam, session: authenticated)
                try Task.checkCancellation()
                guard generation == operation else { return }
                session = authenticated; team = currentTeam
                registrations = registered.sorted { $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending }
                selectedHost = registered.first(where: { $0.bundleIdentifier == hostID })?.identifier ?? ""
                selectedGuest = registered.first(where: { $0.bundleIdentifier == guestID })?.identifier ?? ""
                signedIn = true
                var missing: [String] = []
                if selectedHost.isEmpty { missing.append("ZN: " + hostID) }
                if selectedGuest.isEmpty { missing.append("Guest process: " + guestID) }
                if registered.isEmpty {
                    status = "Apple returned no registered App IDs for this signing team. Check SideStore's Apple ID and team. Refreshing cannot fix an account mismatch."
                } else if missing.isEmpty {
                    status = "Matching registrations found. Review both selections before applying."
                } else {
                    status = "No exact registration matched: " + missing.joined(separator: "; ") + ". Select the corresponding IDs shown in SideStore's App IDs list below. No capability has been changed."
                }
            } catch {
                if generation == operation { status = error is CancellationError ? "Cancelled." : error.localizedDescription }
            }
        }
    }
    func submitCode() {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count == 6, value.allSatisfy(\.isNumber), let callback = verification else { return }
        verification = nil; needsCode = false; callback(value); code = ""
    }
    func apply(bypass: Bool = false) {
        guard !busy, let session, let team, let selected = registeredTargets else { return }
        let requested = registrations.filter { selected.contains($0.identifier) }
        guard requested.count == selected.count else { return }
        busy = true; status = "Requesting capability…"
        let operation = UUID(); generation = operation
        task = Task {
            defer { if generation == operation { busy = false; task = nil } }
            var completed = 0
            do {
                let capabilities = bypass ? StrataMemoryRequestPolicy.bypassCapabilities : StrataMemoryRequestPolicy.capabilities
                for appID in requested {
                    try Task.checkCancellation()
                    _ = try await AppleAPI.shared.updateAppID(appID, capabilities: capabilities, team: team, session: session)
                    completed += 1
                }
                if generation == operation { status = "Apple accepted the capability requests. Reimport and install the current ZN IPA through SideStore, keeping all extensions. A refresh alone may not retain the entitlement. Then check Installed memory permissions; this message does not confirm extra memory is active." }
            } catch {
                if generation == operation {
                    status = bypass
                        ? "Apple refused the RAM bypass. The Increased Debugging Memory Limit is only available to paid Apple Developer Program accounts; free Apple IDs stay at the regular extra-memory limit. Your existing memory permission is unchanged. (\(error.localizedDescription))"
                        : "Completed \(completed) of \(requested.count) requests. " + error.localizedDescription
                }
            }
        }
    }
    func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        let callback = verification; verification = nil; needsCode = false; callback?(nil)
        anisette?.cancel(); anisette = nil
        password = ""; code = ""; busy = false; status = "Cancelled."
    }
    func signOut() { cancel(); session = nil; team = nil; registrations = []; selectedHost = ""; selectedGuest = ""; appleID = ""; signedIn = false; status = "Signed out." }
}

struct StrataMemorySettings: View {
    @StateObject private var capability = StrataMemoryCapabilities()
    @AppStorage("StrataAnisetteServer", store: LCUtils.appGroupUserDefault) private var server = ""
    @AppStorage("StrataMemoryOverlay", store: LCUtils.appGroupUserDefault) private var memoryOverlayEnabled = false
    @AppStorage("ZN_RAM_DONOR_AUTO", store: LCUtils.appGroupUserDefault) private var ramDonorAuto = true
    @AppStorage("ZN_RAM_DONOR_TEST_ARMED", store: LCUtils.appGroupUserDefault) private var donorRuntimeTestArmed = false
    @AppStorage("ZN_RAM_DONOR_MAX_MIB", store: LCUtils.appGroupUserDefault) private var ramDonorLimitMiB = 1024
    @AppStorage("ZN_RAM_DONOR_LIMIT_1024_MIGRATED", store: LCUtils.appGroupUserDefault) private var donorLimit1024Migrated = false
    private var deviceDonorCeilingMiB: Int { Int(ProcessInfo.processInfo.physicalMemory / 6 / 1_048_576) }
    private var systemAvailableMiB: UInt64 {
        (snapshot["availableMB"] as? NSNumber)?.uint64Value ?? 0
    }
    private var effectiveDonorLimitMiB: Int {
        let deviceAndUserCeiling = min(ramDonorLimitMiB, max(0, deviceDonorCeilingMiB))
        guard ramDonorAuto else { return deviceAndUserCeiling }
        let reserveMiB: UInt64 = 768
        guard systemAvailableMiB > reserveMiB else { return 0 }
        let liveBudgetMiB = Int((systemAvailableMiB - reserveMiB) / 2)
        return min(deviceAndUserCeiling, liveBudgetMiB)
    }
    @State private var snapshot: [String: Any] = [:]
    @State private var ramDonorStatus = "Not checked."
    @AppStorage("ZN_RAM_DONOR_DIAGNOSTICS_ENABLED", store: LCUtils.appGroupUserDefault) private var donorDiagnosticsEnabled = true
    @AppStorage("ZN_RAM_DONOR_LIVE_MONITOR_ENABLED", store: LCUtils.appGroupUserDefault) private var donorLiveMonitor = false
    @AppStorage("ZN_RAM_DONOR_DIAGNOSTIC_HISTORY", store: LCUtils.appGroupUserDefault) private var donorHistoryJSON = "[]"
    @State private var donorDiagnosticReportText = ""
    @State private var donorDiagnosticSummary = "No diagnostic run yet."
    @State private var donorRuntimeTestStatus = "No device runtime test has been armed."
    @State private var donorDiagnosticExportURL: URL?
    private func presentDonorReportShareSheet() {
        guard let url = donorDiagnosticExportURL else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let keyWindow = windows.first { $0.isKeyWindow }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = keyWindow
            popover.sourceRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        var presenter = keyWindow?.rootViewController
        while let presented = presenter?.presentedViewController { presenter = presented }
        presenter?.present(activity, animated: true)
    }

    private func copyDonorRuntimeTestReport() {
        guard let group = LCSharedUtils.appGroupID(),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            donorRuntimeTestStatus = "App Group container unavailable; no device test report can be read."
            return
        }
        let url = root.appendingPathComponent("Library/StrataDiagnostics/ram-donor-test.json")
        guard let data = try? Data(contentsOf: url),
              let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              report["testName"] as? String == "ZN Shared Memory Read Write Proof",
              let json = String(data: data, encoding: .utf8) else {
            donorRuntimeTestStatus = "No device runtime test report yet. Arm the test, launch a Donor-enabled guest, then return here."
            return
        }
        UIPasteboard.general.string = json
        let passed = report["runtimeChecksPassed"] as? Bool == true
        let crossProcess = report["crossProcessVerified"] as? Bool == true
        let mode = report["executionMode"] as? String ?? "UNKNOWN"
        let jetsam = report["jetsamStatus"] as? String ?? "NOT_REPORTED"
        donorRuntimeTestStatus = "Report copied. Transport/lifecycle: \(passed ? "PASS" : "FAIL"). Mode: \(mode). Cross-process: \(crossProcess ? "verified" : "not verified"). Jetsam: \(jetsam). This does not prove production game-heap backing or extra physical RAM."
    }

    private var donorHistory: [[String: String]] {
        guard let data = donorHistoryJSON.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([[String: String]].self, from: data)) ?? []
    }
    private var signingTeam: String { snapshot["teamID"] as? String ?? "" }
    private var hostIdentity: String {
        StrataMemoryRequestPolicy.bundleIdentity(signedID: snapshot["hostSignedID"] as? String ?? "", team: signingTeam, fallback: Bundle.main.bundleIdentifier ?? "")
    }
    private var guestIdentity: String {
        StrataMemoryRequestPolicy.bundleIdentity(signedID: snapshot["guestSignedID"] as? String ?? "", team: signingTeam, fallback: snapshot["guestID"] as? String ?? "")
    }
    var body: some View {
        Form {
            Section("Floating Memory Overlay") {
                Toggle(isOn: $memoryOverlayEnabled) {
                    Label("Floating Memory Overlay", systemImage: "memorychip")
                }
                Text("Show the floating memory panel only while a game is open in immersive Game Mode. It stays hidden on the Library Home Screen and Settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("SideStore Donor Provider") {
                Label("Built-in SideStore · Donor Provider", systemImage: "externaldrive.connected.to.line.below")
                    .font(.headline)
                Text("Provider UI lives here in ZN’s Library. The Provider service runs inside the built-in SideStore LiveProcess; it is not a separate SideStore Settings screen.")
                    .font(.footnote).foregroundStyle(.secondary)
                if #available(iOS 17.0, *) {
                    Button {
                        Task {
                            ramDonorStatus = "Starting the built-in SideStore session…"
                            do {
                                _ = try await RefreshAllAppsIntent().perform()
                                snapshot = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:]
                                _ = runDonorDiagnostics(deep: false)
                                ramDonorStatus = "Built-in SideStore refresh session finished. Check the Provider status below; this does not by itself prove registration."
                            } catch {
                                ramDonorStatus = "SideStore session failed: " + error.localizedDescription
                            }
                        }
                    } label: {
                        Label("Start Provider via SideStore Refresh", systemImage: "play.circle.fill")
                    }
                    Text("This starts the existing Refresh All Apps flow, which launches the built-in SideStore LiveProcess and passes the Donor Provider rendezvous data. It may refresh app signing periods as part of that flow.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Starting the built-in Provider from this screen requires iOS 17 or later.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    snapshot = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:]
                    guard let group = LCSharedUtils.appGroupID(),
                          let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                        ramDonorStatus = "Provider status unavailable: App Group container cannot be opened."
                        return
                    }
                    let url = root.appendingPathComponent("Library/StrataDiagnostics/donor-provider-status.json")
                    guard let data = try? Data(contentsOf: url),
                          let provider = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        ramDonorStatus = "Provider status file is not available yet. Start the built-in SideStore Provider first."
                        return
                    }
                    let timestamp = (provider["timestamp"] as? NSNumber)?.doubleValue ?? 0
                    let age = Date().timeIntervalSince1970 - timestamp
                    let fresh = timestamp > 0 && age >= 0 && age <= 15
                    let status = provider["status"] as? String ?? "UNKNOWN"
                    let ready = provider["providerListenerReady"] as? Bool == true
                    let limit = (provider["providerLimitBytes"] as? NSNumber)?.uint64Value ?? 0
                    let limitText = limit > 0 ? "\(limit / 1_048_576) MiB" : "not reported"
                    ramDonorStatus = fresh && status == "REGISTERED_WITH_LIBRARY" && ready
                        ? "Provider CONNECTED · Limit: \(limitText) · Fresh status."
                        : "Provider not confirmed · State: \(status) · Fresh: \(fresh ? "Yes" : "No") · Limit: \(limitText)."
                } label: {
                    Label("Refresh Provider Status", systemImage: "arrow.clockwise")
                }
                Button {
                    _ = runDonorDiagnostics(deep: false)
                } label: {
                    Label("Quick Donor Check", systemImage: "checkmark.circle")
                }
                Button {
                    _ = runDonorDiagnostics(deep: true)
                } label: {
                    Label("Deep Donor Diagnostics", systemImage: "waveform.path.ecg")
                }
                Button {
                    if let report = runDonorDiagnostics(deep: false) {
                        UIPasteboard.general.string = report
                        ramDonorStatus = "Quick diagnostic report copied."
                    }
                } label: {
                    Label("Copy Diagnostics Report JSON", systemImage: "doc.on.doc")
                }
                Toggle("Enable Donor Diagnostics", isOn: $donorDiagnosticsEnabled)
                Toggle("Live Donor Monitor (5 sec)", isOn: $donorLiveMonitor)
                    .disabled(!donorDiagnosticsEnabled)
                Text(ramDonorStatus).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                Text(donorDiagnosticSummary).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("ZN RAM Donor Runtime") {
                Toggle("Auto Adjust Donor Capacity", isOn: $ramDonorAuto)
                Stepper(value: $ramDonorLimitMiB, in: 128...1024, step: 64) {
                    HStack {
                        Label("Maximum Auto Ceiling (1024 MiB)", systemImage: "memorychip")
                        Spacer()
                        Text("\(ramDonorLimitMiB) MiB").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if ramDonorAuto {
                    Text(systemAvailableMiB > 0
                         ? "Auto is ON. SideStore Provider checks its own live iOS memory headroom from the Provider process for every new region, keeps 768 MiB for iOS, and uses at most half of the remaining headroom. This estimate uses the Library host sample and may differ from the Provider. Estimated ceiling: \(effectiveDonorLimitMiB) MiB. Refresh status to update it."
                         : "Auto is ON. Host checks live iOS memory headroom for every new region and keeps a 768 MiB safety reserve. Refresh status to see the current estimate.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Auto is OFF. The selected ceiling is still clamped to one-sixth of this device’s physical RAM. Existing mapped regions are not revoked when the setting changes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    guard let group = LCSharedUtils.appGroupID(),
                          let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                        ramDonorStatus = "Cannot access the Strata App Group container."
                        return
                    }
                    let url = root.appendingPathComponent("Library/StrataDiagnostics/donor-runtime-status.json")
                    guard let data = try? Data(contentsOf: url),
                          let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          report["testName"] as? String == "ZN RAM Donor Runtime Status",
                          let json = String(data: data, encoding: .utf8) else {
                        ramDonorStatus = "No Donor runtime status yet. Enable RAM Donor for a game and launch it once."
                        return
                    }
                    UIPasteboard.general.string = json
                    let status = report["status"] as? String ?? "UNKNOWN"
                    let mapped = report["regionMapped"] as? Bool == true
                    let heapBacking = report["guestHeapBackingAttached"] as? Bool == true
                    let heapBytes = (report["guestHeapBackingBytes"] as? NSNumber)?.uint64Value ?? 0
                    let heapText = heapBacking ? "\(heapBytes / 1048576) MiB" : "No"
                    ramDonorStatus = "Donor status copied: \(status). Region mapped: \(mapped ? "Yes" : "No"). Guest heap backing: \(heapText)."
                } label: {
                    Label("Copy Donor Runtime Status JSON", systemImage: "doc.on.doc")
                }
                Text(ramDonorStatus).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                Text("The configured value is a mapped-region ceiling, not extra physical RAM. The Auto ceiling is shared by all games and adapts to each supported device and its live memory headroom. Mapping does not prove physical pages were touched or that guest allocations use this region; GPU and alias mappings remain separate.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Device Runtime Test") {
                Label(donorRuntimeTestArmed ? "One-time test is ARMED" : "One-time test is disarmed",
                      systemImage: donorRuntimeTestArmed ? "timer" : "checkmark.circle")
                    .foregroundStyle(donorRuntimeTestArmed ? .orange : .secondary)
                Button {
                    donorRuntimeTestArmed = true
                    donorRuntimeTestStatus = "ARMED. Start the built-in SideStore Provider, then launch a Donor-enabled guest app once. The bounded test runs before the guest starts."
                } label: {
                    Label("Arm One-time Device Runtime Test", systemImage: "play.circle.fill")
                }
                .disabled(donorRuntimeTestArmed)
                Button(role: .destructive) {
                    donorRuntimeTestArmed = false
                    donorRuntimeTestStatus = "Test disarmed. No new runtime test will start."
                } label: {
                    Label("Disarm Runtime Test", systemImage: "stop.circle")
                }
                .disabled(!donorRuntimeTestArmed)
                Button {
                    copyDonorRuntimeTestReport()
                } label: {
                    Label("Copy Device Runtime Test JSON", systemImage: "doc.on.doc")
                }
                Text(donorRuntimeTestStatus).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Workflow: arm once, ensure the built-in SideStore Provider is running, then launch a Donor-enabled guest app. The test runs in LiveProcess before guest startup (up to 180 seconds), writes ram-donor-test.json, and clears the one-shot flag. Return here to copy the report. The report proves only its recorded XPC/shared-memory transport and lifecycle checks; it does not prove production game-heap allocation or physical RAM donation. Jetsam must be checked in iOS device diagnostics.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Installed memory permissions") {
                Label(snapshot["hostMemory"] as? Bool == true ? "ZN: extra memory allowed" : "ZN: standard memory permission", systemImage: "memorychip")
                Label(snapshot["guestMemory"] as? Bool == true ? "Guest process: extra memory requested in signature" : "Guest process: standard memory signature", systemImage: "app.connected.to.app.below.fill")
                Label(snapshot["hostDebugMemory"] as? Bool == true ? "ZN: RAM bypass (debugging limit) in signature" : "ZN: RAM bypass not in signature", systemImage: "bolt.horizontal.circle")
                Label(snapshot["guestDebugMemory"] as? Bool == true ? "Guest process: RAM bypass in signature" : "Guest process: RAM bypass not in signature", systemImage: "bolt.horizontal.circle")
                Text("Available to ZN now: \(snapshot["availableMB"] as? UInt64 ?? (snapshot["availableMB"] as? NSNumber)?.uint64Value ?? 0) MB")
                Button("Refresh status") { snapshot = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:] }
            }
            Section("Latest running-app memory sample") {
                if let sample = snapshot["guestSample"] as? [String: Any],
                   let timestamp = sample["sampledAt"] as? Double,
                   let guest = sample["guest"] as? String {
                    Text(guest).font(.headline)
                    Text("PID: \(sample["pid"] as? Int ?? 0)").font(.caption)
                    let inProcess = sample["executionMode"] as? String == "inProcess"
                    Text(inProcess ? "Normal launch: runs inside ZN's process" : "Runs in a separate guest process").font(.caption)
                    Label(sample["increasedMemoryEntitlement"] as? Bool == true ? "Running process: extra memory entitlement present" : "Running process: standard memory entitlement", systemImage: "memorychip")
                    if sample["availableReported"] as? Bool == true, let bytes = sample["availableBytes"] as? NSNumber {
                        Text("Available to running app at sample: \(bytes.uint64Value / 1_048_576) MB")
                    } else { Text("iOS did not report memory headroom for this process.") }
                    if sample["footprintReported"] as? Bool == true, let bytes = sample["footprintBytes"] as? NSNumber {
                        Text("Running app memory used at sample: \(bytes.uint64Value / 1_048_576) MB")
                    }
                    if let peak = sample["peakFootprintBytes"] as? NSNumber {
                        Text("Peak footprint: \(peak.uint64Value / 1_048_576) MB")
                    }
                    if let minimum = sample["minimumAvailableBytes"] as? NSNumber {
                        Text("Minimum available: \(minimum.uint64Value / 1_048_576) MB")
                    }
                    if let seconds = sample["sessionSeconds"] as? NSNumber {
                        Text("Session: \(seconds.intValue / 60) min")
                    }
                    Text("Sampled: " + Date(timeIntervalSince1970: timestamp).formatted(date: .abbreviated, time: .standard)).font(.caption)
                    Button("Copy app memory report") {
                        if let data = try? JSONSerialization.data(withJSONObject: sample, options: [.prettyPrinted, .sortedKeys]) {
                            UIPasteboard.general.string = String(data: data, encoding: .utf8)
                        }
                    }
                    Text("This is a saved sample from the process running the app, not a live reservation or a fixed memory limit. Samples update approximately every ten seconds while that process can run.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Launch an app with R20, let it run briefly, then return here and tap Refresh status. Normal and Launch with JIT launches are both measured.")
                }
            }
            Section {
                if !capability.signedIn {
                    TextField("SideStore anisette server (HTTPS)", text: $server).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Signing Apple ID", text: $capability.appleID).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                    SecureField("Password", text: $capability.password)
                    Button("Sign in to Apple") { capability.signIn(server: server, signingTeam: signingTeam, hostID: hostIdentity, guestID: guestIdentity) }.disabled(capability.busy)
                } else {
                    Text("Signed ZN ID: " + capability.expectedHost).font(.footnote).textSelection(.enabled)
                    Text("Signed guest ID: " + capability.expectedGuest).font(.footnote).textSelection(.enabled)
                    Picker("ZN registration", selection: $capability.selectedHost) {
                        Text("Choose registration").tag("")
                        ForEach(capability.registrations, id: \.identifier) { registration in
                            Text(registration.name + " — " + registration.bundleIdentifier).tag(registration.identifier)
                        }
                    }
                    Picker("Guest-process registration", selection: $capability.selectedGuest) {
                        Text("Choose registration").tag("")
                        ForEach(capability.registrations, id: \.identifier) { registration in
                            Text(registration.name + " — " + registration.bundleIdentifier).tag(registration.identifier)
                        }
                    }
                    Text("Select only the ZN and LiveProcess IDs belonging to your SideStore installation. If SideStore uses one shared registration for both, select it in both fields. No IDs are created or changed until you tap Apply.").font(.footnote).foregroundStyle(.secondary)
                    Button("Apply extra memory to selected registrations") { capability.apply() }.disabled(!capability.canApply)
                    Button("Apply RAM bypass (experimental)") { capability.apply(bypass: true) }.disabled(!capability.canApply)
                    Text("RAM bypass adds Apple's Increased Debugging Memory Limit. It only raises the limit while a debugger is attached, so use it with Launch with JIT; ordinary launches stay at the regular extra-memory limit. Apple may refuse it for some accounts. iOS still decides the final amount.").font(.footnote).foregroundStyle(.secondary)
                    Button("Sign out") { capability.signOut() }
                }
                if capability.busy { ProgressView("Working…"); Button("Cancel") { capability.cancel() } }
                if !capability.status.isEmpty { Text(capability.status).font(.footnote).textSelection(.enabled) }
            } header: { Text("Enable extra memory") } footer: {
                Text("Use the same Apple ID and trusted anisette server as SideStore. Credentials stay in memory for this session. After applying, reinstall through SideStore and keep all extensions. iOS decides the memory available on your device.")
            }
        }
        .navigationTitle("Memory").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !donorLimit1024Migrated {
                if ramDonorLimitMiB == 768 { ramDonorLimitMiB = 1024 }
                donorLimit1024Migrated = true
            }
            snapshot = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:]
            StrataMemoryOverlay.shared.apply()
        }
        .onChange(of: memoryOverlayEnabled) { _ in StrataMemoryOverlay.shared.apply() }
        .onDisappear { capability.signOut() }
        .task(id: donorDiagnosticsEnabled && donorLiveMonitor) {
            guard donorDiagnosticsEnabled && donorLiveMonitor else { return }
            while !Task.isCancelled {
                _ = runDonorDiagnostics(deep: false)
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
            }
        }
        .alert("Apple verification code", isPresented: $capability.needsCode) {
            TextField("6-digit code", text: $capability.code).keyboardType(.numberPad)
            Button("Continue") { capability.submitCode() }
            Button("Cancel", role: .cancel) { capability.cancel() }
        } message: { Text("Enter the verification code Apple sent to your trusted device.") }
    }

    private func runDonorDiagnostics(deep: Bool) -> String? {
        let fileManager = FileManager.default
        let expectedFiles = ["donor-provider-status.json", "donor-bootstrap-status.json",
                             "donor-runtime-status.json", "ram-donor-test.json"]
        var collected: [String: Any] = [:]
        var fileStates: [String: String] = [:]
        var missing = expectedFiles
        guard let groupID = LCSharedUtils.appGroupID(),
              let root = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            return finalizeDonorReport(deep: deep, files: collected,
                                       fileStates: ["appGroup": "unavailable"],
                                       missing: expectedFiles, rootAvailable: false)
        }
        let directory = root.appendingPathComponent("Library/StrataDiagnostics", isDirectory: true)
        func readDiagnosticFile(_ url: URL, key: String) {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values?.fileSize, size > 512 * 1024 {
                fileStates[key] = "skipped: larger than 512 KiB"
                return
            }
            guard let data = try? Data(contentsOf: url) else {
                fileStates[key] = "unavailable"
                return
            }
            if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                collected[key] = object
                fileStates[key] = "available"
            } else if let text = String(data: data, encoding: .utf8) {
                collected[key] = ["rawText": text]
                fileStates[key] = "available as text"
            } else {
                fileStates[key] = "unreadable"
            }
            missing.removeAll { $0 == key }
        }
        for name in expectedFiles {
            let url = directory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path) { readDiagnosticFile(url, key: name) }
            else { fileStates[name] = "unavailable" }
        }
        if deep,
           let enumerator = fileManager.enumerator(at: directory,
                                                   includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                   options: [.skipsHiddenFiles]) {
            var scanned = 0
            for case let url as URL in enumerator {
                guard scanned < 80 else { break }
                guard ["json", "log", "txt"].contains(url.pathExtension.lowercased()) else { continue }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let relative = String(url.path.dropFirst(directory.path.count + 1))
                readDiagnosticFile(url, key: relative)
                scanned += 1
            }
            fileStates["deepScan"] = "scanned \(scanned) JSON/log/text files (maximum 80)"
        } else if deep {
            fileStates["deepScan"] = "diagnostics directory unavailable"
        }
        return finalizeDonorReport(deep: deep, files: collected, fileStates: fileStates,
                                   missing: missing, rootAvailable: true)
    }

    private func finalizeDonorReport(deep: Bool, files: [String: Any],
                                     fileStates: [String: String], missing: [String],
                                     rootAvailable: Bool) -> String? {
        let memory = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:]
        let provider = files["donor-provider-status.json"] as? [String: Any] ?? [:]
        let runtime = files["donor-runtime-status.json"] as? [String: Any] ?? [:]
        let now = Date()
        let providerStatus = provider["status"] as? String ?? "Unavailable"
        let runtimeStatus = runtime["status"] as? String ?? "Unavailable"
        let providerPayload: Any = provider.isEmpty ? NSNull() : provider
        let runtimePayload: Any = runtime.isEmpty ? NSNull() : runtime
        let bootstrapPayload: Any
        if let explicitBootstrap = files["donor-bootstrap-status.json"] {
            bootstrapPayload = explicitBootstrap
        } else if !provider.isEmpty {
            bootstrapPayload = [
                "source": "donor-provider-status.json",
                "stage": provider["status"] ?? NSNull(),
                "message": provider["message"] ?? NSNull(),
                "providerPID": provider["pid"] ?? NSNull(),
                "libraryPID": provider["libraryPID"] ?? NSNull(),
                "providerListenerReady": provider["providerListenerReady"] ?? NSNull(),
                "sessionIDPresent": provider["sessionIDPresent"] ?? NSNull()
            ]
        } else {
            bootstrapPayload = NSNull()
        }
        let testPayload: Any = files["ram-donor-test.json"] ?? NSNull()
        let report: [String: Any] = [
            "schemaVersion": 1,
            "reportType": deep ? "ZN RAM Donor Deep Search Report" : "ZN RAM Donor Quick Check",
            "generatedAt": ISO8601DateFormatter().string(from: now),
            "device": ["model": UIDevice.current.model,
                       "systemVersion": UIDevice.current.systemVersion,
                       "physicalMemoryBytes": ProcessInfo.processInfo.physicalMemory],
            "appGroupAvailable": rootAvailable,
            "providerStatus": providerPayload,
            "bootstrapStatus": bootstrapPayload,
            "guestRuntimeStatus": runtimePayload,
            "donorTestReport": testPayload,
            "hostMemorySnapshot": [
                "availableMB": memory["availableMB"] ?? NSNull(),
                "hostMemoryEntitlement": memory["hostMemory"] ?? NSNull(),
                "guestMemoryEntitlement": memory["guestMemory"] ?? NSNull(),
                "hostDebugMemoryEntitlement": memory["hostDebugMemory"] ?? NSNull(),
                "guestDebugMemoryEntitlement": memory["guestDebugMemory"] ?? NSNull(),
                "guestSample": memory["guestSample"] ?? NSNull()
            ],
            "fileStates": fileStates,
            "missingExpectedFiles": missing,
            "diagnosticFiles": files,
            "history": donorHistory
        ]
        guard JSONSerialization.isValidJSONObject(report),
              let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            donorDiagnosticSummary = "Could not encode the diagnostic report."
            return nil
        }
        let summary = "Provider: \(providerStatus) · Guest runtime: \(runtimeStatus) · Expected files unavailable: \(missing.count) · Mode: \(deep ? "Deep scan" : "Quick check")"
        donorDiagnosticReportText = json
        donorDiagnosticSummary = summary
        var history = donorHistory
        history.insert(["timestamp": ISO8601DateFormatter().string(from: now), "summary": summary], at: 0)
        if history.count > 20 { history = Array(history.prefix(20)) }
        if let historyData = try? JSONEncoder().encode(history),
           let historyText = String(data: historyData, encoding: .utf8) {
            donorHistoryJSON = historyText
        }
        return json
    }
}
