import Combine
import Foundation

@MainActor
final class ZNLauncherLibraryStore: ObservableObject {
    @Published private(set) var games: [ZNLauncherGameEntry] = []
    private let storageKey = "zn.library.launcher.games.v1"

    init() { load() }

    func entry(for profile: ZNLauncherGameProfile) -> ZNLauncherGameEntry? {
        games.first { $0.titleIdentifier == profile.titleIdentifier }
    }

    func setBuildMode(_ mode: ZNLauncherBuildMode, for profile: ZNLauncherGameProfile) {
        var game = entry(for: profile) ?? ZNLauncherGameEntry(profile: profile)
        game.buildMode = mode
        game.updatedAt = Date()
        upsert(game)
    }

    func attach(_ url: URL, role: ZNLauncherAssetRole, to profile: ZNLauncherGameProfile) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        var game = entry(for: profile) ?? ZNLauncherGameEntry(profile: profile)
        game.assets.removeAll { $0.role == role }
        game.assets.append(ZNLauncherAssetReference(role: role, fileName: url.lastPathComponent,
                                                    fileSize: size, bookmarkData: bookmark))
        game.updatedAt = Date()
        upsert(game)
    }

    func setDriveURL(_ value: String, role: ZNLauncherAssetRole, for profile: ZNLauncherGameProfile) {
        var game = entry(for: profile) ?? ZNLauncherGameEntry(profile: profile)
        var urls = game.driveURLs ?? [:]
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { urls.removeValue(forKey: role.rawValue) }
        else { urls[role.rawValue] = trimmed }
        game.driveURLs = urls
        game.updatedAt = Date()
        upsert(game)
    }

    func removeGame(titleIdentifier: String) {
        games.removeAll { $0.titleIdentifier == titleIdentifier }
        save()
    }

    private func upsert(_ game: ZNLauncherGameEntry) {
        if let index = games.firstIndex(where: { $0.titleIdentifier == game.titleIdentifier }) {
            games[index] = game
        } else {
            games.append(game)
        }
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([ZNLauncherGameEntry].self, from: data) else {
            games = []
            return
        }
        games = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(games) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
