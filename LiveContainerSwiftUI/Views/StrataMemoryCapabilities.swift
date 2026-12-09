import SwiftUI
import StosSign_API
import StosSign_Auth
import StosSign_Common
import StosSign_Anisette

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
    @State private var snapshot: [String: Any] = [:]
    @State private var ramDonorStatus = "Not armed."
    @State private var entitlementReportURL: URL?
    private var signingTeam: String { snapshot["teamID"] as? String ?? "" }
    private var hostIdentity: String {
        StrataMemoryRequestPolicy.bundleIdentity(signedID: snapshot["hostSignedID"] as? String ?? "", team: signingTeam, fallback: Bundle.main.bundleIdentifier ?? "")
    }
    private var guestIdentity: String {
        StrataMemoryRequestPolicy.bundleIdentity(signedID: snapshot["guestSignedID"] as? String ?? "", team: signingTeam, fallback: snapshot["guestID"] as? String ?? "")
    }
    var body: some View {
        Form {
            Section("ZN Shared Memory Test") {
                Button {
                    guard let group = LCSharedUtils.appGroupID(),
                          let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                        ramDonorStatus = "Cannot access the Strata App Group container."
                        return
                    }
                    let reportURL = root.appendingPathComponent("Library/StrataDiagnostics/ram-donor-test.json")
                    try? FileManager.default.removeItem(at: reportURL)
                    LCUtils.appGroupUserDefault.set(true, forKey: "ZN_RAM_DONOR_TEST_ARMED")
                    LCUtils.appGroupUserDefault.synchronize()
                    ramDonorStatus = "Armed. Now launch a guest through the normal multitask/seamless path."
                } label: {
                    Label("Run Shared Memory Test on next guest launch", systemImage: "arrow.triangle.2.circlepath")
                }
                Text("The next guest launch runs the shared-memory lifecycle suite and Guest Bridge v1 session smoke test. It also runs sequential 128, 256, 384, 512, 768, and 1024 MB sparse virtual-mapping probes. Only three pages per stage are touched; this does NOT allocate that amount of physical RAM or prove physical RAM donation; the configured Host Donor ceiling is 768 MB, but the game allocator is not yet connected. Testing stops at the first failure, releases the mapping, and records each result in the JSON report. The previous report is cleared when you arm the test.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    guard let group = LCSharedUtils.appGroupID(),
                          let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                        ramDonorStatus = "Cannot access the Strata App Group container."
                        return
                    }
                    let url = root.appendingPathComponent("Library/StrataDiagnostics/ram-donor-test.json")
                    guard let data = try? Data(contentsOf: url),
                          let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          (report["schemaVersion"] as? NSNumber)?.intValue == 4,
                          report["testName"] as? String == "ZN Shared Memory Read Write Proof",
                          let json = String(data: data, encoding: .utf8) else {
                        ramDonorStatus = "No Schema v4 report yet. Arm the test and launch a guest first."
                        return
                    }
                    UIPasteboard.general.string = json
                    ramDonorStatus = "Schema v4 Donor Manager Lifecycle Proof JSON copied."
                } label: {
                    Label("Copy Shared Memory Proof JSON", systemImage: "doc.on.doc")
                }
                Button {
                    guard let group = LCSharedUtils.appGroupID(),
                          let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                        ramDonorStatus = "Cannot access the Strata App Group container."
                        entitlementReportURL = nil
                        return
                    }
                    let reportURL = root.appendingPathComponent("Library/StrataDiagnostics/app-group-entitlement.json")
                    guard let data = try? Data(contentsOf: reportURL),
                          let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          report["testName"] as? String == "ZN LiveProcess Signed App Group Entitlement" else {
                        ramDonorStatus = "No App Group entitlement report yet. Launch a guest through the normal path, return here, then try again."
                        entitlementReportURL = nil
                        return
                    }
                    let exportURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("app-group-entitlement-\(UUID().uuidString).json")
                    do {
                        try data.write(to: exportURL, options: .atomic)
                        entitlementReportURL = exportURL
                        let status = report["status"] as? String ?? "UNKNOWN"
                        ramDonorStatus = "Entitlement report ready. Runtime status: \(status)."
                    } catch {
                        entitlementReportURL = nil
                        ramDonorStatus = "Could not prepare entitlement report: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Prepare App Group Entitlement JSON", systemImage: "doc.badge.arrow.up")
                }
                if let entitlementReportURL {
                    if #available(iOS 16.0, *) {
                        ShareLink(item: entitlementReportURL) {
                            Label("Export App Group Entitlement JSON", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Text("JSON export sharing requires iOS 16 or newer.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    guard let report = LCUtils.strataWriteHostAppGroupEntitlementDiagnostic() as? [String: Any],
                          let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
                          let json = String(data: data, encoding: .utf8) else {
                        ramDonorStatus = "Could not create the Host App entitlement diagnostic."
                        return
                    }
                    UIPasteboard.general.string = json
                    let status = report["status"] as? String ?? "UNKNOWN"
                    ramDonorStatus = "Host App entitlement report copied. Runtime status: \(status)."
                } label: {
                    Label("Run & Copy Host App Entitlement Check", systemImage: "checkmark.shield")
                }
                Text(ramDonorStatus).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("ZN RAM Donor Runtime") {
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
                        ramDonorStatus = "No Donor runtime status yet. Turn RAM Donor ON for a game in the Switchboard, launch that game once, then return here."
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
                Text("Use the RAM Donor ON/OFF dock control for each selected game. ON starts the Host listener on the next launch; OFF prevents it on the next launch. A heap-backed status means the Donor file is attached to the first 512 MiB of Link's Awakening's guest heap; it does not report how many bytes the game has actually touched. GPU/alias allocations remain separate, and this does not add physical iPhone RAM.")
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
        .onAppear { snapshot = LCUtils.strataMemoryStatus() as? [String: Any] ?? [:] }
        .onDisappear { capability.signOut() }
        .alert("Apple verification code", isPresented: $capability.needsCode) {
            TextField("6-digit code", text: $capability.code).keyboardType(.numberPad)
            Button("Continue") { capability.submitCode() }
            Button("Cancel", role: .cancel) { capability.cancel() }
        } message: { Text("Enter the verification code Apple sent to your trusted device.") }
    }
}
