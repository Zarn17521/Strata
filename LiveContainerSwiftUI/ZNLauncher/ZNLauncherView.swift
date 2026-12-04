import SwiftUI
import UniformTypeIdentifiers

/// Built-in game profile and asset manager. Build and Donor actions remain
/// explicitly unavailable until their production services are integrated.
struct ZNLauncherView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @StateObject private var store = ZNLauncherLibraryStore()
    @StateObject private var buildService = ZNLauncherBuildService()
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
                Section("Build Service") {
                    SecureField("GitHub Actions token", text: $buildService.tokenDraft)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button("Save Token") { buildService.saveToken() }
                            .disabled(buildService.tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if buildService.tokenConfigured {
                            Button("Clear", role: .destructive) { buildService.clearToken() }
                        }
                    }
                    Text("Use a fine-grained token for ZN-Universal-Launcher with Actions: write permission. The token is stored in Keychain.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !buildService.message.isEmpty { Text(buildService.message).font(.footnote).foregroundStyle(.secondary) }
                }
                if !store.games.isEmpty {
                    Section("My Games") {
                        ForEach(store.games) { game in
                            if let profile = ZNLauncherProfileCatalog.profiles.first(where: { $0.titleIdentifier == game.titleIdentifier }) {
                                NavigationLink(destination: ZNLauncherGameDetailView(profile: profile, store: store, buildService: buildService)) {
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
    @ObservedObject var buildService: ZNLauncherBuildService
    @State private var importingRole: ZNLauncherAssetRole?
    @State private var importError: String?
    @State private var showImportError = false
    @State private var renderScale = "1.0"
    @State private var fpsTarget = "30"
    @State private var hdrEnabled = false
    @State private var dockedMode = false
    @State private var showFPS = true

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
                    TextField("Google Drive URL or file ID for cloud build",
                              text: Binding(
                                get: { game?.driveURLs?[role.rawValue] ?? "" },
                                set: { store.setDriveURL($0, role: role, for: profile) }
                              ))
                        .font(.footnote)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section("Build Options") {
                Picker("Render Scale", selection: $renderScale) {
                    ForEach(["1.0", "1.25", "1.5", "2.0"], id: \.self) { Text("\($0)×").tag($0) }
                }
                Picker("Target FPS", selection: $fpsTarget) {
                    ForEach(["30", "60"], id: \.self) { Text("\($0) FPS").tag($0) }
                }
                Toggle("HDR", isOn: $hdrEnabled)
                Toggle("Docked Mode", isOn: $dockedMode)
                Toggle("Show FPS", isOn: $showFPS)
            }

            Section("Build & Play") {
                Button {
                    guard let game else { return }
                    Task {
                        await buildService.dispatch(profile: profile, game: game,
                            options: ZNLauncherBuildOptions(renderScale: renderScale, fpsTarget: fpsTarget,
                                                            hdr: hdrEnabled, docked: dockedMode, showFPS: showFPS))
                    }
                } label: {
                    HStack {
                        if buildService.isDispatching { ProgressView() }
                        Text(buildService.isDispatching ? "Submitting Build…" : "Build Game IPA")
                    }
                }
                .disabled(buildService.isDispatching || !buildService.tokenConfigured ||
                          (game?.driveURLs?[ZNLauncherAssetRole.base.rawValue]?.isEmpty ?? true) ||
                          (game?.driveURLs?[ZNLauncherAssetRole.keys.rawValue]?.isEmpty ?? true))
                if !buildService.message.isEmpty {
                    Text(buildService.message).font(.footnote).foregroundStyle(.secondary)
                }
                if let url = buildService.runURL {
                    Link("Open GitHub Actions Build", destination: url)
                }
                Text("Cloud builds use the Google Drive links above. Local bookmarks remain saved in this library. Your existing BOTW IPA is not changed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("RAM Donor") {
                Label("Session starts only for an opted-in NxNative guest", systemImage: "memorychip")
                    .foregroundStyle(.secondary)
                Text("Enable RAM Donor in the Launcher home section. The Host session is created for eligible guest launches; Donor allocation is used only when the matching NxNative adapter is included and successfully initialized.")
                    .font(.footnote).foregroundStyle(.secondary)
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
