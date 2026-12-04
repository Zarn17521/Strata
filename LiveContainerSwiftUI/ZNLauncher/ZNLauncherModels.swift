import Foundation

struct ZNLauncherGameProfile: Codable, Identifiable, Hashable {
    let titleIdentifier: String
    let name: String
    let version: String
    let sdk: String
    let engine: String
    let graphicsAPI: String
    let notes: String
    let sourceBranch: String
    let sourceRevision: String

    var id: String { titleIdentifier }
}

enum ZNLauncherProfileCatalog {
    static let profiles: [ZNLauncherGameProfile] = {
        guard let url = Bundle.main.url(forResource: "ZNGameProfiles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let profiles = try? JSONDecoder().decode([ZNLauncherGameProfile].self, from: data) else {
            return []
        }
        return profiles
    }()
}

enum ZNLauncherAssetRole: String, Codable, CaseIterable, Identifiable {
    case base, update, dlc, keys
    var id: String { rawValue }
    var title: String {
        switch self {
        case .base: return "Base Game"
        case .update: return "Update"
        case .dlc: return "DLC"
        case .keys: return "Keys"
        }
    }
}

struct ZNLauncherAssetReference: Codable, Hashable, Identifiable {
    var id: String { role.rawValue }
    let role: ZNLauncherAssetRole
    let fileName: String
    let fileSize: Int64?
    let bookmarkData: Data

    func resolveURL() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmarkData, options: [], relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        guard !stale else { throw ZNLauncherBookmarkError.stale }
        return url
    }
}

enum ZNLauncherBookmarkError: LocalizedError {
    case stale
    var errorDescription: String? { "The selected game file bookmark is stale. Select the file again." }
}

enum ZNLauncherBuildMode: String, Codable, CaseIterable, Identifiable {
    case noBC, bc
    var id: String { rawValue }
    var title: String { self == .noBC ? "No-BC" : "BC" }
}

struct ZNLauncherGameEntry: Codable, Hashable, Identifiable {
    var id: String
    var titleIdentifier: String
    var displayName: String
    var assets: [ZNLauncherAssetReference]
    var buildMode: ZNLauncherBuildMode
    var driveURLs: [String: String]? = [:]
    var updatedAt: Date

    init(profile: ZNLauncherGameProfile, buildMode: ZNLauncherBuildMode = .noBC) {
        id = profile.titleIdentifier
        titleIdentifier = profile.titleIdentifier
        displayName = profile.name
        assets = []
        self.buildMode = buildMode
        driveURLs = [:]
        updatedAt = Date()
    }

    var hasBaseAndKeys: Bool {
        assets.contains { $0.role == .base } && assets.contains { $0.role == .keys }
    }
}
