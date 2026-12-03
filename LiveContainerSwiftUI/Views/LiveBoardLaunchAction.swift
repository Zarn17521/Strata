import Foundation

// Shared UI preflight extracted from LCAppBannerViewController. The runtime stays in runApp.
extension LCAppModel {
    @MainActor
    func launchFromLibrary(multitask: Bool? = nil, reuseExistingWindow: Bool = true, forceJIT: Bool = false, gameMode: Bool = false, metalHUD: Bool? = nil) async throws {
        if gameMode, #available(iOS 16.0, *), let folder = uiSelectedContainer?.folderName, MultitaskManager.isUsing(container: folder) {
            throw "Close this running app from Strata controls, then choose the launch option again."
        }
        if #available(iOS 16.0, *), reuseExistingWindow,
           let folder = uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: folder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: folder)
            }
            if !found { found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: folder) }
            if found { LiveBoardRecentGames.record(self); return }
        }
        if appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
            guard try await LCUtils.authenticateUser() else { return }
        }
        // Declare Game Mode support once per app; re-sign only when the metadata actually changed.
        if gameMode && !appInfo.gameModeSupportDeclared() {
            try appInfo.enableGameModeSupport()
            try await signApp(force: true)
        }
        var hud = LCUtils.appGroupUserDefault.dictionary(forKey: "StrataMetalHUDApps") as? [String: Bool] ?? [:]
        let hudKey = liveBoardAppKey(self)
        hud[hudKey] = metalHUD ?? hud[hudKey] ?? false
        LCUtils.appGroupUserDefault.set(hud, forKey: "StrataMetalHUDApps")
        let previousLaunch = appInfo.lastLaunched
        do {
            try await runApp(multitask: gameMode ? false : multitask, forceJIT: forceJIT ? true : nil)
            // runApp records lastLaunched only when it reaches a completed
            // launch handoff. It can also return early for a no-op/already
            // running app, so a successful async return alone is insufficient.
            if let completedLaunch = appInfo.lastLaunched, completedLaunch != previousLaunch {
                LiveBoardRecentGames.record(self, at: completedLaunch)
            }
        }
        catch {
            var pending = LCUtils.appGroupUserDefault.dictionary(forKey: "StrataMetalHUDApps") as? [String: Bool] ?? [:]
            pending.removeValue(forKey: liveBoardAppKey(self)); LCUtils.appGroupUserDefault.set(pending, forKey: "StrataMetalHUDApps")
            throw error
        }
    }
}
