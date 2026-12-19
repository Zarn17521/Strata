import SwiftUI

/// A conservative library audit. Scanning is read-only; this screen never deletes
/// app bundles, containers, keychain entries, or temporary files automatically.
struct StrataLibraryRepairView: View {
    private struct Finding: Identifiable, Sendable {
        enum Kind: String, Sendable { case brokenApp = "Damaged app"; case orphanData = "Unlinked data" }
        let id: String
        let kind: Kind
        let title: String
        let detail: String
        let bytes: Int64
    }

    @State private var findings: [Finding] = []
    @State private var isScanning = false
    @State private var scannedAt: Date?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Library Repair", systemImage: "cross.case")
                        .font(.headline)
                    Text("Check for incomplete app installs and data folders that are no longer linked to an installed app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("Read-only scan · Nothing is deleted", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                .padding(.vertical, 4)

                Button {
                    scan()
                } label: {
                    HStack {
                        if isScanning { ProgressView().padding(.trailing, 4) }
                        Text(isScanning ? "Scanning…" : "Scan Library")
                        Spacer()
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isScanning)
            }

            if let errorMessage {
                Section("Scan status") {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }

            if let scannedAt {
                Section("Results · \(findings.count)") {
                    if findings.isEmpty {
                        Label("No repair issues found", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        ForEach(findings) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.title).font(.body.weight(.medium))
                                    Spacer()
                                    Text(Self.byteCount(item.bytes))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.kind.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.kind == .brokenApp ? .orange : .secondary)
                                Text(item.detail)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    Text("Last scan: \(scannedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Section {
                    Text("Run a scan to inspect this library.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Library Repair")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if scannedAt == nil { scan() }
        }
    }

    private func scan() {
        guard !isScanning else { return }
        isScanning = true
        errorMessage = nil

        let model = DataManager.shared.model
        var usedFolders = Set<String>()
        for app in model.apps + model.hiddenApps {
            for container in app.appInfo.containers {
                usedFolders.insert(container.folderName)
            }
        }
        let bundleRoot = LCPath.bundlePath
        let dataRoot = LCPath.dataPath

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ([Finding], String?) in
                let fm = FileManager.default
                var output: [Finding] = []

                do {
                    let bundleNames = try fm.contentsOfDirectory(atPath: bundleRoot.path)
                    for name in bundleNames where name.hasSuffix(".app") {
                        let appURL = bundleRoot.appendingPathComponent(name, isDirectory: true)
                        let plistURL = appURL.appendingPathComponent("Info.plist")
                        guard let plist = NSDictionary(contentsOf: plistURL.path) as? [String: Any],
                              let bundleID = plist["CFBundleIdentifier"] as? String,
                              let executable = plist["CFBundleExecutable"] as? String,
                              !executable.isEmpty,
                              fm.fileExists(atPath: appURL.appendingPathComponent(executable).path) else {
                            output.append(Finding(id: "broken:\(name)", kind: .brokenApp, title: name,
                                detail: "The app bundle is missing a valid identifier, executable, or Info.plist.",
                                bytes: Self.directorySize(appURL)))
                            continue
                        }
                        _ = bundleID
                    }

                    let dataNames = try fm.contentsOfDirectory(atPath: dataRoot.path)
                    for name in dataNames where !usedFolders.contains(name) {
                        let url = dataRoot.appendingPathComponent(name, isDirectory: true)
                        var isDirectory: ObjCBool = false
                        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                        output.append(Finding(id: "orphan:\(name)", kind: .orphanData, title: name,
                            detail: "This data folder is not referenced by a currently loaded app container. Verify it before taking any action.",
                            bytes: Self.directorySize(url)))
                    }
                    return (output.sorted { $0.bytes > $1.bytes }, nil)
                } catch {
                    return (output, error.localizedDescription)
                }
            }.value

            findings = result.0
            errorMessage = result.1
            scannedAt = Date()
            isScanning = false
        }
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    private static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
