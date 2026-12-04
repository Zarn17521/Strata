import SwiftUI
import UniformTypeIdentifiers

/// Built-in game profile and asset manager. Build and Donor actions remain
/// explicitly unavailable until their production services are integrated.
struct ZNLauncherView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @StateObject private var store = ZNLauncherLibraryStore()
    @AppStorage("ZN_RAM_DONOR_ENABLED", store: LCUtils.appGroupUserDefault) private var donorEnabled = false

    private var filteredProfiles: [ZNLauncherGameProfile] {
        guard !searchText.isEmpty else { return ZNLauncherProfileCatalog.profiles }
        return ZNLauncherProfileCatalog.profiles.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.titleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationView {
            List {
                Section("RAM Donor (Experimental)") {
                    Toggle("Enable for NxNative launches", isOn: $donorEnabled)
                    Text("Uses the built-in NxNative Unreal Engine allocator adapter when available. This does not add physical RAM; allocations outside the Donor pool continue using the normal allocator.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !store.games.isEmpty {
                    Section("My Games") {
                        ForEach(store.games) { game in
                            if let profile = ZNLauncherProfileCatalog.profiles.first(where: { $0.titleIdentifier == game.titleIdentifier }) {
                                NavigationLink(destination: ZNLauncherGameDetailView(profile: profile, store: store)) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(game.displayName).font(.headline)
                                        Text("\(game.titleIdentifier) · \(game.buildMode.title)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("Built-in Game Profiles (\(ZNLauncherProfileCatalog.profiles.count))") {
                    ForEach(filteredProfiles) { profile in
                        NavigationLink(destination: ZNLauncherGameDetailView(profile: profile, store: store)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).font(.headline)
                                Text(profile.titleIdentifier).font(.caption).foregroundStyle(.secondary)
                                Text("\(profile.engine) · \(profile.graphicsAPI)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search game or Title ID")
            .navigationTitle("ZN Launcher")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

private struct ZNLauncherGameDetailView: View {
    let profile: ZNLauncherGameProfile
    @ObservedObject var store: ZNLauncherLibraryStore
    @State private var importingRole: ZNLauncherAssetRole?
    @State private var importError: String?
    @State private var showImportError = false

    private var game: ZNLauncherGameEntry? { store.entry(for: profile) }

    var body: some View {
        Form {
            Section("Game Profile") {
                HStack { Text("Title ID"); Spacer(); Text(profile.titleIdentifier).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                HStack { Text("Engine"); Spacer(); Text(profile.engine).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                HStack { Text("Graphics API"); Spacer(); Text(profile.graphicsAPI).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                HStack { Text("Profile Version"); Spacer(); Text(profile.version).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                HStack { Text("Source"); Spacer(); Text("\(profile.sourceBranch) · \(profile.sourceRevision)").foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                Picker("Build Mode", selection: Binding(
                    get: { game?.buildMode ?? .noBC },
                    set: { store.setBuildMode($0, for: profile) }
                )) {
                    ForEach(ZNLauncherBuildMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section("Game Files") {
                ForEach(ZNLauncherAssetRole.allCases) { role in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(role.title)
                            if let asset = game?.assets.first(where: { $0.role == role }) {
                                Text(asset.fileName).font(.caption).foregroundStyle(.secondary)
                                if let size = asset.fileSize {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Not imported").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Choose") {
                            importingRole = role
                        }
                    }
                }
            }

            Section("Build & Play") {
                Button("Build Game IPA") { }
                    .disabled(true)
                Text("Build pipeline is not connected yet. Your existing BOTW IPA and game files are not modified.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("RAM Donor") {
                Label("Not connected", systemImage: "memorychip")
                    .foregroundStyle(.secondary)
                Text("The production Host-to-Guest XPC service and NxNative allocator adapter are still required before Donor can be enabled.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Connect RAM Donor") { }
                    .disabled(true)
            }
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: Binding(
                get: { importingRole != nil },
                set: { if !$0 { importingRole = nil } }
            ),
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            guard let role = importingRole else { return }
            importingRole = nil
            do {
                let urls = try result.get()
                guard let url = urls.first else { return }
                try store.attach(url, role: role, to: profile)
            } catch {
                importError = error.localizedDescription
                showImportError = true
            }
        }
        .alert("Import Failed", isPresented: $showImportError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(importError ?? "The selected file could not be saved.")
        }
    }
}
