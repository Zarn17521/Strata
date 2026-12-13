import SwiftUI
import UniformTypeIdentifiers
import Security

struct LiveBoardJITSetup: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) private var provider = JITEnablerType.BuiltIn.rawValue
    @AppStorage("StrataJITDeviceAddress", store: LCUtils.appGroupUserDefault) private var deviceAddress = "10.7.0.1"
    @AppStorage("StrataJITRemotePairPort", store: LCUtils.appGroupUserDefault) private var remotePairPort = "49152"
    @ObservedObject private var session = LiveBoardJITSession.shared
    @State private var importing = false
    @State private var hasPairing = FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
    var body: some View {
        NavigationView {
            Form {
                Section("JIT method") {
                    Picker("Enable JIT using", selection: $provider) {
                        ForEach(JITEnablerType.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    Button("Use built-in JIT") { provider = JITEnablerType.BuiltIn.rawValue }
                    Text("Use the Library dock's JIT On/Off control to enable or disable Launch with JIT for the currently selected app. The selected provider is used when that app launches with JIT.").font(.footnote).foregroundStyle(.secondary)
                }
                if provider == JITEnablerType.BuiltIn.rawValue {
                    Section("One-time setup") {
                        Label(hasPairing ? "Pairing file imported" : "Pairing file needed", systemImage: hasPairing ? "checkmark.circle" : "doc.badge.plus")
                        Button(hasPairing ? "Replace pairing file" : "Import remote pairing file") { importing = true }
                        if hasPairing {
                            Button("Remove pairing file", role: .destructive) {
                                do { try FileManager.default.removeItem(at: LiveBoardBuiltInJIT.pairingURL); hasPairing = false; session.message = "Pairing file removed." }
                                catch { session.message = error.localizedDescription }
                            }
                        }
                        Text("Enable Developer Mode in iPhone Settings. Connect LocalDevVPN and Wi-Fi before using Launch with JIT. The first launch may download a developer disk image.")
                        Label(LCUtils.strataCanDebug() ? "Debugging permission available" : "Re-signing required: debugging permission missing", systemImage: LCUtils.strataCanDebug() ? "checkmark.shield" : "exclamationmark.shield")
                        Text("Built-in JIT uses a guest process to keep its debugger connection alive. Normal launch requests open that guest full-screen. Keep app extensions when installing ZN. On newer iOS versions, the guest may also need a compatible JIT script in its app settings.").foregroundStyle(.secondary)
                    }
                    Section("Device connection") {
                        TextField("Device IP (without /32)", text: $deviceAddress)
                            .keyboardType(.decimalPad).autocorrectionDisabled()
                        TextField("Remote pairing port", text: $remotePairPort)
                            .keyboardType(.numberPad)
                        Text("Copy the Device IP/Endpoint and RemotePair Port from your working SideStore connection. This does not change VPN settings.").font(.footnote).foregroundStyle(.secondary)
                    }.disabled(session.busy)
                    Section("Connection check") {
                        Button("Prepare device") { perform("prepare") }.disabled(session.busy || !hasPairing)
                        Button("Reset developer disk image cache") { perform("reset") }.disabled(session.busy || !hasPairing)
                        if session.busy {
                            ProgressView("Working…")
                            Button("Cancel") { session.cancel() }
                        }
                        if let operationSucceeded = session.success {
                            Label(operationSucceeded ? "Completed" : "Could not complete", systemImage: operationSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(operationSucceeded ? .green : .orange)
                        }
                        if !session.message.isEmpty { Text(session.message).font(.footnote).textSelection(.enabled).accessibilityIdentifier("jit.status") }
                    }
                    Section("Launch") {
                        Text("Touch and hold an app, or open its console options, and choose Launch with JIT. ZN prepares the device and connects its helper automatically. Errors appear in the launch window.")
                    }
                } else {
                    Section("External provider") {
                        Text("Configure pairing and the required connection in your selected provider, then choose Launch with JIT on an app.")
                        NavigationLink("Provider settings") { LCSettingsView() }
                    }
                }
                if provider != JITEnablerType.BuiltIn.rawValue && !session.message.isEmpty { Section { Text(session.message) } }
                Section("SideStore Certificate") {
                    LCJITSideStoreCertificateActions()
                }
                                Section { NavigationLink("JIT-less setup and diagnostics") { LCJITLessDiagnoseView() } }
            }.navigationTitle("JIT setup")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                    do {
                        let url = try result.get()
                        try LiveBoardBuiltInJIT.importPairing(url)
                        hasPairing = true
                        session.message = "Pairing file imported. Connect LocalDevVPN, then launch an app with JIT."
                    } catch { session.message = error.localizedDescription }
                }
        }.navigationViewStyle(.stack)
    }
    private func perform(_ operation: String) { session.start(operation) }
}


/// SideStore certificate import/refresh is kept beside JIT-less diagnostics so
/// users can complete the signing setup from the JIT workflow.
private struct LCJITSideStoreCertificateActions: View {
    @State private var certificateDataFound = LCUtils.certificateData() != nil
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var showBuiltinConfirmation = false
    private let store = LCUtils.store()

    private var storeName: String { store == .AltStore ? "AltStore" : "SideStore" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(certificateDataFound
                   ? "Refresh Certificate from SideStore"
                   : "Import Certificate from SideStore") {
                if UserDefaults.sideStoreExist() {
                    showBuiltinConfirmation = true
                } else {
                    openStoreImport()
                }
            }
            if certificateDataFound {
                Text("A signing certificate is already stored. Refreshing replaces it with the current certificate from SideStore.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Import the signing certificate and password from SideStore before running JIT-less diagnostics.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Import certificate from built-in SideStore?", isPresented: $showBuiltinConfirmation, titleVisibility: .visible) {
            Button("Import Certificate") { importBuiltinCertificate() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("ZN will read the signing certificate and password from SideStore's shared keychain.")
        }
        .alert("Certificate Import", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onOpenURL(perform: handleCertificateCallback)
    }

    private func openStoreImport() {
        let scheme = store == .AltStore ? "altstore-classic" : "sidestore"
        guard let url = URL(string: "\(scheme)://certificate?callback_template=livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29") else {
            errorMessage = "Could not create the certificate import link."
            return
        }
        UIApplication.shared.open(url) { opened in
            if !opened { errorMessage = "Could not open \(storeName). Make sure SideStore is installed." }
        }
    }

    private func importBuiltinCertificate() {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.kdt.livecontainer",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        var certificateQuery = base
        certificateQuery[kSecAttrAccount as String] = "signingCertificate"
        var certificateItem: CFTypeRef?
        let certificateStatus = SecItemCopyMatching(certificateQuery as CFDictionary, &certificateItem)
        guard certificateStatus == errSecSuccess, let certificate = certificateItem as? Data else {
            errorMessage = certificateStatus == errSecItemNotFound
                ? "SideStore signing certificate was not found in the shared keychain."
                : "Could not read the SideStore certificate (Keychain error \(certificateStatus))."
            return
        }

        var passwordQuery = base
        passwordQuery[kSecAttrAccount as String] = "signingCertificatePassword"
        var passwordItem: CFTypeRef?
        let passwordStatus = SecItemCopyMatching(passwordQuery as CFDictionary, &passwordItem)
        guard passwordStatus == errSecSuccess,
              let passwordData = passwordItem as? Data,
              let password = String(data: passwordData, encoding: .utf8) else {
            errorMessage = "Could not read the SideStore signing-certificate password (Keychain error \(passwordStatus))."
            return
        }
        saveCertificate(certificate, password: password)
    }

    private func handleCertificateCallback(_ url: URL) {
        guard url.host == "certificate",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let values = components.queryItems?.reduce(into: [String: String]()) { result, item in
            result[item.name.lowercased()] = item.value
        } ?? [:]
        guard let encoded = values["cert"],
              let password = values["password"],
              let data = Data(base64Encoded: encoded) else { return }
        saveCertificate(data, password: password)
    }

    private func saveCertificate(_ data: Data, password: String) {
        do {
            try LCSharedUtils.strataStoreSigningIdentity(data, password: password)
            for defaults in [LCUtils.appGroupUserDefault, UserDefaults.standard] {
                defaults.removeObject(forKey: "LCCertificateData")
                defaults.removeObject(forKey: "LCCertificatePassword")
            }
            LCUtils.appGroupUserDefault.set(Date(), forKey: "LCCertificateUpdateDate")
            certificateDataFound = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
