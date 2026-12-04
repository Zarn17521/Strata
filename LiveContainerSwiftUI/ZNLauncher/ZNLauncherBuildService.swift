import Combine
import Foundation
import Security

struct ZNLauncherBuildOptions {
    var renderScale = "1.0"
    var fpsTarget = "30"
    var hdr = false
    var docked = false
    var showFPS = true
}

@MainActor
final class ZNLauncherBuildService: ObservableObject {
    @Published var tokenDraft = ""
    @Published private(set) var tokenConfigured = false
    @Published private(set) var isDispatching = false
    @Published private(set) var message = ""
    @Published private(set) var runURL: URL?

    private let keychainService = "com.zarn17521.znlibrary.launcher"
    private let keychainAccount = "github-actions-token"
    private let repository = "Zarn17521/ZN-Universal-Launcher"
    private let workflow = "zn-launcher-build.yml"

    init() {
        tokenDraft = readToken() ?? ""
        tokenConfigured = !tokenDraft.isEmpty
    }

    func saveToken() {
        let token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            message = "Enter a GitHub fine-grained token with Actions: write permission."
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let data = Data(token.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else {
                message = "Could not save the token to Keychain (\(status))."
                return
            }
        } else if update != errSecSuccess {
            message = "Could not update the Keychain token (\(update))."
            return
        }
        tokenDraft = token
        tokenConfigured = true
        message = "GitHub build token saved securely."
    }

    func clearToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        tokenDraft = ""
        tokenConfigured = false
        message = "GitHub token cleared."
    }

    func dispatch(profile: ZNLauncherGameProfile, game: ZNLauncherGameEntry,
                  options: ZNLauncherBuildOptions) async {
        guard !isDispatching else { return }
        guard let token = readToken(), !token.isEmpty else {
            message = "Save a GitHub token first. It needs Actions: write access to the private ZN-Universal-Launcher repository."
            return
        }
        let urls = game.driveURLs ?? [:]
        guard let base = urls[ZNLauncherAssetRole.base.rawValue], !base.isEmpty,
              let keys = urls[ZNLauncherAssetRole.keys.rawValue], !keys.isEmpty else {
            message = "Add Google Drive links or file IDs for Base Game and prod.keys first."
            return
        }

        isDispatching = true
        message = "Sending build request to GitHub Actions…"
        runURL = nil
        defer { isDispatching = false }

        let started = Date()
        let inputs: [String: String] = [
            "title_id": profile.titleIdentifier,
            "mode": game.buildMode == .noBC ? "no-bc" : "bc",
            "base_url": base,
            "update_url": urls[ZNLauncherAssetRole.update.rawValue] ?? "",
            "dlc_urls": urls[ZNLauncherAssetRole.dlc.rawValue] ?? "",
            "keys_url": keys,
            "render_scale": options.renderScale,
            "fps_target": options.fpsTarget,
            "hdr": options.hdr ? "true" : "false",
            "docked": options.docked ? "true" : "false",
            "show_fps": options.showFPS ? "true" : "false"
        ]
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/actions/workflows/\(workflow)/dispatches")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["ref": "main", "inputs": inputs])
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 204 else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw NSError(domain: "ZNLauncherBuild", code: status,
                              userInfo: [NSLocalizedDescriptionKey: "GitHub rejected the build request (HTTP \(status)). Check token permissions and repository Actions settings."])
            }
            message = "Build request accepted. Waiting for the workflow run link…"
            let runsURL = URL(string: "https://api.github.com/repos/\(repository)/actions/workflows/\(workflow)/runs?branch=main&event=workflow_dispatch&per_page=10")!
            for _ in 0..<10 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                var poll = URLRequest(url: runsURL)
                poll.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                poll.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, _) = try await URLSession.shared.data(for: poll)
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let runs = json["workflow_runs"] as? [[String: Any]] {
                    let formatter = ISO8601DateFormatter()
                    if let run = runs.first(where: {
                        guard let created = $0["created_at"] as? String,
                              let date = formatter.date(from: created) else { return false }
                        return date >= started.addingTimeInterval(-5)
                    }), let urlString = run["html_url"] as? String, let url = URL(string: urlString) {
                        runURL = url
                        message = "Build queued. Open the run to follow progress and download the IPA artifact when it finishes."
                        return
                    }
                }
            }
            runURL = URL(string: "https://github.com/\(repository)/actions/workflows/\(workflow)")
            message = "Build request accepted. Open GitHub Actions to find the new run."
        } catch {
            message = error.localizedDescription
        }
    }

    private func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
